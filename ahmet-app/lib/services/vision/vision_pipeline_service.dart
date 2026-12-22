import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/services.dart';

import '../../core/models/app_mode.dart';
import '../../core/models/depth_zone_summary.dart';
import '../../core/models/detection_result.dart';
import '../logging/app_logger.dart';
import 'ocr_vision_service.dart';
import 'yolo_service.dart';

/// Arka kamera akışını yönetip aktif [AppMode]'a göre YOLOv8n (~15 FPS)
/// ve ML Kit OCR / TL Para tanıma motorlarını besleyen birleşik boru hattı.
class VisionPipelineService {
  static const String _tag = 'Kamera';

  VisionPipelineService({
    YoloService? yoloService,
    OcrVisionService? ocrService,
  })  : _yoloService = yoloService ?? YoloService(),
        _ocrService = ocrService ?? OcrVisionService();

  final YoloService _yoloService;
  final OcrVisionService _ocrService;

  CameraController? _cameraController;
  CameraDescription? _rearCamera;
  AppMode _activeMode = AppMode.freeWalk;
  bool _isStreaming = false;
  bool _yoloReady = false;
  bool _isTorchOn = false;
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

  CameraController? get cameraController => _cameraController;
  bool get isCameraReady => _cameraController?.value.isInitialized ?? false;
  bool get isYoloReady => _yoloReady;
  bool get isTorchOn => _isTorchOn;
  AppMode get activeMode => _activeMode;
  List<DetectionResult> get latestDetections => _latestDetections;
  DepthZoneSummary? get latestDepthSummary => _latestDepthSummary;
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
    final controller = _cameraController;
    if (controller == null || !controller.value.isInitialized) {
      _isTorchOn = false;
      return false;
    }
    try {
      await controller.setFlashMode(enabled ? FlashMode.torch : FlashMode.off);
      _isTorchOn = enabled;
      return true;
    } catch (e, st) {
      log.warning('Kamera', 'setTorchEnabled başarısız', e, st);
      return false;
    }
  }

  /// Arka kamerayı hemen açar; Native Android Çift Yapay Zeka (YOLOv8n-OIV7 + MiDaS)
  /// motorlarını arka planda başlatarak önizlemenin hiç beklemeden görünmesini sağlar.
  Future<void> initialize() async {
    if (!_aiInitStarted) {
      _aiInitStarted = true;
      unawaited(_initializeAiModels());
    }
    await _initializeCamera();
  }

  bool _aiInitStarted = false;

  /// Uygulama arka plana geçince kamerayı tamamen bırakır (Android kamera
  /// erişimini arka planda geri alabilir). Denetleyici önce `null` yapılır ki
  /// arayüz serbest bırakılmış denetleyiciyi çizmeye çalışmasın.
  Future<void> suspendCamera() async {
    final controller = _cameraController;
    if (controller == null) return;
    _cameraController = null;
    _isStreaming = false;
    _isTorchOn = false;
    try {
      if (controller.value.isStreamingImages) {
        await controller.stopImageStream();
      }
    } catch (e, st) {
      log.warning(_tag, 'Askıya alırken görüntü akışı durdurulamadı', e, st);
    }
    try {
      await controller.dispose();
    } catch (e, st) {
      log.warning(_tag, 'Kamera denetleyicisi kapatılamadı', e, st);
    }
  }

  /// Ön plana dönünce kamerayı gerekiyorsa sıfırdan kurar ve akışı başlatır.
  /// Kamera çalışır durumdaysa `true` döner.
  Future<bool> resumeCamera() async {
    try {
      if (isCameraReady) {
        await startStream();
      } else {
        await initialize();
      }
      return isCameraReady;
    } catch (e, st) {
      log.error(_tag, 'Kamera yeniden başlatılamadı', e, st);
      return false;
    }
  }

  Future<void> _initializeCamera() async {
    if (isCameraReady) {
      await startStream();
      return;
    }

    final cameras = await availableCameras();
    if (cameras.isEmpty) {
      throw StateError('Cihazda kullanılabilir kamera bulunamadı.');
    }

    _rearCamera = cameras.firstWhere(
      (c) => c.lensDirection == CameraLensDirection.back,
      orElse: () => cameras.first,
    );

    final controller = CameraController(
      _rearCamera!,
      ResolutionPreset.high,
      enableAudio: false,
      imageFormatGroup: ImageFormatGroup.yuv420,
    );
    try {
      await controller.initialize();
    } catch (_) {
      await controller.dispose();
      rethrow;
    }
    _cameraController = controller;

    // Netlik ve sabit dikey piksel oranı için sürekli oto-odak, oto-pozlama ve dikey kilit
    try {
      await _cameraController!.lockCaptureOrientation(DeviceOrientation.portraitUp);
    } catch (e, st) {
      log.warning('Kamera', 'Yön kilidi ayarlanamadı', e, st);
    }
    try {
      await _cameraController!.setFocusMode(FocusMode.auto);
    } catch (e, st) {
      log.warning('Kamera', 'Odak modu ayarlanamadı', e, st);
    }
    try {
      await _cameraController!.setExposureMode(ExposureMode.auto);
    } catch (e, st) {
      log.warning('Kamera', 'Pozlama modu ayarlanamadı', e, st);
    }

    await startStream();
  }

  Future<void> _initializeAiModels() async {
    _yoloReady = await _yoloService.initialize();
    if (!_aiReadyController.isClosed) {
      _aiReadyController.add(_yoloReady);
    }
  }

  Future<void> startStream() async {
    final controller = _cameraController;
    if (controller == null || !controller.value.isInitialized || _isStreaming) {
      return;
    }
    if (controller.value.isStreamingImages) {
      _isStreaming = true;
      return;
    }

    _isStreaming = true;
    final orientation = _rearCamera?.sensorOrientation ?? 90;

    await controller.startImageStream((CameraImage frame) {
      _handleFrame(frame, orientation);
    });
  }

  void _handleFrame(CameraImage frame, int orientation) {
    final now = DateTime.now();

    if (_activeMode.usesObstacleDetection) {
      _yoloService
          .detectCameraFrame(frame, sensorOrientation: orientation)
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
            .processCameraImage(frame, sensorOrientation: orientation)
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
          .detectCurrencyFrame(frame, sensorOrientation: orientation)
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
            .processCameraImage(frame, sensorOrientation: orientation)
            .then((ocrResult) {
          if (ocrResult == null || ocrResult.rawFullText.isEmpty) return;
          _latestOcrRawText = ocrResult.rawFullText;
          if (!_ocrController.isClosed) {
            _ocrController.add(ocrResult);
          }
        });
      }
    } else {
      // Market modunda ML Kit On-Device OCR çalışır (etiket, metin, ilaç SKT).
      _ocrService
          .processCameraImage(frame, sensorOrientation: orientation)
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
            .detectCameraFrame(frame, sensorOrientation: orientation)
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
    final controller = _cameraController;
    if (controller == null || !controller.value.isInitialized) return;

    try {
      final wasStreaming = _isStreaming;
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
      log.warning('Kamera', 'captureFreshSnapshotForQuestion başarısız', e, st);
      // Kare yakalama başarısız olursa son canlı akış verileri kullanılır.
      if (!_isStreaming) {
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

  Future<void> stopStream() async {
    final controller = _cameraController;
    if (controller == null || !_isStreaming) return;
    _isStreaming = false;
    try {
      await controller.stopImageStream();
    } catch (e, st) {
      log.warning('Kamera', 'stopStream başarısız', e, st);
    }
  }

  Future<void> dispose() async {
    await stopStream();
    await _cameraController?.dispose();
    await _yoloService.dispose();
    await _ocrService.dispose();
    await _analysisController.close();
    await _currencyController.close();
    await _ocrController.close();
    await _fpsController.close();
    await _aiReadyController.close();
  }
}
