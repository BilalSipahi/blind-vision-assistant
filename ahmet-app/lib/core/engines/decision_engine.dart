import '../models/detection_result.dart';
import '../models/obstacle_alert.dart';
import '../models/sensor_reading.dart';

/// YOLOv8n nesne tespiti + ESP32 JSN-SR04T ultrasonik sensör füzyonu +
/// Öncelik Kuyruğu (Priority Queue) tabanlı bilişsel yük kontrol motoru.
///
/// Tezdeki mimari prensipleri doğrudan uygular:
/// 1. Ölçek Kalibrasyonu: Merkez konideki nesnelerde kaba kutu alanı yerine
///    gerçek JSN-SR04T santimetre verisi kullanılır.
/// 2. Şeffaf Engel Koruması: Kamera hiç nesne görmese bile (cam kapı, ayna,
///    karanlık koridor) JSN-SR04T < 120 cm okursa ACİL uyarı üretilir.
/// 3. Bilişsel Yük Yönetimi: Sürekli konuşmak yerine orta mesafede (2–3.5 m)
///    yalnızca 3B sonar çalar; konuşma (TTS) yalnızca yakın/acil tehlikelerde
///    ve cooldown kurallarına göre devreye girer.
class DecisionEngine {
  DecisionEngine({
    this.criticalDistanceCm = 100,
    this.highDistanceCm = 200,
    this.mediumDistanceCm = 350,
    this.transparentObstacleThresholdCm = 120,
    this.standardCooldown = const Duration(milliseconds: 3500),
    this.criticalCooldown = const Duration(milliseconds: 1000),
  });

  final int criticalDistanceCm;
  final int highDistanceCm;
  final int mediumDistanceCm;
  final int transparentObstacleThresholdCm;
  final Duration standardCooldown;
  final Duration criticalCooldown;

  final Map<String, DateTime> _lastSpokenByObject = <String, DateTime>{};
  DateTime? _lastTransparentAlertTime;
  String? _lastSpokenAnnouncement;

  /// Ekip reposundaki `labels.txt` + İngilizce COCO etiketleri için Türkçe sözlük.
  static const Map<String, String> validMeaningfulObjects = <String, String>{
    'person': 'insan', 'insan': 'insan',
    'car': 'araba', 'araba': 'araba',
    'motorcycle': 'motosiklet', 'motosiklet': 'motosiklet',
    'bus': 'otobüs', 'otobus': 'otobüs', 'otobüs': 'otobüs',
    'truck': 'kamyon', 'kamyon': 'kamyon',
    'bicycle': 'bisiklet', 'bisiklet': 'bisiklet',
    'traffic light': 'trafik ışığı', 'trafik isigi': 'trafik ışığı',
    'stop sign': 'dur tabelası', 'dur tabelasi': 'dur tabelası',
    'fire hydrant': 'yangın musluğu', 'yangin muslugu': 'yangın musluğu',
    'bench': 'bank', 'bank': 'bank',
    'chair': 'sandalye', 'sandalye': 'sandalye',
    'couch': 'koltuk', 'koltuk': 'koltuk', 'sofa': 'koltuk',
    'bed': 'yatak', 'yatak': 'yatak',
    'dog': 'köpek', 'kopek': 'köpek', 'köpek': 'köpek',
    'cat': 'kedi', 'kedi': 'kedi',
    'bottle': 'şişe', 'sise': 'şişe', 'şişe': 'şişe',
    'cup': 'bardak', 'bardak': 'bardak',
    'dining table': 'masa', 'yemek masasi': 'masa', 'masa': 'masa',
    'cell phone': 'telefon', 'cep telefonu': 'telefon', 'telefon': 'telefon',
    'laptop': 'bilgisayar', 'dizustu bilgisayar': 'bilgisayar', 'bilgisayar': 'bilgisayar',
    'backpack': 'sırt çantası', 'sirt cantasi': 'sırt çantası', 'çanta': 'çanta',
    'handbag': 'el çantası', 'el cantasi': 'el çantası',
    'suitcase': 'bavul', 'bavul': 'bavul',
    'umbrella': 'şemsiye', 'semsiye': 'şemsiye',
    'potted plant': 'saksı bitkisi', 'saksi bitkisi': 'saksı bitkisi',
    'book': 'kitap', 'kitap': 'kitap',
    'tv': 'televizyon', 'televizyon': 'televizyon',
    'keyboard': 'klavye', 'klavye': 'klavye',
    'mouse': 'fare', 'fare': 'fare',
    'door': 'kapı', 'kapi': 'kapı', 'kapı': 'kapı',
    'stairs': 'merdiven', 'merdiven': 'merdiven',
    'refrigerator': 'buzdolabı', 'buzdolabi': 'buzdolabı',
    'sink': 'lavabo', 'lavabo': 'lavabo',
    'clock': 'saat', 'saat': 'saat',
    'vase': 'vazo', 'vazo': 'vazo',
    'scissors': 'makas', 'makas': 'makas',
    'teddy bear': 'oyuncak ayı', 'oyuncak ayi': 'oyuncak ayı',
  };

  /// Ham etiketi anlamlı Türkçe nesne adına çevirir; sözlükte yoksa null döner.
  String? getDisplayLabel(String rawLabel) {
    final key = rawLabel.toLowerCase().trim();
    return validMeaningfulObjects[key];
  }

  /// Anlık YOLO tespitleri ve ESP32 JSN-SR04T okuması üzerinden en yüksek
  /// öncelikli [ObstacleAlert] çıktısını üretir.
  ObstacleAlert? evaluate({
    required List<DetectionResult> detections,
    SensorReading? sensorReading,
    DateTime? now,
  }) {
    final currentTime = now ?? DateTime.now();
    final hasFreshUltrasonic =
        sensorReading != null && sensorReading.isFresh(now: currentTime);
    final ultrasonicCm = hasFreshUltrasonic ? sensorReading.filteredCm : -1;

    final candidates = <_ScoredCandidate>[];

    for (final det in detections) {
      final turkishLabel = getDisplayLabel(det.label);
      if (turkishLabel == null) continue;

      final isCenterCone =
          det.normalizedCenterX >= 0.30 && det.normalizedCenterX <= 0.70;
      final useUltrasonic = isCenterCone && hasFreshUltrasonic;

      final distanceCm = useUltrasonic
          ? ultrasonicCm
          : estimateDistanceFromBox(det.boxAreaRatio);

      if (distanceCm <= 0 || distanceCm > mediumDistanceCm) continue;

      final urgency = _urgencyForDistance(distanceCm);
      candidates.add(
        _ScoredCandidate(
          detection: det,
          turkishLabel: turkishLabel,
          distanceCm: distanceCm,
          urgency: urgency,
          isUltrasonicFused: useUltrasonic,
        ),
      );
    }

    // Şeffaf Engel / Kör Nokta Koruması:
    // Kamera hiçbir nesne yakalayamasa bile (cam kapı, ayna, zemin engeli)
    // JSN-SR04T < 120 cm ölçüyorsa derhal öncelikli acil uyarı üret.
    final centerHasCameraCandidate = candidates.any(
      (c) =>
          c.detection.normalizedCenterX >= 0.30 &&
          c.detection.normalizedCenterX <= 0.70,
    );

    if (hasFreshUltrasonic &&
        ultrasonicCm <= transparentObstacleThresholdCm &&
        !centerHasCameraCandidate) {
      final urgency = _urgencyForDistance(ultrasonicCm);
      final canSpeak = _lastTransparentAlertTime == null ||
          currentTime.difference(_lastTransparentAlertTime!) >= criticalCooldown;

      String? message;
      if (canSpeak) {
        _lastTransparentAlertTime = currentTime;
        final metersText = _formatMeters(ultrasonicCm);
        message = 'Dikkat! Önünde $metersText metrede engel var';
      }

      return ObstacleAlert(
        objectLabel: 'şeffaf veya yakın engel',
        distanceCm: ultrasonicCm,
        azimuth: 0.0,
        directionText: 'Önünde',
        urgency: urgency,
        shouldSpeak: message != null,
        shouldVibrate: urgency == AlertUrgency.critical,
        shouldPlaySonar: true,
        isUltrasonicFused: true,
        isTransparentObstacleWarning: true,
        spokenMessage: message,
      );
    }

    if (candidates.isEmpty) return null;

    // Öncelik Kuyruğu Sıralaması:
    // 1) En yüksek tehlike seviyesi (critical > high > medium)
    // 2) En yakın mesafe (cm)
    // 3) Kamerada en fazla alan kaplayan nesne (boxAreaRatio)
    candidates.sort((a, b) {
      final urgencyCmp = b.urgency.weight.compareTo(a.urgency.weight);
      if (urgencyCmp != 0) return urgencyCmp;
      final distCmp = a.distanceCm.compareTo(b.distanceCm);
      if (distCmp != 0) return distCmp;
      return b.detection.boxAreaRatio.compareTo(a.detection.boxAreaRatio);
    });

    final top = candidates.first;
    final direction = top.detection.shortDirection;
    final urgency = top.urgency;

    // Bilişsel Yük Kontrolü:
    // - medium (200-350 cm): Yalnızca 3B sonar çalar, TTS konuşmaz.
    // - high (100-200 cm): 3.5 sn cooldown ile kısa Türkçe TTS + 3B sonar.
    // - critical (< 100 cm): 1.0 sn acil cooldown + titreşim + acil TTS + 3B sonar.
    String? spokenMessage;
    if (urgency == AlertUrgency.critical || urgency == AlertUrgency.high) {
      final requiredCooldown =
          urgency == AlertUrgency.critical ? criticalCooldown : standardCooldown;
      final lastSpoken = _lastSpokenByObject[top.turkishLabel];
      final cooldownPassed = lastSpoken == null ||
          currentTime.difference(lastSpoken) >= requiredCooldown;

      if (cooldownPassed) {
        final metersText = _formatMeters(top.distanceCm);
        final prefix = urgency == AlertUrgency.critical ? 'Dikkat! ' : '';
        final candidateAnnouncement =
            '$prefix$direction, $metersText metrede ${top.turkishLabel}';

        final isDuplicateRecent = candidateAnnouncement == _lastSpokenAnnouncement &&
            lastSpoken != null &&
            currentTime.difference(lastSpoken) < requiredCooldown * 2;

        if (!isDuplicateRecent) {
          spokenMessage = candidateAnnouncement;
          _lastSpokenByObject[top.turkishLabel] = currentTime;
          _lastSpokenAnnouncement = candidateAnnouncement;
        }
      }
    }

    return ObstacleAlert(
      objectLabel: top.turkishLabel,
      distanceCm: top.distanceCm,
      azimuth: top.detection.azimuth,
      directionText: direction,
      urgency: urgency,
      shouldSpeak: spokenMessage != null,
      shouldVibrate: urgency == AlertUrgency.critical,
      shouldPlaySonar: urgency != AlertUrgency.low,
      isUltrasonicFused: top.isUltrasonicFused,
      isTransparentObstacleWarning: false,
      spokenMessage: spokenMessage,
    );
  }

  AlertUrgency _urgencyForDistance(int distanceCm) {
    if (distanceCm < criticalDistanceCm) return AlertUrgency.critical;
    if (distanceCm <= highDistanceCm) return AlertUrgency.high;
    if (distanceCm <= mediumDistanceCm) return AlertUrgency.medium;
    return AlertUrgency.low;
  }

  /// IEEE-754 yuvarlama sapmasını (0.85 -> 0.8) önleyerek cm değerini metreye çevirir.
  static String _formatMeters(int distanceCm) {
    final tenths = (distanceCm / 10.0).round();
    return (tenths / 10.0).toStringAsFixed(1);
  }

  /// Ultrasonik sensör kapsamı dışındaki (sol/sağ kenardaki) nesneler için
  /// sınırlayıcı kutu alan oranından yaklaşık mesafe tahmini (cm).
  static int estimateDistanceFromBox(double areaRatio) {
    if (areaRatio > 0.35) return 55;
    if (areaRatio > 0.18) return 90;
    if (areaRatio > 0.08) return 140;
    if (areaRatio > 0.03) return 210;
    if (areaRatio > 0.012) return 280;
    return 360;
  }

  void resetCooldowns() {
    _lastSpokenByObject.clear();
    _lastTransparentAlertTime = null;
    _lastSpokenAnnouncement = null;
  }
}

class _ScoredCandidate {
  const _ScoredCandidate({
    required this.detection,
    required this.turkishLabel,
    required this.distanceCm,
    required this.urgency,
    required this.isUltrasonicFused,
  });

  final DetectionResult detection;
  final String turkishLabel;
  final int distanceCm;
  final AlertUrgency urgency;
  final bool isUltrasonicFused;
}
