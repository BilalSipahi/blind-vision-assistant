import 'package:blindvision/core/engines/currency_parser.dart';
import 'package:blindvision/core/engines/text_cleaner.dart';
import 'package:blindvision/core/models/detection_result.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('TextCleaner & SKT Tarih Ayıklama', () {
    test('OCR parazitlerini ve tek harfli gürültüleri temizler, Türkçe harfleri korur', () {
      expect(
        TextCleaner.cleanAndValidate('a  B  Şişli  Eğitim  1  Araştırma @#'),
        'Şişli Eğitim Araştırma',
      );
      expect(TextCleaner.cleanAndValidate('x 1 ! ?'), isNull);
    });

    test('ilaç kutusundaki SKT/TETT/EXP son kullanma tarihini doğru yakalar', () {
      expect(
        TextCleaner.extractExpirationDate('PAROL 500 MG ÜRT: 02.2025 SKT: 02.2028'),
        '02.2028',
      );
      expect(
        TextCleaner.extractExpirationDate('LOT 8842 EXP: 15/11/2027'),
        '15/11/2027',
      );
      expect(
        TextCleaner.extractExpirationDate('Üretim 01.03.2025 Bitiş 01.03.2029'),
        '01.03.2029',
      );
    });
  });

  group('CurrencyParser (Türk Lirası Banknot Tanıma)', () {
    test('fiyatı tarih sanmaz, karışık sırada en ileri tarihi seçer', () {
      expect(TextCleaner.extractExpirationDate('SÜT 1L 12.50 TL'), isNull);
      expect(TextCleaner.extractExpirationDate('Fiyat 10.30'), isNull);
      expect(TextCleaner.extractExpirationDate('05/28'), '05/28');
      expect(
        TextCleaner.extractExpirationDate('01.03.2029 01.03.2025'),
        '01.03.2029',
      );
    });

    test('etiketsiz tarihte kesin konuşmaz, geçmiş tarihte uyarır', () {
      final now = DateTime(2026, 12, 25);
      expect(
        TextCleaner.describeExpiration('SKT: 12.2026', now: now),
        'Son kullanma tarihi 12.2026.',
      );
      expect(
        TextCleaner.describeExpiration('SKT: 11.2026', now: now),
        'Son kullanma tarihi 11.2026. Dikkat, bu tarih geçmiş.',
      );
      expect(
        TextCleaner.describeExpiration('01.03.2029', now: now),
        contains('son kullanma tarihi olabilir'),
      );
      expect(TextCleaner.describeExpiration('Süt', now: now), isNull);
      expect(TextCleaner.lastValidDay('45.13.2027'), isNull);
    });

    test('bağlamlı banknot metninden kupürü doğru tanır (200 vs 20 karışmaz)', () {
      expect(
        CurrencyParser.parseFromText('TÜRKİYE CUMHURİYET MERKEZ BANKASI 200 TÜRK LİRASI'),
        '200 Türk Lirası',
      );
      expect(
        CurrencyParser.parseFromText('50 TL MERKEZ BANKASI'),
        '50 Türk Lirası',
      );
    });

    test('bağlam zorunluyken sıradan tabeladaki sayıyı para sanmaz', () {
      expect(
        CurrencyParser.parseFromText('HIZ SINIRI 50 KM', requireContext: true),
        isNull,
      );
    });

    test('cooldown içinde aynı banknotu tekrar tekrar seslendirmez', () {
      final parser = CurrencyParser(cooldown: const Duration(seconds: 3));
      final t0 = DateTime(2026, 12, 5, 15, 0, 0);

      expect(
        parser.evaluateWithCooldown('100 TÜRK LİRASI', now: t0),
        '100 Türk Lirası',
      );
      expect(
        parser.evaluateWithCooldown('100 TÜRK LİRASI', now: t0.add(const Duration(seconds: 1))),
        isNull,
      );
      expect(
        parser.evaluateWithCooldown('100 TÜRK LİRASI', now: t0.add(const Duration(seconds: 4))),
        '100 Türk Lirası',
      );
    });
  });

  group('CurrencyVisionEngine (Madeni Para + Banknot Çift YOLO & Toplam Tutar)', () {
    test('tüm Türk madeni paralarını (5kr-1TL) ve banknotları (5-200TL) doğru ayrıştırır', () {
      final oneTl = DetectionResult.fromCenter(
        label: 'coin_100',
        confidence: 0.88,
        cx: 0.5,
        cy: 0.5,
        w: 0.2,
        h: 0.2,
      );
      final fiftyKr = DetectionResult.fromCenter(
        label: 'coin_50',
        confidence: 0.84,
        cx: 0.3,
        cy: 0.5,
        w: 0.18,
        h: 0.18,
      );
      final hundredNote = DetectionResult.fromCenter(
        label: 'banknote_100lira',
        confidence: 0.91,
        cx: 0.7,
        cy: 0.5,
        w: 0.4,
        h: 0.25,
      );

      expect(CurrencyVisionEngine.parseDetection(oneTl)!.valueKurus, 100);
      expect(CurrencyVisionEngine.parseDetection(fiftyKr)!.valueKurus, 50);
      expect(CurrencyVisionEngine.parseDetection(hundredNote)!.valueKurus, 10000);
      expect(CurrencyVisionEngine.formatOverlayLabel(oneTl), '1 TL %88');
      expect(CurrencyVisionEngine.formatOverlayLabel(fiftyKr), '50 kr %84');
      expect(CurrencyVisionEngine.formatOverlayLabel(hundredNote), '100 TL %91');
    });

    test('birden fazla madeni para ve banknotu toplayıp doğal Türkçe sesli özet üretir', () {
      final engine = CurrencyVisionEngine();
      final t0 = DateTime(2026, 12, 14, 14, 0, 0);

      final detections = <DetectionResult>[
          DetectionResult.fromCenter(
            label: 'banknote_100lira',
            confidence: 0.92,
            cx: 0.25,
            cy: 0.50,
            w: 0.36,
            h: 0.22,
          ),
          DetectionResult.fromCenter(
            label: 'coin_100',
            confidence: 0.86,
            cx: 0.65,
            cy: 0.40,
            w: 0.14,
            h: 0.14,
          ),
          DetectionResult.fromCenter(
            label: 'coin_100',
            confidence: 0.84,
            cx: 0.82,
            cy: 0.40,
            w: 0.14,
            h: 0.14,
          ),
          DetectionResult.fromCenter(
            label: 'coin_50',
            confidence: 0.80,
            cx: 0.72,
            cy: 0.68,
            w: 0.12,
            h: 0.12,
          ),
        ];
      expect(engine.evaluate(detections: detections, now: t0).shouldSpeak, isFalse);
      final res = engine.evaluate(
        detections: detections,
        now: t0.add(const Duration(milliseconds: 300)),
      );

      expect(res.totalKurus, 10250);
      expect(res.shouldSpeak, isTrue);
      expect(
        res.summaryText,
        '1 adet 100 lira banknot, 2 adet 1 lira, 1 adet 50 kuruş. Toplam 102 lira 50 kuruş.',
      );
    });

    test('banknot içine düşen sahte madeni para tespitini (filigran/amblem) otomatik eler', () {
      final engine = CurrencyVisionEngine();
      final t0 = DateTime(2026, 12, 14, 14, 5, 0);

      final res = engine.evaluate(
        detections: <DetectionResult>[
          DetectionResult.fromCenter(
            label: 'banknote_200lira',
            confidence: 0.90,
            cx: 0.50,
            cy: 0.50,
            w: 0.60,
            h: 0.35,
          ),
          // Merkez koordinatı banknot kutusunun tam içinde -> sahte madeni para!
          DetectionResult.fromCenter(
            label: 'coin_100',
            confidence: 0.78,
            cx: 0.48,
            cy: 0.50,
            w: 0.10,
            h: 0.10,
          ),
        ],
        now: t0,
      );

      expect(res.items.length, 1);
      expect(res.totalKurus, 20000);
      expect(res.summaryText, '200 Türk Lirası banknot.');
    });

    test('5 TL madeni parayı hem bağıl çap oranından (1.076x) hem OCR ipucundan doğru terfi ettirir', () {
      final engine = CurrencyVisionEngine();
      final t0 = DateTime(2026, 12, 14, 14, 10, 0);

      // 1) Aynı karede 1 TL (çap 0.140) ve 5 TL (çap 0.151 -> oran 1.078x)
      final ratioEval = engine.evaluate(
        detections: <DetectionResult>[
          DetectionResult.fromCenter(
            label: 'coin_100',
            confidence: 0.85,
            cx: 0.30,
            cy: 0.50,
            w: 0.140,
            h: 0.140,
          ),
          DetectionResult.fromCenter(
            label: 'coin_100',
            confidence: 0.85,
            cx: 0.70,
            cy: 0.50,
            w: 0.151,
            h: 0.151,
          ),
        ],
        now: t0,
      );
      expect(ratioEval.totalKurus, 600);
      expect(ratioEval.summaryText, contains('5 lira madeni para'));
      expect(ratioEval.summaryText, contains('Toplam 6 Türk Lirası'));

      // 2) Tek başına 5 TL madeni para + OCR "5 TÜRK LİRASI"
      engine.reset();
      final ocrEval = engine.evaluate(
        detections: <DetectionResult>[
          DetectionResult.fromCenter(
            label: 'coin_100',
            confidence: 0.82,
            cx: 0.50,
            cy: 0.50,
            w: 0.22,
            h: 0.22,
          ),
        ],
        ocrRawText: 'TÜRKİYE CUMHURİYETİ 5 TÜRK LİRASI',
        now: t0.add(const Duration(seconds: 5)),
      );
      expect(ocrEval.totalKurus, 500);
      expect(ocrEval.summaryText, '5 Türk Lirası madeni para.');
    });

    test('orta güvenli tespitlerde 2-kare kararlılık bekler ve aynı toplamı cooldown içinde tekrarlamaz', () {
      final engine = CurrencyVisionEngine();
      final t0 = DateTime(2026, 12, 14, 14, 15, 0);
      final coin25 = <DetectionResult>[
        DetectionResult.fromCenter(
          label: 'coin_25',
          confidence: 0.55,
          cx: 0.5,
          cy: 0.5,
          w: 0.14,
          h: 0.14,
        ),
      ];

      final frame1 = engine.evaluate(detections: coin25, now: t0);
      final frame2 = engine.evaluate(
        detections: coin25,
        now: t0.add(const Duration(milliseconds: 300)),
      );
      final frame3Cooldown = engine.evaluate(
        detections: coin25,
        now: t0.add(const Duration(seconds: 1)),
      );

      expect(frame1.shouldSpeak, isFalse); // 1. kare -> 2-kare onayı bekleniyor
      expect(frame2.shouldSpeak, isTrue);  // 2. kare -> onaylandı!
      expect(frame2.summaryText, '25 kuruş.');
      expect(frame3Cooldown.shouldSpeak, isFalse); // cooldown içinde tekrarlanmaz
    });

    test('birleşik 12-sınıf hibrit model etiketlerini (coin_500 ve banknote_5..200) doğrudan tanır', () {
      final engine = CurrencyVisionEngine();
      final t0 = DateTime(2026, 12, 14, 18, 0, 0);

      final detections = <DetectionResult>[
          DetectionResult.fromCenter(
            label: 'banknote_50',
            confidence: 0.94,
            cx: 0.25,
            cy: 0.50,
            w: 0.38,
            h: 0.22,
          ),
          DetectionResult.fromCenter(
            label: 'coin_500',
            confidence: 0.91,
            cx: 0.68,
            cy: 0.35,
            w: 0.16,
            h: 0.16,
          ),
          DetectionResult.fromCenter(
            label: 'coin_100',
            confidence: 0.95,
            cx: 0.68,
            cy: 0.65,
            w: 0.15,
            h: 0.15,
          ),
          DetectionResult.fromCenter(
            label: 'coin_50',
            confidence: 0.93,
            cx: 0.85,
            cy: 0.52,
            w: 0.14,
            h: 0.14,
          ),
        ];
      expect(engine.evaluate(detections: detections, now: t0).shouldSpeak, isFalse);
      final res = engine.evaluate(
        detections: detections,
        now: t0.add(const Duration(milliseconds: 300)),
      );

      expect(res.totalKurus, 5650);
      expect(res.shouldSpeak, isTrue);
      expect(
        res.summaryText,
        '1 adet 50 lira banknot, 1 adet 5 lira madeni para, 1 adet 1 lira, 1 adet 50 kuruş. Toplam 56 lira 50 kuruş.',
      );
      expect(
        CurrencyVisionEngine.formatOverlayLabel(
          DetectionResult.fromCenter(
            label: 'banknote_200',
            confidence: 0.96,
            cx: 0.5,
            cy: 0.5,
            w: 0.5,
            h: 0.3,
          ),
        ),
        '200 TL %96',
      );
    });
  });

  group('CurrencyVisionEngine banknot güvenlik kuralı', () {
    DetectionResult det(String label, double conf, {double cx = 0.5, double w = 0.4}) =>
        DetectionResult.fromCenter(label: label, confidence: conf, cx: cx, cy: 0.5, w: w, h: 0.25);
    final t0 = DateTime(2026, 12, 25, 10);

    /// Aynı kareyi [frames] kez, 300 ms arayla verir.
    List<CurrencyEvaluation> feed(CurrencyVisionEngine engine, List<DetectionResult> d, {int frames = 2}) => [
          for (var i = 0; i < frames; i++)
            engine.evaluate(detections: d, now: t0.add(Duration(milliseconds: 300 * i))),
        ];

    test('güvenli banknot tek karede söylenmez, ikinci karede söylenir', () {
      final r = feed(CurrencyVisionEngine(), [det('banknote_50', 0.97)]);
      expect(r.first.shouldSpeak, isFalse);
      expect(r.first.safeText, CurrencyEvaluation.verifyingText);
      expect(r.last.shouldSpeak, isTrue);
      expect(r.last.safeText, '50 Türk Lirası banknot.');
    });

    test('0,85 altı banknotta tutar hiçbir karede söylenmez ve yazılmaz', () {
      for (final conf in [0.45, 0.72, 0.84]) {
        for (final e in feed(CurrencyVisionEngine(), [det('banknote_200', conf)], frames: 6)) {
          expect(e.isBlocked, isTrue);
          expect(e.shouldSpeak, isFalse);
          expect(e.totalKurus, 0);
          expect(e.safeText, isNot(contains('200')));
        }
      }
    });

    test('birden fazla banknot ve çelişkide tutar yerine yönlendirme söylenir', () {
      final multi = feed(CurrencyVisionEngine(), [
        det('banknote_100', 0.95, cx: 0.22),
        det('banknote_50', 0.95, cx: 0.78),
      ]).last;
      expect(multi.shouldSpeak, isTrue);
      expect(multi.summaryText, 'Birden fazla banknot görüyorum. Tek tek göster.');

      final clash = feed(CurrencyVisionEngine(), [
        det('banknote_20', 0.95),
        det('banknote_200', 0.60, cx: 0.52),
      ]).last;
      expect(clash.shouldSpeak, isTrue);
      expect(clash.summaryText, 'Banknottan emin olamadım. Çevirip tekrar göster.');
    });

    test('zayıf ikinci aday toplama eklenmez', () {
      final r = feed(CurrencyVisionEngine(), [
        det('banknote_100', 0.95, cx: 0.22),
        det('banknote_5', 0.46, cx: 0.78),
      ]).last;
      expect(r.totalKurus, 10000);
      expect(r.summaryText, '100 Türk Lirası banknot.');
    });

    test('reddedilen banknot varken madeni para toplamı da söylenmez', () {
      final r = feed(CurrencyVisionEngine(), [
        det('banknote_10', 0.60, cx: 0.25),
        det('coin_100', 0.95, cx: 0.80, w: 0.14),
      ]).last;
      expect(r.isBlocked, isTrue);
      expect(r.shouldSpeak, isFalse);
      expect(r.totalKurus, 0);
    });

    test('kareler arasında kupür değişirse sayaç baştan başlar', () {
      final engine = CurrencyVisionEngine();
      final labels = ['banknote_5', 'banknote_50', 'banknote_5', 'banknote_50'];
      for (var i = 0; i < labels.length; i++) {
        final e = engine.evaluate(
          detections: [det(labels[i], 0.95)],
          now: t0.add(Duration(milliseconds: 300 * i)),
        );
        expect(e.shouldSpeak, isFalse);
      }
    });

    test('yalnızca madeni para eskisi gibi: yüksek güvende tek kare yeter', () {
      final r = feed(CurrencyVisionEngine(), [det('coin_100', 0.88, w: 0.14)], frames: 1).single;
      expect(r.shouldSpeak, isTrue);
      expect(r.safeText, '1 Türk Lirası madeni para.');
    });
  });
}
