import 'package:flutter/services.dart';

import '../../core/models/depth_zone_summary.dart';
import '../../core/models/detection_result.dart';
import '../logging/app_logger.dart';
import 'frame_source.dart';
import 'yolo_nms.dart';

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

/// Bellekte aynı anda yalnızca biri duran tespit modelleri.
enum YoloModel {
  /// Yürüyüş: engel, merdiven, trafik (40 sınıf).
  walking('assets/models/yolo11s_bv40_416.tflite', 'assets/models/labels_bv40.txt', 'assets/models/bv40_meta.json'),

  /// Kayıp Eşya: `yolo11n`, COCO 80 sınıf (FP16, 640).
  household('assets/models/yolo11n_coco_640_fp16.tflite', 'assets/models/labels.txt', '');

  const YoloModel(this.modelPath, this.labelPath, this.metaPath);
  final String modelPath;
  final String labelPath;
  final String metaPath;
}

/// Model yüklenirken derinlik (MiDaS) motoruna ne yapılacağı.
enum DepthLoad { none, keep, reload }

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
    DepthLoad depth = DepthLoad.reload,
  }) async {
    try {
      final ok = await _channel.invokeMethod<bool>(
        'initialize',
        <String, dynamic>{
          'modelPath': modelPath,
          'labelPath': labelPath,
          'metaPath': metaPath,
          'depthModelPath': depthModelPath,
          'depth': depth.name,
        },
      );
      _isInitialized = ok ?? false;
      // Yeniden yüklemede yarım kalmış bir çıkarım kilidi asılı kalmasın.
      if (_isInitialized) _isBusy = false;
      return _isInitialized;
    } catch (e, st) {
      log.warning('YOLO', 'initialize başarısız', e, st);
      _isInitialized = false;
      return false;
    }
  }

  /// Canlı kamera karesini YOLO + MiDaS derinlik motorundan geçirir.
  ///
  /// YUV420 (telefon) karesinde tek çağrıda tespit + derinlik üretilir.
  /// JPEG (ESP32-CAM) karesinde yalnızca YOLO çalışır; derinlik özeti boş döner.
  Future<FrameAnalysisResult?> detectFrame(VisionFrame frame) async {
    if (!_isInitialized || _isBusy) return null;

    final now = DateTime.now();
    if (now.difference(_lastInferenceAt) < minInterval) {
      return null;
    }

    if (frame.isJpeg) {
      _isBusy = true;
      _lastInferenceAt = now;
      try {
        final detections = await detectJpeg(frame.jpegBytes!);
        // Hata "engel yok" sayılmaz: sonuç üretilmez, nöbetçi bunu fark eder.
        if (detections == null) return null;
        return FrameAnalysisResult(
          detections: detections,
          depthSummary: DepthZoneSummary.unavailable,
        );
      } finally {
        _isBusy = false;
      }
    }

    if (!frame.isYuv420) return null;

    _isBusy = true;
    _lastInferenceAt = now;
    try {
      final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'detectFrameWithDepth',
        _yuvArguments(frame),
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
      log.warning('YOLO', 'detectFrame başarısız', e, st);
      return null;
    } finally {
      _isBusy = false;
    }
  }

  /// Tek kare JPEG görüntüsü (ESP32-CAM) üzerinde YOLO çalıştırır.
  /// Analiz yapılamadıysa `null` döner (boş liste = "nesne yok").
  Future<List<DetectionResult>?> detectJpeg(Uint8List jpegBytes) async {
    if (!_isInitialized) return null;
    try {
      final raw = await _channel.invokeMethod<List<dynamic>>(
        'detectJpeg',
        <String, dynamic>{'bytes': jpegBytes},
      );
      return YoloPostProcessor.parseNativePayload(raw);
    } catch (e, st) {
      log.warning('YOLO', 'detectJpeg başarısız', e, st);
      return null;
    }
  }

  /// TL Para Tanıma modunda yerel Türk madeni para (`tr_coins_yolov8_640.tflite`)
  /// ve banknot (`tr_banknotes_yolov8.tflite`) modellerini çalıştırır.
  Future<List<DetectionResult>?> detectCurrencyFrame(VisionFrame frame) async {
    if (_isCurrencyBusy) return null;

    final now = DateTime.now();
    if (now.difference(_lastCurrencyInferenceAt) < currencyMinInterval) {
      return null;
    }
    if (!frame.isJpeg && !frame.isYuv420) return null;

    _isCurrencyBusy = true;
    _lastCurrencyInferenceAt = now;
    try {
      if (frame.isJpeg) return await detectCurrencyJpeg(frame.jpegBytes!);
      final raw = await _channel.invokeMethod<List<dynamic>>(
        'detectCurrencyFrame',
        _yuvArguments(frame),
      );
      return YoloPostProcessor.parseNativePayload(raw);
    } catch (e, st) {
      log.warning('YOLO', 'detectCurrencyFrame başarısız', e, st);
      return null;
    } finally {
      _isCurrencyBusy = false;
    }
  }

  /// Kotlin köprüsünün beklediği YUV420 argümanları (kanal sözleşmesi değişmedi).
  static Map<String, dynamic> _yuvArguments(VisionFrame frame) {
    final planes = frame.yuvPlanes!;
    return <String, dynamic>{
      'yBytes': planes[0].bytes,
      'uBytes': planes[1].bytes,
      'vBytes': planes[2].bytes,
      'width': frame.width,
      'height': frame.height,
      'yRowStride': planes[0].bytesPerRow,
      'uvRowStride': planes[1].bytesPerRow,
      'uvPixelStride': planes[1].bytesPerPixel ?? 1,
      'rotation': frame.rotation,
    };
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

  /// Bu modun kullanmadığı modelleri bellekten atar.
  Future<void> release({bool vision = false, bool currency = false}) async {
    if (vision) {
      _isInitialized = false;
      _isBusy = false;
    }
    try {
      await _channel.invokeMethod<void>('release', <String, dynamic>{'vision': vision, 'currency': currency});
    } catch (e, st) {
      log.warning('YOLO', 'release başarısız', e, st);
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
