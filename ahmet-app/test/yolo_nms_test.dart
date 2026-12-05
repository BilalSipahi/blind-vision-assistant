import 'package:blindvision/core/models/detection_result.dart';
import 'package:blindvision/services/vision/yolo_nms.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('YoloPostProcessor (IoU, NMS ve Native Kanal Ayrıştırma)', () {
    test('IoU hesabı tam örtüşmede 1.0, ayrık kutularda 0.0 verir', () {
      const boxA = DetectionResult(
        label: 'sandalye',
        confidence: 0.9,
        left: 0.2,
        top: 0.2,
        right: 0.6,
        bottom: 0.6,
      );
      const boxFar = DetectionResult(
        label: 'sandalye',
        confidence: 0.8,
        left: 0.7,
        top: 0.7,
        right: 0.9,
        bottom: 0.9,
      );

      expect(YoloPostProcessor.computeIoU(boxA, boxA), closeTo(1.0, 1e-6));
      expect(YoloPostProcessor.computeIoU(boxA, boxFar), 0.0);
    });

    test('NMS aynı sınıfta yüksek örtüşen düşük güvenli kutuyu bastırır, farklı sınıfı korur', () {
      final detections = <DetectionResult>[
        const DetectionResult(
          label: 'insan',
          confidence: 0.92,
          left: 0.20,
          top: 0.20,
          right: 0.60,
          bottom: 0.80,
        ),
        const DetectionResult(
          label: 'insan',
          confidence: 0.71,
          left: 0.22,
          top: 0.21,
          right: 0.59,
          bottom: 0.79,
        ),
        const DetectionResult(
          label: 'sirt cantasi',
          confidence: 0.65,
          left: 0.22,
          top: 0.25,
          right: 0.58,
          bottom: 0.75,
        ),
      ];

      final kept = YoloPostProcessor.applyNms(detections, iouThreshold: 0.45);
      expect(kept.length, 2);
      expect(kept[0].label, 'insan');
      expect(kept[0].confidence, 0.92);
      expect(kept[1].label, 'sirt cantasi');
    });

    test('parseNativePayload geçersiz kayıtları atlar ve koordinatları [0, 1] aralığına kırpar', () {
      final raw = <dynamic>[
        <String, dynamic>{
          'label': 'araba',
          'confidence': 1.2,
          'left': -0.1,
          'top': 0.2,
          'right': 0.8,
          'bottom': 1.3,
        },
        <String, dynamic>{'label': '', 'confidence': 0.5},
        'bozuk_kayit',
      ];

      final parsed = YoloPostProcessor.parseNativePayload(raw);
      expect(parsed.length, 1);
      expect(parsed.first.label, 'araba');
      expect(parsed.first.confidence, 1.0);
      expect(parsed.first.left, 0.0);
      expect(parsed.first.bottom, 1.0);
    });
  });
}
