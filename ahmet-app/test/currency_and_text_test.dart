import 'package:blindvision/core/engines/currency_parser.dart';
import 'package:blindvision/core/engines/text_cleaner.dart';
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
}
