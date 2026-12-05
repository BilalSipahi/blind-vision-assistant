import 'package:blindvision/core/engines/ultrasonic_filter.dart';
import 'package:blindvision/core/models/sensor_reading.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('UltrasonicFilter (JSN-SR04T 25–450 cm)', () {
    test('DIST:<cm> ve ham sayı protokol satırlarını doğru ayrıştırır', () {
      expect(UltrasonicFilter.parseProtocolLine('DIST:145\n'), 145);
      expect(UltrasonicFilter.parseProtocolLine('dist: 82\r\n'), 82);
      expect(UltrasonicFilter.parseProtocolLine('210'), 210);
      expect(UltrasonicFilter.parseProtocolLine('Bluetooth aktif'), isNull);
      expect(UltrasonicFilter.parseProtocolLine(''), isNull);
    });

    test('JSN-SR04T aralık dışı (25 cm altı ve 450 cm üstü) okumaları geçersiz sayar', () {
      final filter = UltrasonicFilter();
      final tooClose = filter.processSample(10, source: SensorSource.usbSerial);
      final tooFar = filter.processSample(520, source: SensorSource.bluetoothSpp);

      expect(tooClose.isValid, isFalse);
      expect(tooFar.isValid, isFalse);
    });

    test('ani ultrasonik sıçrama (spike) değerini 3lü medyan filtresi ile bastırır', () {
      final filter = UltrasonicFilter(windowSize: 3);
      final t0 = DateTime(2026, 12, 5, 15, 0, 0);

      final r1 = filter.processSample(120, source: SensorSource.usbSerial, timestamp: t0);
      final r2 = filter.processSample(440, source: SensorSource.usbSerial, timestamp: t0); // sahte yankı
      final r3 = filter.processSample(122, source: SensorSource.usbSerial, timestamp: t0);

      expect(r1.isValid, isTrue);
      expect(r2.isValid, isTrue);
      expect(r3.filteredCm, lessThan(150));
      expect(r3.filteredCm, greaterThanOrEqualTo(120));
    });

    test('processLine ile USB ve Bluetooth kaynak bilgisi korunur', () {
      final filter = UltrasonicFilter();
      final usb = filter.processLine('DIST:95\n', source: SensorSource.usbSerial);
      final bt = filter.processLine('DIST:97\n', source: SensorSource.bluetoothSpp);

      expect(usb, isNotNull);
      expect(usb!.source, SensorSource.usbSerial);
      expect(usb.filteredCm, 95);
      expect(bt, isNotNull);
      expect(bt!.source, SensorSource.bluetoothSpp);
      expect(bt.filteredCm, 96);
    });
  });
}
