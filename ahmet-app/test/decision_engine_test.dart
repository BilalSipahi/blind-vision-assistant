import 'package:blindvision/core/engines/decision_engine.dart';
import 'package:blindvision/core/models/detection_result.dart';
import 'package:blindvision/core/models/obstacle_alert.dart';
import 'package:blindvision/core/models/sensor_reading.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('DecisionEngine (YOLO + JSN-SR04T Füzyonu & Öncelik Kuyruğu)', () {
    test('merkezdeki nesne için kutu tahmini yerine gerçek JSN-SR04T mesafesini kullanır', () {
      final engine = DecisionEngine();
      final now = DateTime(2026, 12, 5, 15, 0, 0);

      final chairCenter = DetectionResult.fromCenter(
        label: 'sandalye',
        confidence: 0.85,
        cx: 0.50,
        cy: 0.55,
        w: 0.20,
        h: 0.25,
      );

      final ultrasonic = SensorReading(
        rawCm: 85,
        filteredCm: 85,
        source: SensorSource.usbSerial,
        timestamp: now,
      );

      final alert = engine.evaluate(
        detections: <DetectionResult>[chairCenter],
        sensorReading: ultrasonic,
        now: now,
      );

      expect(alert, isNotNull);
      expect(alert!.isUltrasonicFused, isTrue);
      expect(alert.distanceCm, 85);
      expect(alert.urgency, AlertUrgency.critical);
      expect(alert.shouldVibrate, isTrue);
      expect(alert.shouldSpeak, isTrue);
      expect(alert.spokenMessage, contains('Dikkat!'));
      expect(alert.spokenMessage, contains('0.9 metrede sandalye'));
    });

    test('kamera hiçbir nesne görmese bile JSN-SR04T < 120 cm okuyunca cam kapı / şeffaf engel uyarısı verir', () {
      final engine = DecisionEngine();
      final now = DateTime(2026, 12, 5, 15, 0, 0);

      final glassDoorSensor = SensorReading(
        rawCm: 70,
        filteredCm: 70,
        source: SensorSource.bluetoothSpp,
        timestamp: now,
      );

      final alert = engine.evaluate(
        detections: const <DetectionResult>[],
        sensorReading: glassDoorSensor,
        now: now,
      );

      expect(alert, isNotNull);
      expect(alert!.isTransparentObstacleWarning, isTrue);
      expect(alert.urgency, AlertUrgency.critical);
      expect(alert.shouldVibrate, isTrue);
      expect(alert.shouldPlaySonar, isTrue);
      expect(alert.azimuth, 0.0);
      expect(alert.spokenMessage, contains('0.7 metrede engel'));
    });

    test('orta mesafe (200–350 cm) nesnelerde bilişsel yük için konuşmaz, sadece 3B sonar üretir', () {
      final engine = DecisionEngine();
      final now = DateTime(2026, 12, 5, 15, 0, 0);

      final farRightPerson = DetectionResult.fromCenter(
        label: 'insan',
        confidence: 0.90,
        cx: 0.85,
        cy: 0.50,
        w: 0.15,
        h: 0.15, // boxAreaRatio = 0.0225 -> ~280 cm (medium)
      );

      final alert = engine.evaluate(
        detections: <DetectionResult>[farRightPerson],
        now: now,
      );

      expect(alert, isNotNull);
      expect(alert!.urgency, AlertUrgency.medium);
      expect(alert.shouldPlaySonar, isTrue);
      expect(alert.shouldSpeak, isFalse);
      expect(alert.shouldVibrate, isFalse);
      expect(alert.azimuth, greaterThan(0.5));
    });

    test('öncelik kuyruğu aynı karede uzaktaki nesne yerine en yakın kritik engeli seçer', () {
      final engine = DecisionEngine();
      final now = DateTime(2026, 12, 5, 15, 0, 0);

      final farTable = DetectionResult.fromCenter(
        label: 'yemek masasi',
        confidence: 0.80,
        cx: 0.80,
        cy: 0.50,
        w: 0.20,
        h: 0.20, // 0.04 -> 210 cm (medium)
      );
      final closeCar = DetectionResult.fromCenter(
        label: 'araba',
        confidence: 0.88,
        cx: 0.22,
        cy: 0.50,
        w: 0.44,
        h: 0.85, // sol tarafta [0.0, 0.44] -> centerX=0.22 (azimuth=-0.56), area=0.374 -> 55 cm (critical)
      );

      final alert = engine.evaluate(
        detections: <DetectionResult>[farTable, closeCar],
        now: now,
      );

      expect(alert, isNotNull);
      expect(alert!.objectLabel, 'araba');
      expect(alert.urgency, AlertUrgency.critical);
      expect(alert.directionText, 'Solunda');
      expect(alert.azimuth, lessThan(-0.5));
    });

    test('aynı nesne cooldown süresi (3.5 sn) içinde tekrar konuşmaz, yön/mesafe değişince konuşur', () {
      final engine = DecisionEngine();
      final t0 = DateTime(2026, 12, 5, 15, 0, 0);
      final t1 = t0.add(const Duration(seconds: 1));
      final t2 = t0.add(const Duration(seconds: 4));
      final t3 = t0.add(const Duration(seconds: 8));

      final cup = DetectionResult.fromCenter(
        label: 'bardak',
        confidence: 0.75,
        cx: 0.50,
        cy: 0.50,
        w: 0.35,
        h: 0.35, // 0.1225 -> 140 cm (high)
      );
      final cupMovedLeft = DetectionResult.fromCenter(
        label: 'bardak',
        confidence: 0.75,
        cx: 0.20,
        cy: 0.50,
        w: 0.35,
        h: 0.35,
      );

      final first = engine.evaluate(detections: <DetectionResult>[cup], now: t0);
      final second = engine.evaluate(detections: <DetectionResult>[cup], now: t1);
      final thirdSamePosition = engine.evaluate(detections: <DetectionResult>[cup], now: t2);
      final thirdMoved = engine.evaluate(detections: <DetectionResult>[cupMovedLeft], now: t2);
      final fourthAfterDuplicateWindow = engine.evaluate(detections: <DetectionResult>[cup], now: t3);

      expect(first!.shouldSpeak, isTrue);
      expect(second!.shouldSpeak, isFalse);
      expect(second.shouldPlaySonar, isTrue);
      expect(thirdSamePosition!.shouldSpeak, isFalse); // aynı cümle 2x cooldown içinde tekrarlanmaz
      expect(thirdMoved!.shouldSpeak, isTrue); // yön değişince 3.5 sn sonra konuşur
      expect(fourthAfterDuplicateWindow!.shouldSpeak, isTrue);
    });
  });
}
