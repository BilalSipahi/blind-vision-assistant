import 'dart:math' as math;

import '../../core/models/detection_result.dart';

/// Saf Dart IoU, Non-Maximum Suppression (NMS) ve platform kanalı
/// çıktı ayrıştırıcısı.
class YoloPostProcessor {
  const YoloPostProcessor._();

  /// İki sınırlayıcı kutu arasındaki Kesişim/Birleşim (IoU) oranını hesaplar.
  static double computeIoU(DetectionResult a, DetectionResult b) {
    final interLeft = math.max(a.left, b.left);
    final interTop = math.max(a.top, b.top);
    final interRight = math.min(a.right, b.right);
    final interBottom = math.min(a.bottom, b.bottom);

    final interW = math.max(0.0, interRight - interLeft);
    final interH = math.max(0.0, interBottom - interTop);
    final interArea = interW * interH;
    if (interArea <= 0.0) return 0.0;

    final unionArea = a.boxAreaRatio + b.boxAreaRatio - interArea;
    if (unionArea <= 0.0) return 0.0;
    return interArea / unionArea;
  }

  /// Aynı sınıfa ait örtüşen kutuları bastırarak en yüksek güvenli tespiti tutar.
  static List<DetectionResult> applyNms(
    List<DetectionResult> detections, {
    double iouThreshold = 0.45,
    double minConfidence = 0.25,
  }) {
    final filtered = detections
        .where((d) => d.confidence >= minConfidence && d.boxAreaRatio > 0.0)
        .toList()
      ..sort((a, b) => b.confidence.compareTo(a.confidence));

    final kept = <DetectionResult>[];
    for (final candidate in filtered) {
      var suppressed = false;
      for (final existing in kept) {
        if (candidate.label == existing.label &&
            computeIoU(candidate, existing) > iouThreshold) {
          suppressed = true;
          break;
        }
      }
      if (!suppressed) {
        kept.add(candidate);
      }
    }
    return kept;
  }

  /// Android Native Kotlin `com.blindvision/yolo` kanalından dönen listeyi
  /// güvenli biçimde [DetectionResult] listesine dönüştürür.
  static List<DetectionResult> parseNativePayload(List<dynamic>? rawList) {
    if (rawList == null || rawList.isEmpty) return const <DetectionResult>[];

    final parsed = <DetectionResult>[];
    for (final item in rawList) {
      if (item is! Map) continue;
      final label = item['label']?.toString().trim();
      final confidence = (item['confidence'] as num?)?.toDouble();
      final left = (item['left'] as num?)?.toDouble();
      final top = (item['top'] as num?)?.toDouble();
      final right = (item['right'] as num?)?.toDouble();
      final bottom = (item['bottom'] as num?)?.toDouble();

      if (label == null ||
          label.isEmpty ||
          confidence == null ||
          left == null ||
          top == null ||
          right == null ||
          bottom == null) {
        continue;
      }

      parsed.add(
        DetectionResult(
          label: label,
          confidence: confidence.clamp(0.0, 1.0),
          left: left.clamp(0.0, 1.0),
          top: top.clamp(0.0, 1.0),
          right: right.clamp(0.0, 1.0),
          bottom: bottom.clamp(0.0, 1.0),
          depthProximity: (item['depthProximity'] as num?)?.toDouble().clamp(0.0, 1.0),
          isUnknownObstacle: item['isUnknownObstacle'] == true,
          trafficLightColor: item['trafficLightColor']?.toString(),
        ),
      );
    }
    return parsed;
  }
}
