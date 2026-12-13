import 'package:blind_vision/models/app_mode.dart';
import 'package:blind_vision/models/detection_result.dart';
import 'package:blind_vision/services/currency_recognizer.dart';
import 'package:blind_vision/services/decision_engine.dart';
import 'package:blind_vision/services/text_reader.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('DecisionEngine', () {
    test('selects largest meaningful object and uses ToF when centered', () {
      int fakeNow = 10000;
      final engine = DecisionEngine(nowMsProvider: () => fakeNow);

      const detections = <DetectionResult>[
        DetectionResult(
          label: 'unknown_noise',
          confidence: 0.99,
          normalizedCenterX: 0.5,
          normalizedCenterY: 0.5,
          normalizedWidth: 0.9,
          normalizedHeight: 0.9,
        ),
        DetectionResult(
          label: 'sise',
          confidence: 0.75,
          normalizedCenterX: 0.2,
          normalizedCenterY: 0.5,
          normalizedWidth: 0.2,
          normalizedHeight: 0.2,
        ),
        DetectionResult(
          label: 'insan',
          confidence: 0.85,
          normalizedCenterX: 0.5,
          normalizedCenterY: 0.5,
          normalizedWidth: 0.4,
          normalizedHeight: 0.5,
        ),
      ];

      final announcement = engine.evaluateDetections(detections, 140);
      expect(announcement, 'Önünde, 1,4 metrede insan');

      // Within 3.5s cooldown -> suppressed
      fakeNow += 2000;
      expect(engine.evaluateDetections(detections, 140), isNull);

      // After cooldown with changed distance -> speaks again
      fakeNow += 2000;
      expect(engine.evaluateDetections(detections, 110), 'Önünde, 1,1 metrede insan');
    });

    test('estimates direction left and right using box area distance', () {
      final engine = DecisionEngine(nowMsProvider: () => 20000);

      const leftCar = DetectionResult(
        label: 'araba',
        confidence: 0.8,
        normalizedCenterX: 0.15,
        normalizedCenterY: 0.5,
        normalizedWidth: 0.5,
        normalizedHeight: 0.5, // area 0.25 -> 80cm
      );

      expect(engine.evaluateDetections(<DetectionResult>[leftCar], 120),
          'Solunda, 0,8 metrede araba');
    });
  });

  group('TextReaderService.cleanAndValidateText', () {
    test('filters single character OCR noise and keeps Turkish words', () {
      expect(TextReaderService.cleanAndValidateText('a x 1'), isNull);
      expect(
        TextReaderService.cleanAndValidateText('a Şeker 150 ml !'),
        'Şeker 150 ml',
      );
    });
  });

  group('CurrencyRecognizerService', () {
    test('parses TL banknotes with Turkish context', () {
      expect(
        CurrencyRecognizerService.parseTlBanknoteFromRawText(
          'TÜRKİYE CUMHURİYET MERKEZ BANKASI 200 TÜRK LİRASI',
        ),
        '200 Türk Lirası',
      );
      expect(
        CurrencyRecognizerService.parseTlBanknoteFromRawText('random 200 text'),
        isNull,
      );
    });

    test('formats custom TL labels', () {
      expect(CurrencyRecognizerService.formatTlLabel('tl_50'), '50 Türk Lirası');
    });
  });

  group('AppMode', () {
    test('cycles through all three modes', () {
      expect(AppMode.objectDetection.next(), AppMode.textReading);
      expect(AppMode.textReading.next(), AppMode.currencyRecognition);
      expect(AppMode.currencyRecognition.next(), AppMode.objectDetection);
    });
  });
}
