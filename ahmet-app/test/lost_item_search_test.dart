import 'package:blindvision/core/models/detection_result.dart';
import 'package:blindvision/features/modes/lost_item/lost_item_search.dart';
import 'package:flutter_test/flutter_test.dart';

/// Merkezi (x, y) ve kenar uzunluğu [size] olan kare kutu.
DetectionResult _box(double x, double y, double size) => DetectionResult(
  label: 'cup',
  confidence: 0.8,
  left: x - size / 2,
  right: x + size / 2,
  top: y - size / 2,
  bottom: y + size / 2,
);

List<String> _spoken(List<LostItemSearchEvent> events) => <String>[
  for (final e in events)
    if (e is SearchSpeak) e.text,
];

void main() {
  final t0 = DateTime(2026, 12, 22, 12);
  Duration ms(int v) => Duration(milliseconds: v);

  group('LostItemSearch — yön ve yakınlık hesabı', () {
    test('görüntüdeki yer Türkçe yöne çevrilir', () {
      expect(LostItemSearch.describeDirection(0.5, 0.5), 'tam önünde');
      expect(LostItemSearch.describeDirection(0.2, 0.5), 'solda');
      expect(LostItemSearch.describeDirection(0.8, 0.5), 'sağda');
      expect(
        LostItemSearch.describeDirection(0.5, 0.8),
        'önünde, biraz aşağıda',
      );
      expect(
        LostItemSearch.describeDirection(0.2, 0.2),
        'solda, biraz yukarıda',
      );
      expect(
        LostItemSearch.describeDirection(0.8, 0.9),
        'sağda, biraz aşağıda',
      );
    });

    test('titreşim aralığı yaklaştıkça kısalır (0,9 s → 0,15 s)', () {
      expect(LostItemSearch.pulseInterval(0.0), ms(900));
      expect(LostItemSearch.pulseInterval(0.30), ms(150));
      expect(LostItemSearch.pulseInterval(0.9), ms(150));
      expect(
        LostItemSearch.pulseInterval(0.05),
        greaterThan(LostItemSearch.pulseInterval(0.15)),
      );
    });

    test('"elini uzat" için eşya hem ortada hem büyük olmalı', () {
      expect(LostItemSearch.isWithinReach(_box(0.5, 0.5, 0.6)), isTrue);
      expect(LostItemSearch.isWithinReach(_box(0.5, 0.5, 0.3)), isFalse);
      expect(LostItemSearch.isWithinReach(_box(0.2, 0.5, 0.6)), isFalse);
    });
  });

  group('LostItemSearch — arama akışı', () {
    test(
      'tek karelik tespite kanmaz; ikinci karede yön ve mesafe söylenir',
      () {
        final s = LostItemSearch(item: 'bardak', startedAt: t0);
        final box = _box(0.2, 0.8, 0.1);

        expect(_spoken(s.onFrame(box, t0)), isEmpty);
        expect(s.isVisible, isFalse);

        final events = s.onFrame(box, t0.add(ms(100)), distanceText: '2 metre');
        expect(_spoken(events), <String>[
          'Bardak görüldü. Solda, biraz aşağıda, 2 metre.',
        ]);
        expect(s.isVisible, isTrue);
        expect(events.whereType<SearchPulse>(), hasLength(1));
      },
    );

    test('arada boş kare gelirse sayaç sıfırlanır', () {
      final s = LostItemSearch(item: 'bardak', startedAt: t0);
      final box = _box(0.5, 0.5, 0.1);
      s.onFrame(box, t0);
      s.onFrame(null, t0.add(ms(100)));
      expect(_spoken(s.onFrame(box, t0.add(ms(200)))), isEmpty);
    });

    test(
      'aynı yön 4 sn\'de bir tekrarlanır; yön değişince 1,5 sn sonra söylenir',
      () {
        final s = LostItemSearch(item: 'şişe', startedAt: t0);
        final left = _box(0.2, 0.5, 0.1);
        final right = _box(0.8, 0.5, 0.1);
        s.onFrame(left, t0);
        expect(_spoken(s.onFrame(left, t0.add(ms(100)))), <String>[
          'Şişe görüldü. Solda.',
        ]);
        expect(_spoken(s.onFrame(left, t0.add(ms(3000)))), isEmpty);
        expect(_spoken(s.onFrame(left, t0.add(ms(4200)))), <String>['Solda.']);

        // Yön değişti ama 1,5 sn dolmadı.
        expect(_spoken(s.onFrame(right, t0.add(ms(5000)))), isEmpty);
        expect(_spoken(s.onFrame(right, t0.add(ms(5800)))), <String>['Sağda.']);
      },
    );

    test('eşya büyüdükçe titreşimler sıklaşır', () {
      int pulsesFor(double size) {
        final s = LostItemSearch(item: 'bardak', startedAt: t0);
        final box = _box(0.2, 0.5, size);
        var count = 0;
        // 2 saniye boyunca 50 ms'de bir kare.
        for (var t = 0; t <= 2000; t += 50) {
          count += s
              .onFrame(box, t0.add(ms(t)))
              .whereType<SearchPulse>()
              .length;
        }
        return count;
      }

      final far = pulsesFor(0.1); // alan 0,01
      final near = pulsesFor(0.5); // alan 0,25
      expect(far, inInclusiveRange(2, 3));
      expect(near, greaterThan(far * 2));
    });

    test('ortada ve çok yakınsa "elini uzat" deyip biter', () {
      final s = LostItemSearch(item: 'kutu', startedAt: t0);
      final box = _box(0.5, 0.5, 0.6);
      s.onFrame(box, t0);
      final events = s.onFrame(box, t0.add(ms(100)));
      final speak = events.whereType<SearchSpeak>().single;
      expect(speak.text, 'Kutu tam önünde, çok yakın. Elini uzat.');
      expect(speak.isFinal, isTrue);
      expect(events.whereType<SearchEnded>().single.found, isTrue);
      expect(s.isEnded, isTrue);
      expect(s.tick(t0.add(const Duration(minutes: 1))), isEmpty);
    });

    test('görüntüden çıkınca "kayboldu" denir ve titreşim durur', () {
      final s = LostItemSearch(item: 'bardak', startedAt: t0);
      final box = _box(0.2, 0.5, 0.2);
      s.onFrame(box, t0);
      s.onFrame(box, t0.add(ms(100)));

      expect(s.tick(t0.add(ms(1000))).whereType<SearchPulse>(), isEmpty);
      final lost = s.tick(t0.add(ms(1700))).whereType<SearchSpeak>().single;
      expect(lost.text, 'Bardak kayboldu. Telefonu yavaşça geri çevir.');
      expect(lost.important, isTrue);
      expect(s.isVisible, isFalse);
      expect(s.tick(t0.add(ms(2000))), isEmpty);
    });

    test('hiç görülmezse 30 sn sonra vazgeçer', () {
      final s = LostItemSearch(item: 'çanta', startedAt: t0);
      expect(s.tick(t0.add(const Duration(seconds: 29))), isEmpty);
      final events = s.tick(t0.add(const Duration(seconds: 30)));
      expect(_spoken(events), <String>[
        'Çanta görünmedi. Başka bir yerde deneyelim.',
      ]);
      expect(events.whereType<SearchEnded>().single.found, isFalse);
    });

    test('görülüp kaybolduysa son görülmeden 30 sn sonra biter', () {
      final s = LostItemSearch(item: 'çanta', startedAt: t0);
      final box = _box(0.5, 0.5, 0.1);
      s.onFrame(box, t0.add(const Duration(seconds: 10)));
      s.onFrame(box, t0.add(const Duration(seconds: 10, milliseconds: 100)));
      s.tick(t0.add(const Duration(seconds: 12)));
      expect(s.tick(t0.add(const Duration(seconds: 39))), isEmpty);
      expect(_spoken(s.tick(t0.add(const Duration(seconds: 41)))), <String>[
        'Çanta bir süredir görünmüyor. Arama bitti.',
      ]);
    });

    test('iptal edilen arama hiçbir şey söylemez', () {
      final s = LostItemSearch(item: 'şişe', startedAt: t0)..cancel();
      expect(s.onFrame(_box(0.5, 0.5, 0.6), t0), isEmpty);
      expect(s.tick(t0.add(const Duration(minutes: 1))), isEmpty);
    });
  });
}
