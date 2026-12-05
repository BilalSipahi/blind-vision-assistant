import '../models/sensor_reading.dart';

/// JSN-SR04T su geçirmez ultrasonik mesafe sensörü (25 cm – 450 cm) için
/// protokol ayrıştırıcı ve gürültü filtresi (Medyan + Hareketli Ortalama).
///
/// Hem ekip reposundaki `firmware-esp32` (`DIST:<cm>\n`) hem de JSN-SR04T
/// USB Serial / Bluetooth SPP protokolü ile %100 uyumludur.
class UltrasonicFilter {
  UltrasonicFilter({
    this.minValidCm = 25,
    this.maxValidCm = 450,
    this.windowSize = 5,
  }) : assert(windowSize >= 3);

  /// JSN-SR04T kör bölge alt sınırı (cm). (VL53L1X ile testte 10'a çekilebilir).
  final int minValidCm;

  /// JSN-SR04T maksimum ölçüm sınırı (cm).
  final int maxValidCm;

  /// Hareketli ortalama pencere boyutu.
  final int windowSize;

  final List<int> _medianBuffer = <int>[];
  final List<int> _smoothingWindow = <int>[];

  /// Gelen satırı ayrıştırır (`DIST:142`, `142`, `DIST:142\r\n` vb.).
  /// Geçersiz veya anlamsız satırlarda null döner.
  static int? parseProtocolLine(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return null;

    if (trimmed.toUpperCase().startsWith('DIST:')) {
      final raw = trimmed.substring(5).trim();
      return int.tryParse(raw);
    }

    // Yalnızca sayısal paket gönderen basit ESP32 test yazılımları için de destek:
    if (RegExp(r'^\d{1,4}$').hasMatch(trimmed)) {
      return int.tryParse(trimmed);
    }
    return null;
  }

  /// Yeni ham ölçümü filtreler ve [SensorReading] üretir.
  SensorReading processSample(
    int rawCm, {
    required SensorSource source,
    DateTime? timestamp,
  }) {
    final ts = timestamp ?? DateTime.now();

    if (rawCm < minValidCm || rawCm > maxValidCm) {
      return SensorReading(
        rawCm: rawCm,
        filteredCm: _smoothingWindow.isNotEmpty ? _currentAverage() : -1,
        source: source,
        timestamp: ts,
        isValid: false,
      );
    }

    // 1. Aşama: Tekil ultrasonik sıçrama (spike) koruması + 3'lü Medyan Filtresi
    // JSN-SR04T yankı parazitleri tek karede ani >120 cm sıçrama yapabilir.
    _medianBuffer.add(rawCm);
    if (_medianBuffer.length > 3) {
      _medianBuffer.removeAt(0);
    }

    int medianValue;
    if (_medianBuffer.length == 1) {
      medianValue = _medianBuffer.first;
    } else if (_medianBuffer.length == 2) {
      final prev = _medianBuffer[0];
      final curr = _medianBuffer[1];
      // İki örnek arasında ani >120 cm sıçrama varsa doğrulama gelene kadar önceki değeri koru.
      medianValue = (curr - prev).abs() > 120 ? prev : ((prev + curr) / 2).round();
    } else {
      final sorted = List<int>.from(_medianBuffer)..sort();
      medianValue = sorted[1];
    }

    // 2. Aşama: Hareketli Ortalama (kararlı ses frekansı ve mesafe okuma)
    _smoothingWindow.add(medianValue);
    if (_smoothingWindow.length > windowSize) {
      _smoothingWindow.removeAt(0);
    }

    return SensorReading(
      rawCm: rawCm,
      filteredCm: _currentAverage(),
      source: source,
      timestamp: ts,
      isValid: true,
    );
  }

  /// Protokol satırını doğrudan parse edip filtreler.
  SensorReading? processLine(
    String line, {
    required SensorSource source,
    DateTime? timestamp,
  }) {
    final parsed = parseProtocolLine(line);
    if (parsed == null) return null;
    return processSample(parsed, source: source, timestamp: timestamp);
  }

  int _currentAverage() {
    if (_smoothingWindow.isEmpty) return -1;
    final sum = _smoothingWindow.fold<int>(0, (acc, v) => acc + v);
    return (sum / _smoothingWindow.length).round();
  }

  void reset() {
    _medianBuffer.clear();
    _smoothingWindow.clear();
  }
}
