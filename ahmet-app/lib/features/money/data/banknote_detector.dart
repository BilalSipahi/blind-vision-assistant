import 'package:flutter/services.dart';

import '../../../core/models/detection_result.dart';
import '../../../services/vision/yolo_nms.dart';

/// Para tespit hattı (1. aşama YOLO11s + 2. aşama MobileNetV3 doğrulayıcı).
abstract interface class BanknoteDetector {
  /// Hata olursa fırlatır; ölçümde hata "banknot yok" ile karışmasın diye.
  Future<List<DetectionResult>> detectJpeg(Uint8List jpegBytes);

  /// Ölçüm bitti; tutulan modeller bırakılır.
  Future<void> close();
}

/// Mevcut Kotlin kanalı (`detectCurrencyJpeg`). Motorlar değiştirilmedi;
/// canlı moddaki hattın aynısıdır.
class ChannelBanknoteDetector implements BanknoteDetector {
  const ChannelBanknoteDetector();

  static const MethodChannel _channel = MethodChannel('com.blindvision/yolo');

  @override
  Future<List<DetectionResult>> detectJpeg(Uint8List jpegBytes) async {
    final raw = await _channel.invokeMethod<List<dynamic>>(
      'detectCurrencyJpeg',
      <String, dynamic>{'bytes': jpegBytes},
    );
    return YoloPostProcessor.parseNativePayload(raw);
  }

  @override
  Future<void> close() async {}
}
