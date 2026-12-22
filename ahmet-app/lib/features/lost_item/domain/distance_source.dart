import 'dart:math' as math;

import '../../../core/models/sensor_reading.dart';
import 'item_detector.dart';

/// Mesafe bilgisinin nereden geldiği (test kaydı ve cümle kurulumu için).
enum DistanceOrigin {
  tof('tof'),
  ultrasonic('ultrasonik'),
  boxArea('kutu_alani');

  const DistanceOrigin(this.logName);
  final String logName;
}

/// Hedefe tahmini uzaklık.
class DistanceEstimate {
  const DistanceEstimate(this.meters, this.origin);

  final double meters;
  final DistanceOrigin origin;

  /// Sensörden mi, yoksa kutu boyutundan kaba tahmin mi?
  bool get measured => origin != DistanceOrigin.boxArea;
}

/// Hedefe uzaklığı veren kaynak. Ölçemiyorsa `null` döner; sıradaki
/// kaynağa geçilir ([CompositeDistanceSource]).
abstract interface class DistanceSource {
  String get name;

  DistanceEstimate? estimate(ItemDetection target, DateTime now);
}

/// Mevcut ultrasonik sensör (JSN-SR04T, ESP32 üzerinden). Sensör telefonun
/// baktığı yöne dar bir koniyle ölçtüğü için yalnızca hedef görüntünün
/// ortasındayken kullanılır; değilse ölçtüğü şey hedef değildir.
class UltrasonicDistanceSource implements DistanceSource {
  const UltrasonicDistanceSource(
    this.latest, {
    this.coneHalfWidth = 0.15,
    this.maxAge = const Duration(milliseconds: 600),
    this.maxMeters = 4.0,
  });

  final SensorReading? Function() latest;

  /// Görüntü genişliğine göre koninin yarı genişliği (0,15 → orta %30).
  final double coneHalfWidth;
  final Duration maxAge;
  final double maxMeters;

  @override
  String get name => 'ultrasonik';

  @override
  DistanceEstimate? estimate(ItemDetection target, DateTime now) {
    if ((target.xCenter - 0.5).abs() > coneHalfWidth) return null;
    final r = latest();
    if (r == null || !r.isFresh(now: now, maxAge: maxAge)) return null;
    if (r.meters <= 0 || r.meters > maxMeters) return null;
    return DistanceEstimate(r.meters, DistanceOrigin.ultrasonic);
  }
}

/// VL53L1X lazer (ToF) mesafe sensörü için yer tutucu.
///
/// BLE servis/karakteristik UUID'leri ve paket biçimi donanım ekibinden
/// kesinleşmedi; uydurma değer YOK. [serviceUuid] ve [characteristicUuid]
/// verilip [onMeasurement] ile ölçüm beslenene kadar hiçbir şey ölçmez.
class Vl53l1xAdapter implements DistanceSource {
  Vl53l1xAdapter({
    this.serviceUuid,
    this.characteristicUuid,
    this.coneHalfWidth = 0.08,
    this.maxAge = const Duration(milliseconds: 400),
    this.maxMeters = 4.0,
  });

  /// Kesinleşince ayardan verilecek.
  final String? serviceUuid;
  final String? characteristicUuid;

  /// VL53L1X'in görüş alanı ultrasonikten dardır (~27°).
  final double coneHalfWidth;
  final Duration maxAge;
  final double maxMeters;

  double? _lastMeters;
  DateTime? _lastAt;

  bool get isConfigured => serviceUuid != null && characteristicUuid != null;

  /// BLE katmanı (henüz yok) çözdüğü ölçümü buraya verecek.
  void onMeasurement(double meters, DateTime at) {
    if (!isConfigured) return;
    _lastMeters = meters;
    _lastAt = at;
  }

  @override
  String get name => 'VL53L1X';

  @override
  DistanceEstimate? estimate(ItemDetection target, DateTime now) {
    final m = _lastMeters, at = _lastAt;
    if (!isConfigured || m == null || at == null) return null;
    if (now.difference(at) > maxAge) return null;
    if ((target.xCenter - 0.5).abs() > coneHalfWidth) return null;
    if (m <= 0 || m > maxMeters) return null;
    return DistanceEstimate(m, DistanceOrigin.tof);
  }
}

/// Sensör yokken kutunun görüntüde kapladığı alandan kaba tahmin.
///
/// Elde tutulan ev eşyası için kalibrasyon: alan %30 ≈ 0,35 m (kol boyu),
/// %1 ≈ 1,9 m. Mesafe ≈ k / √alan. Gerçek boyut bilinmediğinden "yaklaşık".
class BoxAreaDistanceEstimator implements DistanceSource {
  const BoxAreaDistanceEstimator({this.k = 0.19, this.minMeters = 0.2, this.maxMeters = 5.0});

  final double k;
  final double minMeters;
  final double maxMeters;

  @override
  String get name => 'kutu alanı';

  @override
  DistanceEstimate? estimate(ItemDetection target, DateTime now) {
    final area = target.area;
    if (area <= 0) return null;
    final m = (k / math.sqrt(area)).clamp(minMeters, maxMeters);
    return DistanceEstimate(m.toDouble(), DistanceOrigin.boxArea);
  }
}

/// Kaynakları sırayla dener: lazer → ultrasonik → kutu alanı.
class CompositeDistanceSource implements DistanceSource {
  const CompositeDistanceSource(this.sources);

  final List<DistanceSource> sources;

  @override
  String get name => sources.map((s) => s.name).join(' / ');

  @override
  DistanceEstimate? estimate(ItemDetection target, DateTime now) {
    for (final s in sources) {
      final e = s.estimate(target, now);
      if (e != null) return e;
    }
    return null;
  }
}
