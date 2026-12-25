import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:para_tanima/para_tanima.dart' show MoneyResult;

import '../../core/models/app_mode.dart';
import '../../core/models/depth_zone_summary.dart';
import '../../core/models/detection_result.dart';
import '../../core/models/scene_data.dart';
import '../../features/money/data/money_recognizer.dart';
import '../logging/app_logger.dart';
import 'frame_source.dart';
import 'ocr_vision_service.dart';
import 'yolo_service.dart';

/// Aktif [FrameSource]'tan gelen kareleri aktif [AppMode]'a göre YOLO (~15 FPS),
/// ML Kit OCR ve TL para tanıma motorlarına dağıtan birleşik boru hattı.
///
/// Varsayılan kaynak telefon kamerasıdır ([PhoneCameraFrameSource]); ESP32-CAM
/// gibi başka bir kaynak [useFrameSource] ile takılabilir.
class VisionPipelineService implements SceneData {
  static const String _tag = 'Kamera';

  VisionPipelineService({
    YoloService? yoloService,
    OcrVisionService? ocrService,
    PhoneCameraFrameSource? phoneCamera,
    this._moneyRecognizer,
    this.aiInitAttempts = 3,
    this.aiRetryDelay = const Duration(seconds: 3),
    DateTime Function()? clock,
  })  : _clock = clock ?? DateTime.now,
        _yoloService = yoloService ?? YoloService(),
        _ocrService = ocrService ?? OcrVisionService(),
        _phoneCamera = phoneCamera ?? PhoneCameraFrameSource() {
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
  late FrameSource _activeSource;
  StreamSubscription<VisionFrame>? _frameSub;

  AppMode _activeMode = AppMode.freeWalk;
  bool _yoloReady = false;
  bool _isTorchOn = false;
  bool _aiInitInFlight = false;
  bool _aiLoadFailed = false;
  bool _isDisposed = false;
  DateTime _lastAuxOcrAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastAuxYoloAt = DateTime.fromMillisecondsSinceEpoch(0);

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
  final StreamController<double> _fpsController =
      StreamController<double>.broadcast();
  final StreamController<bool> _aiReadyController =
      StreamController<bool>.broadcast();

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

  /// Para modunda Bilal'in motoru mu kullanılıyor?
  bool get usesMoneyRecognizer => _moneyRecognizer?.isReady ?? false;
  Stream<double> get fpsStream => _fpsController.stream;
  Stream<bool> get aiReadyStream => _aiReadyController.stream;

  void setMode(AppMode mode) {
    _activeMode = mode;
    // Para modeli ~35 MB; yalnızca para moduna ilk girişte yüklenir.
    if (mode == AppMode.money) unawaited(_moneyRecognizer?.start());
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
  Future<void> loadAiModels({bool reload = false}) async {
    if (_aiInitInFlight || (_yoloReady && !reload)) return;
    _aiInitInFlight = true;
    try {
      var ready = false;
      for (var attempt = 0; attempt < aiInitAttempts && !ready; attempt++) {
        if (attempt > 0) await Future<void>.delayed(aiRetryDelay);
        if (_isDisposed) return;
        ready = await _yoloService.initialize();
      }
      _yoloReady = ready;
      _aiLoadFailed = !ready;
      if (!ready) log.error(_tag, 'Yapay zeka modeli yüklenemedi');
      if (!_aiReadyController.isClosed) _aiReadyController.add(ready);
    } finally {
      _aiInitInFlight = false;
    }
  }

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

  /// Kameradan son gelen kare (Kayıp Eşya VLM katmanı için).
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
      final money = _moneyRecognizer;
      if (money != null && money.isReady) {
        // Bilal'in para_tanima motoru: kare başına 1,5–3,5 sn; meşgulken kare atlanır.
        if (!money.isBusy) {
          money.read(frame).then((result) {
            if (result == null || _activeMode != AppMode.money) return;
            _recordFpsTick();
            if (!_moneyController.isClosed) _moneyController.add(result);
          });
        }
      } else {
        // Yedek: Kotlin çift aşamalı para motoru (Bilal'in motoru yüklenene
        // kadar veya yüklenemezse).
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

      if (now.difference(_lastAuxOcrAt) >= const Duration(milliseconds: 650)) {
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
      // Market modunda ML Kit On-Device OCR çalışır (etiket, metin, ilaç SKT).
      _ocrService
          .processFrame(frame)
          .then((ocrResult) {
        if (ocrResult == null || ocrResult.rawFullText.isEmpty) return;
        _storeOcrText(ocrResult.rawFullText);
        _recordFpsTick();
        if (!_ocrController.isClosed) {
          _ocrController.add(ocrResult);
        }
      });

      // Metin/OCR kamerasında ek mod açmadan trafik ışığı rengi ve yaya geçidi
      // kontrolünü doğrudan yürüt (~700 ms aralıkla).
      if (_activeMode == AppMode.market &&
          now.difference(_lastAuxYoloAt) >= const Duration(milliseconds: 700)) {
        _lastAuxYoloAt = now;
        _yoloService
            .detectFrame(frame)
            .then((analysis) {
          if (analysis == null) return;
          _storeAnalysis(analysis);
          if (!_analysisController.isClosed) {
            _analysisController.add(analysis);
          }
        });
      }
    }
  }

  /// Bas-Konuş sorusu için güncel sahne verisi hazırlar.
  ///
  /// Engel analizi canlı akıştaki son kareden gelir (dik ve derinlikli); çekilen
  /// fotoğraf yan dönük olabildiği için yön hesabında kullanılmaz. [needsText]
  /// ise yazıyı net okumak için ayrıca fotoğraf çekilir; bu sırada akış durduğu
  /// için gerekmedikçe çekilmez.
  Future<void> captureFreshSnapshotForQuestion({bool needsText = true}) async {
    // Para modunda engel analizi çalışmaz; soru geldiyse son kareyi çözümle.
    final frame = _latestFrame;
    if (!hasFreshScene && _yoloReady && frame != null) {
      if (_isWithin(_lastFrameAt, _clock(), sceneMaxAge)) {
        final analysis = await _yoloService
            .detectFrame(frame)
            .timeout(const Duration(seconds: 3), onTimeout: () => null);
        if (analysis != null) _storeAnalysis(analysis);
      }
    }
    if (!needsText) return;

    // Tek kare çekim yalnızca telefon kamerasında; diğer kaynaklarda son kareler kullanılır.
    if (!identical(_activeSource, _phoneCamera)) return;
    final controller = _phoneCamera.controller;
    if (controller == null || !controller.value.isInitialized) return;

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
      final ocrResult = await _ocrService.processImageFilePath(photoPath);
      if (ocrResult != null && ocrResult.rawFullText.isNotEmpty) {
        _storeOcrText(ocrResult.rawFullText);
      }
    } catch (e, st) {
      log.warning(_tag, 'Soru için tek kare çekilemedi', e, st);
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
    await _fpsController.close();
    await _aiReadyController.close();
  }
}
