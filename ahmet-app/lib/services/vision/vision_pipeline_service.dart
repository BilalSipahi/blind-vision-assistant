import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:para_tanima/para_tanima.dart' show MoneyResult;

import '../../core/coordination/mode_lifecycle_manager.dart';
import '../../core/models/app_mode.dart';
import '../../core/models/depth_zone_summary.dart';
import '../../core/models/detection_result.dart';
import '../../core/models/scene_data.dart';
import '../../features/market/application/market_session.dart' show MarketCamera;
import '../../features/market/data/mlkit_packaging_text_reader.dart';
import '../../features/market/data/zxing_barcode_scanner.dart';
import '../../features/market/domain/barcode.dart';
import '../../features/market/domain/packaging_text.dart';
import '../../features/money/data/money_recognizer.dart';
import '../logging/app_logger.dart';
import 'frame_light.dart';
import 'frame_source.dart';
import 'ocr_vision_service.dart';
import 'yolo_service.dart';

/// Aktif [FrameSource]'tan gelen kareleri aktif [AppMode]'a göre YOLO (~15 FPS),
/// ML Kit OCR ve TL para tanıma motorlarına dağıtan birleşik boru hattı.
///
/// Varsayılan kaynak telefon kamerasıdır ([PhoneCameraFrameSource]); ESP32-CAM
/// gibi başka bir kaynak [useFrameSource] ile takılabilir.
class VisionPipelineService implements SceneData, MarketCamera {
  static const String _tag = 'Kamera';

  VisionPipelineService({
    YoloService? yoloService,
    OcrVisionService? ocrService,
    PhoneCameraFrameSource? phoneCamera,
    this._moneyRecognizer,
    this._barcodeScanner,
    PackagingTextReader? packagingReader,
    this.aiInitAttempts = 3,
    this.aiRetryDelay = const Duration(seconds: 3),
    DateTime Function()? clock,
  })  : _clock = clock ?? DateTime.now,
        _yoloService = yoloService ?? YoloService(),
        _ocrService = ocrService ?? OcrVisionService(),
        _phoneCamera = phoneCamera ?? PhoneCameraFrameSource() {
    _packagingReader = packagingReader ?? MlKitPackagingTextReader(_ocrService);
    _activeSource = _phoneCamera;
  }

  /// Engel analizi bu süreden eskiyse "şu an görünen" sayılmaz.
  static const Duration sceneMaxAge = Duration(seconds: 3);

  /// Okunan metin bu süreden eskiyse kadrajda sayılmaz.
  static const Duration ocrMaxAge = Duration(seconds: 8);

  final DateTime Function() _clock;

  /// Model yüklemesi başarısızsa kaç kez ve ne arayla denenir.
  final int aiInitAttempts;
  final Duration aiRetryDelay;

  final YoloService _yoloService;
  final OcrVisionService _ocrService;
  final PhoneCameraFrameSource _phoneCamera;

  /// Bilal'in `para_tanima` motoru (madeni para + banknot). Yüklenemezse veya
  /// verilmezse para modunda eski Kotlin motoru ([YoloService]) çalışır.
  final MoneyRecognizer? _moneyRecognizer;

  /// Market modu: cihaz içi barkod okuyucu ve ambalaj yazısı okuyucu.
  final BarcodeScanner? _barcodeScanner;
  late final PackagingTextReader _packagingReader;
  late FrameSource _activeSource;
  StreamSubscription<VisionFrame>? _frameSub;

  AppMode _activeMode = AppMode.freeWalk;

  /// Her mod yalnızca kendi modelini bellekte tutar.
  late final ModePipeline _walking = _VisionModelPipeline(this, () => YoloModel.walking);
  late final ModePipeline _items = _VisionModelPipeline(this, () => _itemModel);
  late final ModePipeline _money = _MoneyPipeline(this);
  late final ModePipeline _noModel = const _NoModelPipeline();
  late final ModeLifecycleManager _lifecycle = ModeLifecycleManager(
    (mode) => switch (mode) {
      AppMode.freeWalk => _walking,
      AppMode.lostItem => _items,
      AppMode.money => _money,
      AppMode.market || AppMode.reminder => _noModel,
    },
    current: AppMode.freeWalk,
    active: _walking,
  );

  /// Aktif modun istediği model; `null` = bu modda tespit modeli yok.
  YoloModel? _wantedModel = YoloModel.walking;
  YoloModel? _loadedModel;
  YoloModel _itemModel = YoloModel.household;
  (YoloModel, Future<void>)? _loading;
  bool? _lastReported;
  bool _householdFailed = false;

  /// Bilal'in motoru yüklenemedi; eski Kotlin para motoru kullanılıyor.
  late bool _useLegacyMoney = _moneyRecognizer == null;
  bool _moneyScanning = true;
  bool _yoloReady = false;
  bool _isTorchOn = false;
  bool _aiLoadFailed = false;
  bool _isDisposed = false;
  DateTime _lastAuxOcrAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastLightAt = DateTime.fromMillisecondsSinceEpoch(0);

  List<DetectionResult> _latestDetections = const <DetectionResult>[];
  DepthZoneSummary? _latestDepthSummary;
  String _latestOcrRawText = '';
  DateTime? _lastFrameAt;
  DateTime? _lastAnalysisAt;
  DateTime? _lastOcrAt;
  double _currentFps = 0.0;
  int _framesInSecond = 0;
  DateTime _fpsWindowStart = DateTime.now();

  final StreamController<FrameAnalysisResult> _analysisController =
      StreamController<FrameAnalysisResult>.broadcast();
  final StreamController<List<DetectionResult>> _currencyController =
      StreamController<List<DetectionResult>>.broadcast();
  final StreamController<OcrScanResult> _ocrController =
      StreamController<OcrScanResult>.broadcast();
  final StreamController<MoneyResult> _moneyController =
      StreamController<MoneyResult>.broadcast();
  final StreamController<ProductBarcode> _barcodeController =
      StreamController<ProductBarcode>.broadcast();
  final StreamController<PackagingText> _packagingController =
      StreamController<PackagingText>.broadcast();
  final StreamController<double> _fpsController =
      StreamController<double>.broadcast();
  final StreamController<bool> _aiReadyController =
      StreamController<bool>.broadcast();
  final StreamController<DepthZoneSummary> _lightController =
      StreamController<DepthZoneSummary>.broadcast();

  /// Önizleme için telefon kamerası denetleyicisi (başka kaynak takılıysa da durur).
  CameraController? get cameraController => _phoneCamera.controller;

  /// Aktif kaynak kare üretmeye hazır mı?
  bool get isCameraReady => identical(_activeSource, _phoneCamera)
      ? _phoneCamera.isInitialized
      : _activeSource.isRunning;
  bool get isYoloReady => _yoloReady;

  /// Model, yeniden denemelere rağmen yüklenemedi.
  bool get aiLoadFailed => _aiLoadFailed;

  /// Soru için fotoğraf çekiliyor; akış bilerek kısa süre durduruldu.
  bool get isCapturingPhoto => _isCapturingPhoto;
  bool _isCapturingPhoto = false;

  /// Son karenin ve son engel analizinin zamanı (görüntü nöbetçisi için).
  DateTime? get lastFrameAt => _lastFrameAt;
  DateTime? get lastAnalysisAt => _lastAnalysisAt;

  static bool _isWithin(DateTime? at, DateTime now, Duration maxAge) =>
      at != null && now.difference(at) <= maxAge;

  @override
  bool get hasFreshScene => _isWithin(_lastAnalysisAt, _clock(), sceneMaxAge);
  bool get isTorchOn => _isTorchOn;
  AppMode get activeMode => _activeMode;
  FrameSource get activeSource => _activeSource;
  @override
  List<DetectionResult> get latestDetections =>
      hasFreshScene ? _latestDetections : const <DetectionResult>[];
  @override
  DepthZoneSummary? get latestDepthSummary =>
      hasFreshScene ? _latestDepthSummary : null;
  @override
  String get latestOcrRawText =>
      _isWithin(_lastOcrAt, _clock(), ocrMaxAge) ? _latestOcrRawText : '';
  double get currentFps => _currentFps;

  Stream<FrameAnalysisResult> get analysisStream => _analysisController.stream;
  Stream<List<DetectionResult>> get currencyStream => _currencyController.stream;
  Stream<OcrScanResult> get ocrStream => _ocrController.stream;

  /// `para_tanima` sonuçları (para modunda, motor hazırsa).
  Stream<MoneyResult> get moneyStream => _moneyController.stream;

  /// Market modunda karede görülen ürün barkodları (kontrol basamağı tutan).
  Stream<ProductBarcode> get barcodeStream => _barcodeController.stream;

  /// Market modunda okunan ambalaj / etiket yazıları, satır yerleriyle.
  Stream<PackagingText> get packagingStream => _packagingController.stream;

  /// Para modunda Bilal'in motoru mu kullanılıyor?
  bool get usesMoneyRecognizer => _moneyRecognizer?.isReady ?? false;
  Stream<double> get fpsStream => _fpsController.stream;
  Stream<bool> get aiReadyStream => _aiReadyController.stream;

  /// Engel modeli çalışmayan modlarda saniyede bir ölçülen ortam ışığı.
  Stream<DepthZoneSummary> get lightStream => _lightController.stream;

  /// 80 sınıflı ev eşyası modeli kullanılabilir mi (yükleme denenip başarısız olmadı)?
  bool get householdModelAvailable => !_householdFailed;

  /// Bellekteki tespit modeli.
  YoloModel? get loadedModel => _yoloReady ? _loadedModel : null;

  void setMode(AppMode mode) {
    _activeMode = mode;
    unawaited(_lifecycle.switchTo(mode));
  }

  /// Süren mod geçişi (model bırakma ve yükleme) bitene kadar bekler.
  @visibleForTesting
  Future<void> get modeSettled => _lifecycle.switchTo(_activeMode);

  /// Kayıp Eşya'da aranan eşyayı tanıyan modeli seçer; ikisi birden yüklenmez.
  void useItemModel(YoloModel model) {
    _itemModel = model;
    if (_lifecycle.current == AppMode.lostItem) unawaited(_useModel(model));
  }

  /// Fiş okunurken para motoru aynı kâğıdı para sanmasın ve işlemciyi yormasın.
  set moneyScanning(bool value) => _moneyScanning = value;

  Future<void> _useModel(YoloModel model) {
    _wantedModel = model;
    return loadAiModels();
  }

  Future<void> _releaseModel() async {
    _wantedModel = null;
    await _loading?.$2;
    // Beklerken başka bir moda geçilip yeni model istenmiş olabilir.
    if (_wantedModel != null) return;
    _loadedModel = null;
    _yoloReady = false;
    _aiLoadFailed = false;
    await _yoloService.release(vision: true);
  }

  /// Arka kamera fenerini (flaş/torch) açar veya kapatır.
  Future<bool> setTorchEnabled(bool enabled) async {
    final controller = _phoneCamera.controller;
    if (controller == null || !controller.value.isInitialized) {
      _isTorchOn = false;
      return false;
    }
    try {
      await controller.setFlashMode(enabled ? FlashMode.torch : FlashMode.off);
      _isTorchOn = enabled;
      return true;
    } catch (e, st) {
      log.warning(_tag, 'Fener ayarlanamadı', e, st);
      return false;
    }
  }

  /// Yapay zeka motorlarını arka planda başlatır ve aktif kaynağı açar.
  Future<void> initialize() async {
    unawaited(loadAiModels());
    await startStream();
  }

  /// Kare kaynağını değiştirir (ör. ESP32-CAM'e geçiş). Eski kaynak durdurulur.
  Future<void> useFrameSource(FrameSource source) async {
    if (identical(source, _activeSource)) return;
    await stopStream();
    if (!identical(_activeSource, _phoneCamera)) {
      await _activeSource.dispose();
    }
    _activeSource = source;
    log.info(_tag, 'Kare kaynağı: ${source.name}');
    await startStream();
  }

  /// Uygulama arka plana geçince kamerayı tamamen bırakır (Android kamera
  /// erişimini arka planda geri alabilir).
  Future<void> suspendCamera() async {
    _isTorchOn = false;
    await stopStream();
    await _phoneCamera.release();
  }

  /// Ön plana dönünce kaynağı gerekiyorsa sıfırdan kurar ve akışı başlatır.
  /// Kaynak çalışır durumdaysa `true` döner.
  Future<bool> resumeCamera() async {
    try {
      await initialize();
      return isCameraReady;
    } catch (e, st) {
      log.error(_tag, 'Kamera yeniden başlatılamadı', e, st);
      return false;
    }
  }

  /// Modelleri yükler; başarısızsa [aiInitAttempts] kez dener ve sonucu
  /// [aiReadyStream]'e yazar. Hazırsa veya yükleme sürüyorsa bir şey yapmaz.
  /// [reload] `true` ise hazır görünen motor da baştan kurulur (analiz durduysa).
  ///
  /// Hangi model olduğunu aktif mod belirler. Ev eşyası modeli yüklenemezse
  /// yürüyüş modeli kalır: birkaç eşya yine aranabilir, engel uyarısı kesilmez.
  Future<void> loadAiModels({bool reload = false}) {
    final wanted = _wantedModel;
    if (wanted == null || (_yoloReady && _loadedModel == wanted && !reload)) {
      return Future<void>.value();
    }
    final running = _loading;
    if (running != null && running.$1 == wanted) return running.$2;
    late final Future<void> load;
    load = () async {
      await running?.$2;
      if (_wantedModel == wanted) await _load(wanted, reload: reload);
    }().whenComplete(() {
      if (identical(_loading?.$2, load)) _loading = null;
    });
    _loading = (wanted, load);
    return load;
  }

  Future<void> _load(YoloModel wanted, {required bool reload}) async {
    // Yeni model yüklenene kadar eskisinin sonucu yenisinin sanılmasın.
    _yoloReady = false;
    var model = wanted;
    var ready = false;
    for (var attempt = 0; attempt < aiInitAttempts && !ready; attempt++) {
      if (attempt > 0) await Future<void>.delayed(aiRetryDelay);
      if (_isDisposed || _wantedModel != wanted) return;
      ready = await _initialize(wanted, reload ? DepthLoad.reload : DepthLoad.keep);
    }
    if (!ready && wanted == YoloModel.household) {
      log.warning(_tag, 'Ev eşyası modeli yüklenemedi, yürüyüş modeli kullanılacak');
      _householdFailed = true;
      model = YoloModel.walking;
      ready = await _initialize(model, DepthLoad.keep);
    }
    _loadedModel = ready ? model : null;
    _yoloReady = ready;
    _aiLoadFailed = !ready;
    if (!ready) log.error(_tag, 'Yapay zeka modeli yüklenemedi');
    // Her mod geçişinde "hazır" denmez; yalnızca durum değişince bildirilir.
    if (_lastReported != ready && !_aiReadyController.isClosed) {
      _lastReported = ready;
      _aiReadyController.add(ready);
    }
  }

  Future<bool> _initialize(YoloModel model, DepthLoad depth) => _yoloService.initialize(
        modelPath: model.modelPath,
        labelPath: model.labelPath,
        metaPath: model.metaPath,
        depth: depth,
      );

  /// Kare akışı durduğunda kamerayı bırakıp sıfırdan açar; fener açıksa geri yakar.
  Future<bool> restartCamera() async {
    final torchWasOn = _isTorchOn;
    await suspendCamera();
    final ok = await resumeCamera();
    if (ok && torchWasOn) await setTorchEnabled(true);
    return ok;
  }

  void _storeAnalysis(FrameAnalysisResult analysis) {
    _latestDetections = analysis.detections;
    _latestDepthSummary = analysis.depthSummary;
    _lastAnalysisAt = _clock();
  }

  void _storeOcrText(String text) {
    _latestOcrRawText = text;
    _lastOcrAt = _clock();
  }

  Future<void> startStream() async {
    _frameSub ??= _activeSource.frames.listen(_handleFrame);
    await _activeSource.start();
  }

  Future<void> stopStream() async {
    await _frameSub?.cancel();
    _frameSub = null;
    await _activeSource.stop();
  }

  /// Kameradan son gelen kare (Kayıp Eşya ve Market VLM katmanı için).
  @override
  VisionFrame? get latestFrame => _latestFrame;
  VisionFrame? _latestFrame;

  void _handleFrame(VisionFrame frame) {
    final now = _clock();
    _latestFrame = frame;
    _lastFrameAt = now;

    if (_activeMode.usesObstacleDetection) {
      _yoloService
          .detectFrame(frame)
          .then((analysis) {
        if (analysis == null) return;
        _storeAnalysis(analysis);
        _recordFpsTick();
        if (!_analysisController.isClosed) {
          _analysisController.add(analysis);
        }
      });

      // Serbest Yürüyüşte çift dokunma tarifine tabela/metin eklemek için
      // her ~1.4 sn'de bir canlı OCR de çalıştır (%100 çevrimdışı).
      if (_activeMode == AppMode.freeWalk &&
          now.difference(_lastAuxOcrAt) >= const Duration(milliseconds: 1400)) {
        _lastAuxOcrAt = now;
        _ocrService
            .processFrame(frame)
            .then((ocrResult) {
          if (ocrResult != null && ocrResult.rawFullText.isNotEmpty) {
            _storeOcrText(ocrResult.rawFullText);
          }
        });
      }
    } else if (_activeMode == AppMode.money) {
      _measureLight(frame, now);
      final money = _moneyRecognizer;
      if (!_moneyScanning) {
        // Fiş okuma: yalnızca aşağıdaki yazı okuyucu çalışır.
      } else if (money != null && money.isReady) {
        // Bilal'in para_tanima motoru: kare başına 1,5–3,5 sn; meşgulken kare atlanır.
        if (!money.isBusy) {
          money.read(frame).then((result) {
            if (result == null || _activeMode != AppMode.money) return;
            _recordFpsTick();
            if (!_moneyController.isClosed) _moneyController.add(result);
          });
        }
      } else if (_useLegacyMoney) {
        // Yedek: Kotlin çift aşamalı para motoru (Bilal'in motoru yüklenemezse).
        _yoloService
            .detectCurrencyFrame(frame)
            .then((currencyDets) {
          if (currencyDets == null) return;
          _recordFpsTick();
          if (!_currencyController.isClosed) {
            _currencyController.add(currencyDets);
          }
        });
      }

      // `para_tanima` tutarı kendi doğrular; yazı okuyucu onun işlemcisini
      // yemesin. Fiş okurken ve yedek motorda çalışır.
      final needsText = !_moneyScanning || !(money?.isReady ?? false);
      if (needsText && now.difference(_lastAuxOcrAt) >= const Duration(milliseconds: 650)) {
        _lastAuxOcrAt = now;
        _ocrService
            .processFrame(frame)
            .then((ocrResult) {
          if (ocrResult == null || ocrResult.rawFullText.isEmpty) return;
          _storeOcrText(ocrResult.rawFullText);
          if (!_ocrController.isClosed) {
            _ocrController.add(ocrResult);
          }
        });
      }
    } else if (_activeMode == AppMode.reminder) {
      // Hatırlatıcı modu kamera kullanmaz.
    } else {
      // Market modu: barkod ve ambalaj yazısı aynı karede ayrı ayrı aranır;
      // ikisi de meşgulken kare atlar.
      _measureLight(frame, now);
      _barcodeScanner?.scan(frame).then((code) {
        if (code == null || _activeMode != AppMode.market) return;
        if (!_barcodeController.isClosed) _barcodeController.add(code);
      });
      _packagingReader.readFrame(frame).then((text) {
        if (text == null || text.isEmpty || _activeMode != AppMode.market) return;
        _storeOcrText(text.fullText);
        _recordFpsTick();
        if (!_packagingController.isClosed) _packagingController.add(text);
      });
    }
  }

  void _measureLight(VisionFrame frame, DateTime now) {
    if (now.difference(_lastLightAt) < const Duration(seconds: 1)) return;
    _lastLightAt = now;
    final light = FrameLight.measure(frame);
    if (light != null && !_lightController.isClosed) _lightController.add(light);
  }

  /// Bas-Konuş sorusu için güncel sahne verisi hazırlar.
  ///
  /// Engel analizi canlı akıştaki son kareden gelir (dik ve derinlikli); çekilen
  /// fotoğraf yan dönük olabildiği için yön hesabında kullanılmaz. [needsText]
  /// ise yazıyı net okumak için ayrıca fotoğraf çekilir; bu sırada akış durduğu
  /// için gerekmedikçe çekilmez.
  Future<void> captureFreshSnapshotForQuestion({bool needsText = true}) async {
    // Para ve Market'te engel modeli bellekte değildir; soru geldiyse kısa
    // süreliğine yüklenir, son kare çözümlenir ve bırakılır.
    final frame = _latestFrame;
    if (!hasFreshScene && frame != null && _isWithin(_lastFrameAt, _clock(), sceneMaxAge)) {
      final borrowed = _wantedModel == null &&
          _loadedModel == null &&
          await _initialize(YoloModel.walking, DepthLoad.none);
      if (_yoloReady || borrowed) {
        final analysis = await _yoloService
            .detectFrame(frame)
            .timeout(const Duration(seconds: 3), onTimeout: () => null);
        if (analysis != null) _storeAnalysis(analysis);
      }
      if (borrowed && _wantedModel == null) await _yoloService.release(vision: true);
    }
    if (!needsText) return;
    final text = await _withPhoto((path) async => (await _ocrService.processImageFilePath(path))?.rawFullText);
    if (text != null && text.isNotEmpty) _storeOcrText(text);
  }

  @override
  Future<PackagingText?> readPhoto() async {
    final text = await _withPhoto(_packagingReader.readImageFile);
    if (text != null && text.isNotEmpty) _storeOcrText(text.fullText);
    return text;
  }

  /// Yazı okuyucu karşılaştırması: çekilen fotoğrafı ve etkin okuyucuyu verir.
  Future<T?> samplePhoto<T>(Future<T> Function(String path, PackagingTextReader reader) use) =>
      _withPhoto((path) => use(path, _packagingReader));

  /// Akışı kısa süre durdurup fotoğraf çeker, [read] ile okur ve dosyayı
  /// siler. Çekilemez ya da okunamazsa `null`.
  Future<T?> _withPhoto<T>(Future<T?> Function(String path) read) async {
    // Tek kare çekim yalnızca telefon kamerasında; diğer kaynaklarda son kareler kullanılır.
    if (!identical(_activeSource, _phoneCamera) || _isCapturingPhoto) return null;
    final controller = _phoneCamera.controller;
    if (controller == null || !controller.value.isInitialized) return null;

    String? photoPath;
    _isCapturingPhoto = true;
    try {
      final wasStreaming = _phoneCamera.isRunning;
      if (wasStreaming) await stopStream();
      try {
        // Süre sınırı: fotoğraf takılırsa engel algılama kapalı kalmasın.
        photoPath = (await controller.takePicture().timeout(
          const Duration(seconds: 4),
        )).path;
      } finally {
        // Akış, metin çözümlenmeden hemen geri açılır.
        if (wasStreaming) await startStream();
        _isCapturingPhoto = false;
      }
      return await read(photoPath);
    } catch (e, st) {
      log.warning(_tag, 'Soru için tek kare çekilemedi', e, st);
      return null;
    } finally {
      _isCapturingPhoto = false;
      if (photoPath != null) await _deletePhoto(photoPath);
    }
  }

  /// Soru için çekilen fotoğraf telefonda birikmesin (yer ve mahremiyet).
  static Future<void> _deletePhoto(String path) async {
    try {
      await File(path).delete();
    } catch (e, st) {
      log.warning(_tag, 'Soru fotoğrafı silinemedi', e, st);
    }
  }

  void _recordFpsTick() {
    _framesInSecond++;
    final now = DateTime.now();
    final elapsedMs = now.difference(_fpsWindowStart).inMilliseconds;
    if (elapsedMs >= 1000) {
      _currentFps = (_framesInSecond * 1000.0) / elapsedMs;
      _framesInSecond = 0;
      _fpsWindowStart = now;
      if (!_fpsController.isClosed) {
        _fpsController.add(_currentFps);
      }
    }
  }

  Future<void> dispose() async {
    _isDisposed = true;
    await stopStream();
    if (!identical(_activeSource, _phoneCamera)) await _activeSource.dispose();
    await _phoneCamera.dispose();
    await _yoloService.dispose();
    await _ocrService.dispose();
    await _moneyRecognizer?.close();
    await _analysisController.close();
    await _currencyController.close();
    await _ocrController.close();
    await _moneyController.close();
    await _barcodeController.close();
    await _packagingController.close();
    await _fpsController.close();
    await _aiReadyController.close();
    await _lightController.close();
  }
}

/// Yürüyüş ya da Kayıp Eşya modeli. İkisi arasında geçerken yeni model
/// eskisinin yerine yüklenir ve derinlik motoru korunur.
class _VisionModelPipeline implements ModePipeline {
  const _VisionModelPipeline(this._service, this._model);
  final VisionPipelineService _service;
  final YoloModel Function() _model;

  @override
  Future<void> onActivate() => _service._useModel(_model());

  @override
  Future<void> onDeactivate() async {
    if (!_service._activeMode.usesObstacleDetection) await _service._releaseModel();
  }
}

class _MoneyPipeline implements ModePipeline {
  const _MoneyPipeline(this._service);
  final VisionPipelineService _service;

  @override
  Future<void> onActivate() async {
    // Yükleme birkaç saniye sürebilir; bu sırada yürüyüşe dönen beklemesin.
    unawaited(_service._moneyRecognizer?.start().then((ready) {
      if (!ready && _service._activeMode == AppMode.money) _service._useLegacyMoney = true;
    }));
  }

  @override
  Future<void> onDeactivate() async {
    unawaited(_service._moneyRecognizer?.close());
    if (_service._useLegacyMoney) await _service._yoloService.release(currency: true);
  }
}

class _NoModelPipeline implements ModePipeline {
  const _NoModelPipeline();
  @override
  Future<void> onActivate() async {}
  @override
  Future<void> onDeactivate() async {}
}
