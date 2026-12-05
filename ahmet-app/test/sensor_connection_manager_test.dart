import 'package:blindvision/core/models/sensor_reading.dart';
import 'package:blindvision/services/sensor/sensor_connection_manager.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SensorConnectionManager (USB Kablo + Bluetooth SPP Ayrı Ayrı + Simülasyon)', () {
    test('varsayılan başlangıçta sensörsüz telefon modundadır', () async {
      final manager = SensorConnectionManager(enablePlatformChannels: false);
      expect(manager.state.activeSource, SensorSource.none);
      expect(manager.state.shortSummary, contains('Sensörsüz'));
      await manager.dispose();
    });

    test('USB ve Bluetooth kanalları birbirinden bağımsız çalışır', () async {
      final manager = SensorConnectionManager(enablePlatformChannels: false);
      final t0 = DateTime(2026, 12, 5, 16, 0, 0);

      // Sadece USB açıldığında Bluetooth satırları yok sayılır
      await manager.setUsbEnabled(true);
      manager.handleNativeEvent(
        <String, dynamic>{'type': 'line', 'channel': 'bluetooth', 'line': 'DIST:90'},
        now: t0,
      );
      expect(manager.latestReading, isNull);

      manager.handleNativeEvent(
        <String, dynamic>{'type': 'line', 'channel': 'usb', 'line': 'DIST:115'},
        now: t0,
      );
      expect(manager.latestReading, isNotNull);
      expect(manager.latestReading!.source, SensorSource.usbSerial);
      expect(manager.latestReading!.filteredCm, 115);

      // USB kapatılıp sadece Bluetooth açıldığında Bluetooth çalışır
      await manager.setUsbEnabled(false);
      await manager.setBluetoothEnabled(true);
      manager.handleNativeEvent(
        <String, dynamic>{'type': 'line', 'channel': 'bluetooth', 'line': 'DIST:88'},
        now: t0.add(const Duration(seconds: 1)),
      );
      expect(manager.latestReading!.source, SensorSource.bluetoothSpp);
      expect(manager.latestReading!.filteredCm, 88);

      await manager.dispose();
    });

    test('ikisi birden açıkken USB kabloya öncelik verir, USB kesilince Bluetooth otomatik devralır', () async {
      final manager = SensorConnectionManager(enablePlatformChannels: false);
      final t0 = DateTime(2026, 12, 5, 16, 0, 0);

      await manager.setUsbEnabled(true);
      await manager.setBluetoothEnabled(true);

      // USB taze veri gönderiyor
      manager.handleNativeEvent(
        <String, dynamic>{'type': 'line', 'channel': 'usb', 'line': 'DIST:100'},
        now: t0,
      );
      // 300 ms sonra Bluetooth veri gönderse bile USB önceliklidir
      manager.handleNativeEvent(
        <String, dynamic>{'type': 'line', 'channel': 'bluetooth', 'line': 'DIST:180'},
        now: t0.add(const Duration(milliseconds: 300)),
      );
      expect(manager.latestReading!.source, SensorSource.usbSerial);
      expect(manager.latestReading!.filteredCm, 100);

      // 2 saniye sonra USB sustu -> Bluetooth otomatik devralır
      manager.handleNativeEvent(
        <String, dynamic>{'type': 'line', 'channel': 'bluetooth', 'line': 'DIST:175'},
        now: t0.add(const Duration(seconds: 2)),
      );
      expect(manager.latestReading!.source, SensorSource.bluetoothSpp);
      expect(manager.latestReading!.filteredCm, inInclusiveRange(175, 180));

      await manager.dispose();
    });

    test('simülasyon modu donanım olmadan 25–450 cm mesafe verisi üretir', () async {
      final manager = SensorConnectionManager(enablePlatformChannels: false);
      manager.setSimulationEnabled(true);
      manager.setSimulatedDistanceCm(75);

      expect(manager.latestReading, isNotNull);
      expect(manager.latestReading!.source, SensorSource.simulation);
      expect(manager.latestReading!.filteredCm, 75);

      manager.setSimulationEnabled(false);
      expect(manager.state.activeSource, SensorSource.none);
      await manager.dispose();
    });
  });
}
