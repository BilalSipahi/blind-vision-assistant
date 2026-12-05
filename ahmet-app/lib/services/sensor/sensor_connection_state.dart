import '../../core/models/sensor_reading.dart';

/// USB Kablolu, Klasik Bluetooth SPP ve Simülasyon (Telefon Yalnız)
/// sensör kanallarının anlık durum özeti.
class SensorConnectionState {
  const SensorConnectionState({
    this.usbEnabled = false,
    this.usbConnected = false,
    this.usbStatus = 'USB kablolu bağlantı kapalı',
    this.bluetoothEnabled = false,
    this.bluetoothConnected = false,
    this.bluetoothStatus = 'Bluetooth SPP kapalı',
    this.bluetoothDeviceName = 'BlindVision_ESP32',
    this.simulationEnabled = false,
    this.simulatedCm = 150,
    this.activeSource = SensorSource.none,
    this.latestReading,
  });

  final bool usbEnabled;
  final bool usbConnected;
  final String usbStatus;

  final bool bluetoothEnabled;
  final bool bluetoothConnected;
  final String bluetoothStatus;
  final String bluetoothDeviceName;

  final bool simulationEnabled;
  final int simulatedCm;

  final SensorSource activeSource;
  final SensorReading? latestReading;

  bool get hasAnyActiveChannel =>
      usbEnabled || bluetoothEnabled || simulationEnabled;

  String get shortSummary {
    if (latestReading != null && latestReading!.isValid) {
      return '${activeSource.displayName}: ${latestReading!.filteredCm} cm';
    }
    if (simulationEnabled) return 'Simülasyon: $simulatedCm cm';
    if (usbConnected) return 'USB Kablo Bağlı';
    if (bluetoothConnected) return 'Bluetooth Bağlı';
    return 'Yalnızca Telefon Kamerası (Sensörsüz Mod)';
  }

  SensorConnectionState copyWith({
    bool? usbEnabled,
    bool? usbConnected,
    String? usbStatus,
    bool? bluetoothEnabled,
    bool? bluetoothConnected,
    String? bluetoothStatus,
    String? bluetoothDeviceName,
    bool? simulationEnabled,
    int? simulatedCm,
    SensorSource? activeSource,
    SensorReading? latestReading,
    bool clearReading = false,
  }) {
    return SensorConnectionState(
      usbEnabled: usbEnabled ?? this.usbEnabled,
      usbConnected: usbConnected ?? this.usbConnected,
      usbStatus: usbStatus ?? this.usbStatus,
      bluetoothEnabled: bluetoothEnabled ?? this.bluetoothEnabled,
      bluetoothConnected: bluetoothConnected ?? this.bluetoothConnected,
      bluetoothStatus: bluetoothStatus ?? this.bluetoothStatus,
      bluetoothDeviceName: bluetoothDeviceName ?? this.bluetoothDeviceName,
      simulationEnabled: simulationEnabled ?? this.simulationEnabled,
      simulatedCm: simulatedCm ?? this.simulatedCm,
      activeSource: activeSource ?? this.activeSource,
      latestReading:
          clearReading ? null : (latestReading ?? this.latestReading),
    );
  }
}
