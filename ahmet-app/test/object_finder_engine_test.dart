import 'package:blindvision/core/engines/object_finder_engine.dart';
import 'package:blindvision/core/models/detection_result.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ObjectFinderEngine (Eşyamı Bul — İleri Aşama Temel Motoru #4)', () {
    test('hedef nesne kilitlendiğinde kadraja girince yön ve mesafe ipucu üretir', () {
      final finder = ObjectFinderEngine();
      final now = DateTime(2026, 12, 7, 19, 35, 0);

      expect(finder.isActive, isFalse);
      finder.setTarget('kapı');
      expect(finder.isActive, isTrue);

      final miss = finder.evaluate(detections: const <DetectionResult>[], now: now);
      expect(miss, isNotNull);
      expect(miss!.found, isFalse);

      final door = DetectionResult.fromCenter(
        label: 'Door',
        confidence: 0.70,
        cx: 0.80,
        cy: 0.50,
        w: 0.25,
        h: 0.40,
      );
      final hit = finder.evaluate(detections: <DetectionResult>[door], now: now);
      expect(hit, isNotNull);
      expect(hit!.found, isTrue);
      expect(hit.azimuth, greaterThan(0.4));
      expect(hit.spokenHint, contains('kapı bulundu'));
      expect(hit.spokenHint, contains('saat 2 yönünde'));

      finder.clearTarget();
      expect(finder.isActive, isFalse);
    });
  });
}
