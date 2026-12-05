/// ESP32 mesafe sensörü veri kaynağı (USB Kablolu, Klasik Bluetooth SPP veya Simülasyon).
enum SensorSource {
  none('Bağlı Değil'),
  usbSerial('USB Kablolu (Serial)'),
  bluetoothSpp('Bluetooth (SPP)'),
  simulation('Simülasyon (Mock)');

  const SensorSource(this.displayName);
  final String displayName;
}

/// ESP32 + JSN-SR04T ultrasonik sensöründen gelen tek bir mesafe ölçümü.
class SensorReading {
  const SensorReading({
    required this.rawCm,
    required this.filteredCm,
    required this.source,
    required this.timestamp,
    this.isValid = true,
  });

  /// Sensörden okunan ham santimetre değeri.
  final int rawCm;

  /// Medyan + hareketli ortalama filtresinden geçmiş kararlı değer (cm).
  final int filteredCm;

  /// Verinin geldiği bağlantı kanalı.
  final SensorSource source;

  /// Okumanın alındığı zaman damgası.
  final DateTime timestamp;

  /// JSN-SR04T geçerli ölçüm aralığında mı (25 cm - 450 cm)?
  final bool isValid;

  /// Ölçüm metre cinsinden.
  double get meters => filteredCm / 100.0;

  /// Belirtilen süreden daha taze mi? (Varsayılan: 1.5 saniye)
  bool isFresh({DateTime? now, Duration maxAge = const Duration(milliseconds: 1500)}) {
    if (!isValid || filteredCm <= 0) return false;
    final current = now ?? DateTime.now();
    return current.difference(timestamp) <= maxAge;
  }
}
