import 'package:blindvision/core/engines/local_assistant_engine.dart';
import 'package:blindvision/core/models/detection_result.dart';
import 'package:blindvision/core/models/sensor_reading.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('LocalAssistantEngine (PCsiz Cihaz İçi Türkçe Soru-Cevap)', () {
    final engine = LocalAssistantEngine();
    final now = DateTime(2026, 12, 5, 15, 0, 0);

    test('ilaç son kullanma tarihi sorusuna OCR üzerinden yanıt verir', () {
      final answer = engine.answerQuestion(
        'Elimdeki ilacın son kullanma tarihi ne?',
        SceneSnapshot(
          ocrRawText: 'AUGMENTIN 1000MG SKT: 09/2028',
          timestamp: now,
        ),
      );
      expect(answer, contains('09/2028'));
    });

    test('belirli nesne arama ("Sandalye nerede?") sorusuna saat yönü ve sensör mesafesiyle yanıt verir', () {
      final answer = engine.answerQuestion(
        'Sandalye nerede?',
        SceneSnapshot(
          detections: <DetectionResult>[
            DetectionResult.fromCenter(
              label: 'sandalye',
              confidence: 0.92,
              cx: 0.85,
              cy: 0.55,
              w: 0.30,
              h: 0.30,
            ),
          ],
          timestamp: now,
        ),
      );
      expect(answer, contains('sandalye'));
      expect(answer, contains('saat 2 yönünde'));
    });

    test('para sorgusuna TL banknot cevabı verir', () {
      final answer = engine.answerQuestion(
        'Elimdeki para kaç lira?',
        SceneSnapshot(
          ocrRawText: 'TÜRKİYE CUMHURİYET MERKEZ BANKASI 100 TÜRK LİRASI',
          timestamp: now,
        ),
      );
      expect(answer, contains('100 Türk Lirası'));
    });

    test('konum sorgusuna GPS adresini seslendirir', () {
      final answer = engine.answerQuestion(
        'Şu an neredeyim?',
        SceneSnapshot(
          currentAddress: 'İstiklal Caddesi, Beyoğlu, İstanbul',
          timestamp: now,
        ),
      );
      expect(answer, contains('İstiklal Caddesi'));
    });

    test('genel çevre betimleme ve kamera kör noktasında sensör uyarısını birleştirir', () {
      final glassAnswer = engine.answerQuestion(
        'Önümde ne var?',
        SceneSnapshot(
          detections: const <DetectionResult>[],
          sensorReading: SensorReading(
            rawCm: 90,
            filteredCm: 90,
            source: SensorSource.usbSerial,
            timestamp: now,
          ),
          timestamp: now,
        ),
      );
      expect(glassAnswer, contains('0.9 metrede'));
      expect(glassAnswer, contains('Cam kapı'));
    });
  });
}
