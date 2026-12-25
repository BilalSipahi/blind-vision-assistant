import 'package:blindvision/core/engines/decision_engine.dart';
import 'package:blindvision/core/engines/local_assistant_engine.dart';
import 'package:blindvision/core/models/depth_zone_summary.dart';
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

    DetectionResult box(String label, {double depth = 0.70}) =>
        DetectionResult(
          label: label,
          confidence: 0.92,
          left: 0.35,
          top: 0.40,
          right: 0.65,
          bottom: 0.70,
          depthProximity: depth,
        );

    test('"ne kadar uzakta" para sorusu sayılmaz, nesnenin mesafesini söyler', () {
      final answer = engine.answerQuestion(
        'Kapı ne kadar uzakta?',
        SceneSnapshot(detections: <DetectionResult>[box('kapı')], timestamp: now),
      );
      expect(answer, startsWith('kapı'));
      expect(answer, contains('metre'));
      expect(LocalAssistantEngine.isMoneyQuestion('Kapı ne kadar uzakta?'), isFalse);
      expect(LocalAssistantEngine.isMoneyQuestion('Bu kaç lira?'), isTrue);
      expect(LocalAssistantEngine.isMoneyQuestion('Fiyatı kaç lira?'), isFalse);
      expect(LocalAssistantEngine.needsText('Fiyatı kaç lira?'), isTrue);
      expect(LocalAssistantEngine.needsText('Önümde ne var?'), isFalse);
    });

    test('mesafe sorusunda yalnızca derinliğin gördüğü engeli de söyler', () {
      final answer = engine.answerQuestion(
        'En yakın engel kaç metre?',
        SceneSnapshot(
          depthSummary: const DepthZoneSummary(
            leftProximity: 0.1,
            centerProximity: 0.9,
            rightProximity: 0.1,
            hasCloseLeft: false,
            hasCloseCenter: true,
            hasCloseRight: false,
          ),
          timestamp: now,
        ),
      );
      expect(answer, contains('önünde'));
      expect(answer, contains('yakın bir engel var'));
    });

    test('kamera durmuşsa hiçbir soruya "yol açık" veya "yok" demez', () {
      for (final question in <String>[
        'Önümde ne var?',
        'En yakın engel kaç metre?',
        'Kapı nerede?',
      ]) {
        final answer = engine.answerQuestion(
          question,
          SceneSnapshot(sceneAvailable: false, timestamp: now),
        );
        expect(answer, contains('göremiyor'), reason: question);
        expect(answer, isNot(contains('görünmüyor')), reason: question);
      }
    });

    test('merdiven sorusunda derinlik analizini de kullanır, yoksa güvence vermez', () {
      String ask(double stairs) => engine.answerQuestion(
        'Merdiven var mı?',
        SceneSnapshot(
          depthSummary: DepthZoneSummary(
            leftProximity: 0,
            centerProximity: 0,
            rightProximity: 0,
            hasCloseLeft: false,
            hasCloseCenter: false,
            hasCloseRight: false,
            stairConfidence: stairs,
          ),
          timestamp: now,
        ),
      );
      expect(ask(0.95), 'Dikkat, önünde merdiven görünüyor.');
      expect(ask(0.10), contains('kaçırmış olabilirim'));
    });

    test('soru sormak canlı uyarının tekrar hakkını yakmaz', () {
      final decision = DecisionEngine();
      final frame = <DetectionResult>[box('masa', depth: 0.90)];
      LocalAssistantEngine(decisionEngine: decision).answerQuestion(
        'En yakın engel kaç metre?',
        SceneSnapshot(detections: frame, timestamp: now),
      );
      expect(decision.evaluate(detections: frame, now: now)?.shouldSpeak, isTrue);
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
