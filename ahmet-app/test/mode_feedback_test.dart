import 'package:blindvision/core/engines/lost_item_catalog.dart';
import 'package:blindvision/core/engines/object_finder_engine.dart';
import 'package:blindvision/core/models/app_mode.dart';
import 'package:blindvision/core/models/detection_result.dart';
import 'package:blindvision/services/audio/binaural_synthesizer.dart';
import 'package:blindvision/services/audio/haptic_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('4 mod: sıra, titreşim ve ses ayırt edilebilirliği', () {
    test('modlar 0–3 sırasında ve kaydırma döngüseldir', () {
      expect(AppMode.values, <AppMode>[
        AppMode.freeWalk,
        AppMode.lostItem,
        AppMode.money,
        AppMode.market,
      ]);
      for (final mode in AppMode.values) {
        expect(mode.next.previous, mode);
      }
      expect(AppMode.market.next, AppMode.freeWalk);
      expect(AppMode.freeWalk.previous, AppMode.market);
      expect(AppMode.freeWalk.usesObstacleDetection, isTrue);
      expect(AppMode.lostItem.usesObstacleDetection, isTrue);
      expect(AppMode.money.usesObstacleDetection, isFalse);
      expect(AppMode.market.usesObstacleDetection, isFalse);
    });

    test('her modun titreşim örüntüsü farklıdır; darbe sayısı = sıra + 1; hata ayrıdır', () {
      final patterns = AppMode.values.map(HapticService.patternForMode).toList();
      for (var i = 0; i < patterns.length; i++) {
        // [bekleme, darbe, ara, darbe, ...] -> darbe sayısı
        final pulses = (patterns[i].length) ~/ 2;
        expect(pulses, i + 1, reason: AppMode.values[i].name);
      }
      final asStrings = patterns.map((p) => p.join(',')).toSet();
      expect(asStrings.length, AppMode.values.length);
      expect(asStrings.contains(HapticService.errorPattern.join(',')), isFalse);
    });

    test('mod titreşimleri sayılabilir: darbe en az 0,15 s, ara en az 0,3 s', () {
      for (final mode in AppMode.values) {
        final p = HapticService.patternForMode(mode);
        for (var i = 1; i < p.length; i++) {
          // Tek indisler darbe, çift indisler (0 hariç) ara.
          if (i.isOdd) {
            expect(p[i], greaterThanOrEqualTo(150), reason: '${mode.name} darbe');
          } else {
            expect(p[i], greaterThanOrEqualTo(300), reason: '${mode.name} ara');
          }
        }
      }
      // En uzun mod (Market, 4 darbe) 2 saniyeyi geçmez.
      final longest = HapticService.patternForMode(AppMode.market)
          .fold<int>(0, (a, b) => a + b);
      expect(longest, lessThanOrEqualTo(2000));
      // Hata titreşimi kısa darbelerle başlar; mod titreşimiyle karışmaz.
      expect(HapticService.errorPattern[1], lessThan(HapticService.modePulseMs));
    });

    test('her modun kısa sesi farklıdır ve hata sesi pes ve alçalandır', () {
      const synth = BinauralSynthesizer();
      final modeEarcons = <Earcon>[
        Earcon.modeFreeWalk,
        Earcon.modeLostItem,
        Earcon.modeMoney,
        Earcon.modeMarket,
      ];
      final motifs = <String>{};
      for (var i = 0; i < modeEarcons.length; i++) {
        final tones = synth.earconTones(modeEarcons[i]);
        expect(tones.where((t) => t.hz > 0).length, i + 1);
        expect(synth.earconDuration(modeEarcons[i]).inMilliseconds, lessThan(400));
        motifs.add(tones.map((t) => t.hz).join(','));
      }
      expect(motifs.length, 4);

      final error = synth.earconTones(Earcon.error).where((t) => t.hz > 0).toList();
      expect(error.first.hz, greaterThan(error.last.hz));
      expect(error.last.hz, lessThan(synth.earconTones(Earcon.modeFreeWalk).first.hz));
    });
  });

  group('Kayıp Eşya iskeleti', () {
    test('katalog desteklenen ve desteklenmeyen eşyaları ayırır', () {
      expect(LostItemCatalog.resolve('cantami bul'), (item: 'çanta', supported: true));
      expect(LostItemCatalog.resolve('siseyi bul'), (item: 'şişe', supported: true));
      expect(LostItemCatalog.resolve('kutuyu bul'), (item: 'kutu', supported: true));
      expect(LostItemCatalog.resolve('anahtarimi bul'), (item: 'anahtar', supported: false));
      expect(LostItemCatalog.resolve('gozlugumu bul'), (item: 'gözlük', supported: false));
      expect(LostItemCatalog.resolve('sandalye nerede'), isNull);
      expect(
        LostItemCatalog.unsupportedMessage('anahtar'),
        'Henüz anahtar tanıyamıyorum. Şimdilik çanta, şişe, bardak ve kutu bulabilirim.',
      );
    });

    test('"çanta" araması sırt çantası ve el çantası tespitlerini de bulur', () {
      final finder = ObjectFinderEngine();
      finder.setTarget('çanta', matchLabels: LostItemCatalog.supportedItems['çanta']);

      final backpack = DetectionResult.fromCenter(
        label: 'backpack',
        confidence: 0.80,
        cx: 0.20,
        cy: 0.60,
        w: 0.20,
        h: 0.30,
      );
      final hit = finder.evaluate(
        detections: <DetectionResult>[backpack],
        now: DateTime(2026, 12, 22, 12),
      );
      expect(hit, isNotNull);
      expect(hit!.found, isTrue);
      expect(hit.azimuth, lessThan(0));
      expect(hit.spokenHint, contains('çanta bulundu'));
    });
  });
}
