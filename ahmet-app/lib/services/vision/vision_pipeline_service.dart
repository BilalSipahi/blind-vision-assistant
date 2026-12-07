import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/services.dart';

import '../../core/models/app_mode.dart';
import '../../core/models/depth_zone_summary.dart';
import '../../core/models/detection_result.dart';
import 'ocr_vision_service.dart';
import 'yolo_service.dart';

/// Arka kamera akışını yönetip aktif [AppMode]'a göre YOLOv8n (~15 FPS)
/// ve ML Kit OCR / TL Para tanıma motorlarını besleyen birleşik boru hattı.
class VisionPipelineService {
  VisionPipelineService({
    YoloService? yoloService,
    OcrVisionService? ocrService,
  })  : _yoloService = yoloService ?? YoloService(),
        _ocrService = ocrService ?? OcrVisionService();

  final YoloService _yoloService;
  final OcrVisionService _ocrService;

  CameraController? _cameraController;
  CameraDescription? _rearCamera;
  AppMode _activeMode = AppMode.objectDetection;
  bool _isStreaming = false;
  bool _yoloReady = false;

  List<DetectionResult> _latestDetections = const <DetectionResult>[];
  DepthZoneSummary? _latestDepthSummary;
  String _latestOcrRawText = '';
  double _currentFps = 0.0;
  int _framesInSecond = 0;
  DateTime _fpsWindowStart = DateTime.now();

  final StreamController<FrameAnalysisResult> _analysisController =
      StreamController<FrameAnalysisResult>.broadcast();
  final StreamController<OcrScanResult> _ocrController =
      StreamController<OcrScanResult>.broadcast();
  final StreamController<double> _fpsController =
      StreamController<double>.broadcast();
  final StreamController<bool> _aiReadyController =
      StreamController<bool>.broadcast();

  CameraController? get cameraController => _cameraController;
  bool get isCameraReady => _cameraController?.value.isInitialized ?? false;
  bool get isYoloReady => _yoloReady;
  AppMode get activeMode => _activeMode;
  List<DetectionResult> get latestDetections => _latestDetections;
  DepthZoneSummary? get latestDepthSummary => _latestDepthSummary;
  String get latestOcrRawText => _latestOcrRawText;
  double get currentFps => _currentFps;

  Stream<FrameAnalysisResult> get analysisStream => _analysisController.stream;
  Stream<OcrScanResult> get ocrStream => _ocrController.stream;
  Stream<double> get fpsStream => _fpsController.stream;
  Stream<bool> get aiReadyStream => _aiReadyController.stream;

  void setMode(AppMode mode) {
    _activeMode = mode;
  }

  /// Arka kamerayı hemen açar; Native Android Çift Yapay Zeka (YOLOv8n-OIV7 + MiDaS)
  /// motorlarını arka planda başlatarak önizlemenin hiç beklemeden görünmesini sağlar.
  Future<void> initialize() async {
    unawaited(_initializeAiModels());

    final cameras = await availableCameras();
    if (cameras.isEmpty) {
      throw StateError('Cihazda kullanılabilir kamera bulunamadı.');
    }

    _rearCamera = cameras.firstWhere(
      (c) => c.lensDirection == CameraLensDirection.back,
      orElse: () => cameras.first,
    );

    _cameraController = CameraController(
      _rearCamera!,
      ResolutionPreset.high,
      enableAudio: false,
      imageFormatGroup: ImageFormatGroup.yuv420,
    );

    await _cameraController!.initialize();

    // Netlik ve sabit dikey piksel oranı için sürekli oto-odak, oto-pozlama ve dikey kilit
    try {
      await _cameraController!.lockCaptureOrientation(DeviceOrientation.portraitUp);
    } catch (_) {}
    try {
      await _cameraController!.setFocusMode(FocusMode.auto);
    } catch (_) {}
    try {
      await _cameraController!.setExposureMode(ExposureMode.auto);
    } catch (_) {}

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

    _isStreaming = true;
    final orientation = _rearCamera?.sensorOrientation ?? 90;

    await controller.startImageStream((CameraImage frame) {
      _handleFrame(frame, orientation);
    });
  }

  void _handleFrame(CameraImage frame, int orientation) {
    if (_activeMode == AppMode.objectDetection) {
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
    } else {
      // Metin Okuma veya TL Para Tanıma modunda ML Kit On-Device OCR çalışır.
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
    } catch (_) {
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
    } catch (_) {}
  }

  Future<void> dispose() async {
    await stopStream();
    await _cameraController?.dispose();
    await _yoloService.dispose();
    await _ocrService.dispose();
    await _analysisController.close();
    await _ocrController.close();
    await _fpsController.close();
    await _aiReadyController.close();
  }
}
