import 'package:camera/camera.dart';
import 'package:flutter/services.dart';

import '../../core/models/detection_result.dart';
import 'yolo_nms.dart';

/// Android Native Kotlin TFLite + GPU Delegate YOLOv8n (`yolov8n_float16.tflite`)
/// köprüsü. Maksimum hız (~15 FPS / 66 ms aralık) ve kare yığılmasına karşı
/// meşguliyet (busy-drop) koruması ile çalışır.
class YoloService {
  static const MethodChannel _channel = MethodChannel('com.blindvision/yolo');

  bool _isInitialized = false;
  bool _isBusy = false;
  DateTime _lastInferenceAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// Maksimum ~15 FPS hedef aralığı (66 ms).
  final Duration minInterval;

  YoloService({
    this.minInterval = const Duration(milliseconds: 66),
  });

  bool get isInitialized => _isInitialized;
  bool get isBusy => _isBusy;

  Future<bool> initialize({
    String modelPath = 'assets/models/yolov8n_float16.tflite',
    String labelPath = 'assets/models/labels.txt',
  }) async {
    try {
      final ok = await _channel.invokeMethod<bool>(
        'initialize',
        <String, dynamic>{
          'modelPath': modelPath,
          'labelPath': labelPath,
        },
      );
      _isInitialized = ok ?? false;
      return _isInitialized;
    } catch (_) {
      _isInitialized = false;
      return false;
    }
  }

  /// Canlı kamera YUV420 karesini Android Native TFLite motoruna gönderir.
  /// Motor meşgulse veya 66 ms geçmediyse kareyi düşürerek UI'ı akıcı tutar.
  Future<List<DetectionResult>?> detectCameraImage(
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
      final raw = await _channel.invokeMethod<List<dynamic>>(
        'detectYuv420',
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
    } catch (_) {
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
    } catch (_) {
      return const <DetectionResult>[];
    }
  }

  Future<void> dispose() async {
    _isInitialized = false;
    try {
      await _channel.invokeMethod<void>('dispose');
    } catch (_) {}
  }
}
