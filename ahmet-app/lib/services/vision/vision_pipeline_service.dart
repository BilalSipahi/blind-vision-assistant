import 'dart:async';

import 'package:camera/camera.dart';

import '../../core/models/app_mode.dart';
import '../../core/models/depth_zone_summary.dart';
import '../../core/models/detection_result.dart';
import '../../core/models/scene_data.dart';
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
  })  : _yoloService = yoloService ?? YoloService(),
        _ocrService = ocrService ?? OcrVisionService(),
        _phoneCamera = phoneCamera ?? PhoneCameraFrameSource() {
    _activeSource = _phoneCamera;
  }

  final YoloService _yoloService;
  final OcrVisionService _ocrService;
  final PhoneCameraFrameSource _phoneCamera;
  late FrameSource _activeSource;
  StreamSubscription<VisionFrame>? _frameSub;

  AppMode _activeMode = AppMode.freeWalk;
  bool _yoloReady = false;
  bool _isTorchOn = false;
  bool _aiInitStarted = false;
  DateTime _lastAuxOcrAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastAuxYoloAt = DateTime.fromMillisecondsSinceEpoch(0);

  List<DetectionResult> _latestDetections = const <DetectionResult>[];
  DepthZoneSummary? _latestDepthSummary;
  String _latestOcrRawText = '';
  double _currentFps = 0.0;
  int _framesInSecond = 0;
  DateTime _fpsWindowStart = DateTime.now();

  final StreamController<FrameAnalysisResult> _analysisController =
      StreamController<FrameAnalysisResult>.broadcast();
  final StreamController<List<DetectionResult>> _currencyController =
      StreamController<List<DetectionResult>>.broadcast();
  final StreamController<OcrScanResult> _ocrController =
      StreamController<OcrScanResult>.broadcast();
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
  bool get isTorchOn => _isTorchOn;
  AppMode get activeMode => _activeMode;
  FrameSource get activeSource => _activeSource;
  @override
  List<DetectionResult> get latestDetections => _latestDetections;
  @override
  DepthZoneSummary? get latestDepthSummary => _latestDepthSummary;
  @override
  String get latestOcrRawText => _latestOcrRawText;
  double get currentFps => _currentFps;

  Stream<FrameAnalysisResult> get analysisStream => _analysisController.stream;
  Stream<List<DetectionResult>> get currencyStream => _currencyController.stream;
  Stream<OcrScanResult> get ocrStream => _ocrController.stream;
  Stream<double> get fpsStream => _fpsController.stream;
  Stream<bool> get aiReadyStream => _aiReadyController.stream;

  void setMode(AppMode mode) {
    _activeMode = mode;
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
    if (!_aiInitStarted) {
      _aiInitStarted = true;
      unawaited(_initializeAiModels());
    }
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

  Future<void> _initializeAiModels() async {
    _yoloReady = await _yoloService.initialize();
    if (!_aiReadyController.isClosed) {
      _aiReadyController.add(_yoloReady);
    }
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
    final now = DateTime.now();
    _latestFrame = frame;

    if (_activeMode.usesObstacleDetection) {
      _yoloService
          .detectFrame(frame)
          .then((analysis) {
        if (analysis == null) return;
        _latestDetections = analysis.detections;
        _latestDepthSummary = analysis.depthSummary;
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
            _latestOcrRawText = ocrResult.rawFullText;
          }
        });
      }
    } else if (_activeMode == AppMode.money) {
      // TL Para Tanıma Modu: Çift YOLO (Madeni Para 5kr-1TL + Banknot 5-200TL)
      // + tamamlayıcı OCR (5 TL madeni para ve banknot metin doğrulaması).
      _yoloService
          .detectCurrencyFrame(frame)
          .then((currencyDets) {
        if (currencyDets == null) return;
        _latestDetections = currencyDets;
        _recordFpsTick();
        if (!_currencyController.isClosed) {
          _currencyController.add(currencyDets);
        }
      });

      if (now.difference(_lastAuxOcrAt) >= const Duration(milliseconds: 650)) {
        _lastAuxOcrAt = now;
        _ocrService
            .processFrame(frame)
            .then((ocrResult) {
          if (ocrResult == null || ocrResult.rawFullText.isEmpty) return;
          _latestOcrRawText = ocrResult.rawFullText;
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
        _latestOcrRawText = ocrResult.rawFullText;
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
          _latestDetections = analysis.detections;
          _latestDepthSummary = analysis.depthSummary;
          if (!_analysisController.isClosed) {
            _analysisController.add(analysis);
          }
        });
      }
    }
  }

  /// Bas-Konuş sorusu geldiğinde o anki tek kare üzerinde hem OCR hem YOLO
  /// çalıştırarak güncel sahne verisini garantiler.
  Future<void> captureFreshSnapshotForQuestion() async {
    // Tek kare çekim yalnızca telefon kamerasında; diğer kaynaklarda son kareler kullanılır.
    if (!identical(_activeSource, _phoneCamera)) return;
    final controller = _phoneCamera.controller;
    if (controller == null || !controller.value.isInitialized) return;

    try {
      final wasStreaming = _phoneCamera.isRunning;
      if (wasStreaming) {
        await stopStream();
      }
      final xFile = await controller.takePicture();
      final bytes = await xFile.readAsBytes();

      final ocrFuture = _ocrService.processImageFilePath(xFile.path);
      final yoloFuture = _yoloService.detectJpeg(bytes);

      final ocrResult = await ocrFuture;
      final yoloResult = await yoloFuture;

      if (ocrResult != null && ocrResult.rawFullText.isNotEmpty) {
        _latestOcrRawText = ocrResult.rawFullText;
      }
      if (yoloResult.isNotEmpty) {
        _latestDetections = yoloResult;
      }

      if (wasStreaming) {
        await startStream();
      }
    } catch (e, st) {
      log.warning(_tag, 'Soru için tek kare çekilemedi', e, st);
      // Kare yakalama başarısız olursa son canlı akış verileri kullanılır.
      if (!_phoneCamera.isRunning) {
        await startStream();
      }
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
    await stopStream();
    if (!identical(_activeSource, _phoneCamera)) await _activeSource.dispose();
    await _phoneCamera.dispose();
    await _yoloService.dispose();
    await _ocrService.dispose();
    await _analysisController.close();
    await _currencyController.close();
    await _ocrController.close();
    await _fpsController.close();
    await _aiReadyController.close();
  }
}
