import 'package:blindvision/core/engines/scene_tracker.dart';
import 'package:blindvision/core/models/detection_result.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SceneTracker (Zamansal Doğrulama, Etiket Birleştirme & 3-Tekrar Kuralı)', () {
    test('düşük güvenli tek karelik hayalet tespiti eler, 2. karede doğrular; yüksek güvenliyi anında geçirir', () {
      final tracker = SceneTracker();
      final t0 = DateTime(2026, 12, 7, 19, 30, 0);
      final t1 = t0.add(const Duration(milliseconds: 200));

      final weakChair = DetectionResult.fromCenter(
        label: 'Chair',
        confidence: 0.22,
        cx: 0.50,
        cy: 0.55,
        w: 0.25,
        h: 0.25,
      );
      final strongDoor = DetectionResult.fromCenter(
        label: 'Door',
        confidence: 0.55,
        cx: 0.80,
        cy: 0.50,
        w: 0.25,
        h: 0.40,
      );

      final f1 = tracker.updateAndFilter(
        rawCandidates: [
          (detection: weakChair, turkishLabel: 'sandalye', rawDistanceCm: 150),
          (detection: strongDoor, turkishLabel: 'kapı', rawDistanceCm: 180),
        ],
        now: t0,
      );
      expect(f1.map((e) => e.turkishLabel).toList(), <String>['kapı']);

      final f2 = tracker.updateAndFilter(
        rawCandidates: [
          (detection: weakChair, turkishLabel: 'sandalye', rawDistanceCm: 140),
        ],
        now: t1,
      );
      expect(f2.length, 1);
      expect(f2.first.turkishLabel, 'sandalye');
      expect(f2.first.smoothedDistanceCm, 145); // EMA (150*0.5 + 140*0.5)
    });

    test('aynı kutuda örtüşen genel "mobilya" ve spesifik "masa" etiketlerini yalnızca "masa" olarak birleştirir', () {
      final tracker = SceneTracker();
      final now = DateTime(2026, 12, 7, 19, 30, 0);

      final tableBox = DetectionResult.fromCenter(
        label: 'Table',
        confidence: 0.50,
        cx: 0.50,
        cy: 0.55,
        w: 0.40,
        h: 0.35,
      );
      final furnitureBox = DetectionResult.fromCenter(
        label: 'Furniture',
        confidence: 0.70,
        cx: 0.51,
        cy: 0.55,
        w: 0.41,
        h: 0.36,
      );

      final result = tracker.updateAndFilter(
        rawCandidates: [
          (detection: furnitureBox, turkishLabel: 'mobilya', rawDistanceCm: 120),
          (detection: tableBox, turkishLabel: 'masa', rawDistanceCm: 120),
        ],
        now: now,
      );

      expect(result.length, 1);
      expect(result.first.turkishLabel, 'masa');
    });

    test('durgunluk 3-tekrar-sonra-bekle kuralı ve rollbackSpoken eksiksiz çalışır', () {
      final tracker = SceneTracker();
      final t0 = DateTime(2026, 12, 7, 19, 30, 0);
      const cd = Duration(seconds: 3);

      // 1., 2. ve 3. tekrarlara izin verilir
      for (var i = 0; i < 3; i++) {
        final t = t0.add(Duration(seconds: i * 4));
        expect(
          tracker.canAnnounce(
            objectKey: 'masa',
            direction: 'Önünde',
            distanceCm: 120,
            cooldown: cd,
            now: t,
          ),
          isTrue,
        );
        tracker.recordSpoken(
          objectKey: 'masa',
          direction: 'Önünde',
          distanceCm: 120,
          now: t,
        );
      }

      expect(tracker.repeatCountFor('masa'), 3);

      // 4. kez aynı yerde duruyorsa artık susup kullanıcıyı bekler!
      final t4 = t0.add(const Duration(seconds: 16));
      tracker.markSeen('masa', t4);
      expect(
        tracker.canAnnounce(
          objectKey: 'masa',
          direction: 'Önünde',
          distanceCm: 110, // sadece 10 cm oynamış (< 35 cm)
          cooldown: cd,
          now: t4,
        ),
        isFalse,
      );

      // Kullanıcı 45 cm yaklaşınca (>= 35 cm) tekrar anons açılır!
      expect(
        tracker.canAnnounce(
          objectKey: 'masa',
          direction: 'Önünde',
          distanceCm: 75,
          cooldown: cd,
          now: t4,
        ),
        isTrue,
      );

      // Rollback testi: son kayıt geri alınınca sayaç eski haline döner
      tracker.recordSpoken(
        objectKey: 'masa',
        direction: 'Önünde',
        distanceCm: 75,
        now: t4,
      );
      expect(tracker.repeatCountFor('masa'), 1);
      tracker.rollbackSpoken('masa');
      expect(tracker.repeatCountFor('masa'), 3);
    });
  });
}
