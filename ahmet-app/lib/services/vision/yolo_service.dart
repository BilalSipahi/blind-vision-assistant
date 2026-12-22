import 'package:camera/camera.dart';
import 'package:flutter/services.dart';

import '../../core/models/depth_zone_summary.dart';
import '../../core/models/detection_result.dart';
import 'yolo_nms.dart';
import '../logging/app_logger.dart';

/// Tek kamera karesi için Çift Yapay Zeka çıktısı:
/// - [detections]: YOLOv8n-OIV7 (601 sınıf) tespitleri (+ her kutunun MiDaS derinliği)
/// - [depthSummary]: MiDaS v2.1 Small Sol/Orta/Sağ bilinmeyen engel + merdiven basamak özeti
class FrameAnalysisResult {
  const FrameAnalysisResult({
    required this.detections,
    required this.depthSummary,
  });

  final List<DetectionResult> detections;
  final DepthZoneSummary depthSummary;
}

/// Android Native Kotlin Çift Yapay Zeka (YOLOv8n-OIV7 416x416 + MiDaS 256x256)
/// LiteRT + GPU Delegate köprüsü.
class YoloService {
  static const MethodChannel _channel = MethodChannel('com.blindvision/yolo');

  bool _isInitialized = false;
  bool _isBusy = false;
  bool _isCurrencyBusy = false;
  DateTime _lastInferenceAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastCurrencyInferenceAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// Hedef hız: ~12–15 FPS (66 ms minimum kare aralığı).
  final Duration minInterval;
  final Duration currencyMinInterval;

  YoloService({
    this.minInterval = const Duration(milliseconds: 66),
    this.currencyMinInterval = const Duration(milliseconds: 260),
  });

  bool get isInitialized => _isInitialized;
  bool get isBusy => _isBusy;

  Future<bool> initialize({
    String modelPath = 'assets/models/yolo11s_bv40_416.tflite',
    String labelPath = 'assets/models/labels_bv40.txt',
    String metaPath = 'assets/models/bv40_meta.json',
    String depthModelPath = 'assets/models/midas_v21_small_256.tflite',
  }) async {
    try {
      final ok = await _channel.invokeMethod<bool>(
        'initialize',
        <String, dynamic>{
          'modelPath': modelPath,
          'labelPath': labelPath,
          'metaPath': metaPath,
          'depthModelPath': depthModelPath,
        },
      );
      _isInitialized = ok ?? false;
      return _isInitialized;
    } catch (e, st) {
      log.warning('YOLO', 'initialize başarısız', e, st);
      _isInitialized = false;
      return false;
    }
  }

  /// Canlı kamera YUV420 karesini tek çağrıda hem YOLOv8n-OIV7 hem MiDaS
  /// derinlik motorundan geçirir.
  Future<FrameAnalysisResult?> detectCameraFrame(
    CameraImage image, {
    required int sensorOrientation,
  }) async {
    if (!_isInitialized || _isBusy) return null;

    final now = DateTime.now();
    if (now.difference(_lastInferenceAt) < minInterval) {
      return null;
    }

    if (image.planes.length < 3) return null;

    _isBusy = true;
    _lastInferenceAt = now;
    try {
      final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'detectFrameWithDepth',
        <String, dynamic>{
          'yBytes': image.planes[0].bytes,
          'uBytes': image.planes[1].bytes,
          'vBytes': image.planes[2].bytes,
          'width': image.width,
          'height': image.height,
          'yRowStride': image.planes[0].bytesPerRow,
          'uvRowStride': image.planes[1].bytesPerRow,
          'uvPixelStride': image.planes[1].bytesPerPixel ?? 1,
          'rotation': sensorOrientation,
        },
      );
      if (raw == null) return null;

      final detections = YoloPostProcessor.parseNativePayload(
        raw['detections'] as List<dynamic>?,
      );
      final depthSummary = DepthZoneSummary.fromMap(
        raw['depth'] as Map<dynamic, dynamic>?,
      );
      return FrameAnalysisResult(
        detections: detections,
        depthSummary: depthSummary,
      );
    } catch (e, st) {
      log.warning('YOLO', 'detectCameraFrame başarısız', e, st);
      return null;
    } finally {
      _isBusy = false;
    }
  }

  /// Tek kare JPEG görüntüsü üzerinde (ör. Bas-Konuş anlık sorgusu) YOLO çalıştırır.
  Future<List<DetectionResult>> detectJpeg(Uint8List jpegBytes) async {
    if (!_isInitialized) return const <DetectionResult>[];
    try {
      final raw = await _channel.invokeMethod<List<dynamic>>(
        'detectJpeg',
        <String, dynamic>{'bytes': jpegBytes},
      );
      return YoloPostProcessor.parseNativePayload(raw);
    } catch (e, st) {
      log.warning('YOLO', 'detectJpeg başarısız', e, st);
      return const <DetectionResult>[];
    }
  }

  /// TL Para Tanıma modunda yerel Türk madeni para (`tr_coins_yolov8_640.tflite`)
  /// ve banknot (`tr_banknotes_yolov8.tflite`) modellerini çalıştırır.
  Future<List<DetectionResult>?> detectCurrencyFrame(
    CameraImage image, {
    required int sensorOrientation,
  }) async {
    if (_isCurrencyBusy) return null;

    final now = DateTime.now();
    if (now.difference(_lastCurrencyInferenceAt) < currencyMinInterval) {
      return null;
    }
    if (image.planes.length < 3) return null;

    _isCurrencyBusy = true;
    _lastCurrencyInferenceAt = now;
    try {
      final raw = await _channel.invokeMethod<List<dynamic>>(
        'detectCurrencyFrame',
        <String, dynamic>{
          'yBytes': image.planes[0].bytes,
          'uBytes': image.planes[1].bytes,
          'vBytes': image.planes[2].bytes,
          'width': image.width,
          'height': image.height,
          'yRowStride': image.planes[0].bytesPerRow,
          'uvRowStride': image.planes[1].bytesPerRow,
          'uvPixelStride': image.planes[1].bytesPerPixel ?? 1,
          'rotation': sensorOrientation,
        },
      );
      return YoloPostProcessor.parseNativePayload(raw);
    } catch (e, st) {
      log.warning('YOLO', 'detectCurrencyFrame başarısız', e, st);
      return null;
    } finally {
      _isCurrencyBusy = false;
    }
  }

  Future<List<DetectionResult>> detectCurrencyJpeg(Uint8List jpegBytes) async {
    try {
      final raw = await _channel.invokeMethod<List<dynamic>>(
        'detectCurrencyJpeg',
        <String, dynamic>{'bytes': jpegBytes},
      );
      return YoloPostProcessor.parseNativePayload(raw);
    } catch (e, st) {
      log.warning('YOLO', 'detectCurrencyJpeg başarısız', e, st);
      return const <DetectionResult>[];
    }
  }

  Future<void> dispose() async {
    _isInitialized = false;
    try {
      await _channel.invokeMethod<void>('dispose');
    } catch (e, st) {
      log.warning('YOLO', 'dispose başarısız', e, st);
    }
  }
}
