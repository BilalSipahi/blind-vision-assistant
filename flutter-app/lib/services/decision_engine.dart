import '../models/detection_result.dart';

class DecisionEngine {
  DecisionEngine({
    int Function()? nowMsProvider,
    this.cooldownMs = 3500,
  }) : _nowMsProvider = nowMsProvider ?? (() => DateTime.now().millisecondsSinceEpoch);

  final int Function() _nowMsProvider;
  final int cooldownMs;

  final Map<String, int> _lastSpokenMap = <String, int>{};
  String? _lastSpokenAnnouncement;

  /// Anlamlı ve geçerli nesne isimleri sözlüğü
  /// (Bilinmeyen veya anlamsız etiketler kesinlikle seslendirilmez.)
  static const Map<String, String> validMeaningfulObjects = <String, String>{
    'person': 'insan',
    'insan': 'insan',
    'car': 'araba',
    'araba': 'araba',
    'motorcycle': 'motosiklet',
    'motosiklet': 'motosiklet',
    'bus': 'otobüs',
    'otobus': 'otobüs',
    'truck': 'kamyon',
    'kamyon': 'kamyon',
    'bicycle': 'bisiklet',
    'bisiklet': 'bisiklet',
    'traffic light': 'trafik ışığı',
    'trafik isigi': 'trafik ışığı',
    'stop sign': 'dur tabelası',
    'dur tabelasi': 'dur tabelası',
    'bench': 'bank',
    'bank': 'bank',
    'chair': 'sandalye',
    'sandalye': 'sandalye',
    'couch': 'koltuk',
    'koltuk': 'koltuk',
    'sofa': 'koltuk',
    'dog': 'köpek',
    'kopek': 'köpek',
    'cat': 'kedi',
    'kedi': 'kedi',
    'bottle': 'şişe',
    'sise': 'şişe',
    'cup': 'bardak',
    'bardak': 'bardak',
    'dining table': 'masa',
    'yemek masasi': 'masa',
    'masa': 'masa',
    'cell phone': 'telefon',
    'cep telefonu': 'telefon',
    'telefon': 'telefon',
    'laptop': 'bilgisayar',
    'dizustu bilgisayar': 'bilgisayar',
    'bilgisayar': 'bilgisayar',
    'backpack': 'sırt çantası',
    'sirt cantasi': 'sırt çantası',
    'çanta': 'çanta',
    'suitcase': 'bavul',
    'bavul': 'bavul',
    'umbrella': 'şemsiye',
    'semsiye': 'şemsiye',
    'potted plant': 'saksı bitkisi',
    'saksi bitkisi': 'saksı bitkisi',
    'book': 'kitap',
    'kitap': 'kitap',
    'tv': 'televizyon',
    'televizyon': 'televizyon',
    'keyboard': 'klavye',
    'klavye': 'klavye',
    'mouse': 'fare',
    'fare': 'fare',
    'door': 'kapı',
    'kapi': 'kapı',
    'clock': 'saat',
    'saat': 'saat',
    'vase': 'vazo',
    'vazo': 'vazo',
    'scissors': 'makas',
    'makas': 'makas',
    'teddy bear': 'oyuncak ayı',
    'oyuncak ayi': 'oyuncak ayı',
  };

  String? getDisplayLabel(String rawLabel) {
    final key = rawLabel.toLowerCase().trim();
    return validMeaningfulObjects[key];
  }

  String calculateDirection(double normX) {
    if (normX < 0.33) return 'Solunda';
    if (normX > 0.66) return 'Sağında';
    return 'Önünde';
  }

  /// Kadrajdaki tespitleri değerlendirir:
  /// 1. Yalnızca anlamlı nesne sözlüğündeki nesneler kabul edilir.
  /// 2. Kamerada en fazla yer kaplayan (boxAreaRatio en büyük) tek cisim seçilir.
  /// 3. Aynı nesne 3.5 sn geçmeden tekrar anons edilmez.
  String? evaluateDetections(
    List<DetectionResult> detections,
    int tofDistanceCm,
  ) {
    if (detections.isEmpty) return null;

    DetectionResult? largestObject;
    String? displayLabel;

    for (final detection in detections) {
      final turkishLabel = getDisplayLabel(detection.label);
      if (turkishLabel == null) continue;

      if (largestObject == null || detection.boxAreaRatio > largestObject.boxAreaRatio) {
        largestObject = detection;
        displayLabel = turkishLabel;
      }
    }

    if (largestObject == null || displayLabel == null) return null;

    final now = _nowMsProvider();
    final lastSpokenTime = _lastSpokenMap[displayLabel] ?? 0;
    if (lastSpokenTime > 0 && (now - lastSpokenTime) < cooldownMs) {
      return null;
    }

    final direction = calculateDirection(largestObject.normalizedCenterX);

    final bool isCentered =
        largestObject.normalizedCenterX >= 0.33 && largestObject.normalizedCenterX <= 0.66;
    final int estimatedCm = (isCentered && tofDistanceCm >= 10 && tofDistanceCm <= 350)
        ? tofDistanceCm
        : estimateDistanceFromBox(largestObject.boxAreaRatio);

    if (estimatedCm > 300 || estimatedCm <= 0) return null;

    final metersStr = (estimatedCm / 100.0).toStringAsFixed(1).replaceAll('.', ',');
    final announcement = '$direction, $metersStr metrede $displayLabel';

    if (announcement == _lastSpokenAnnouncement &&
        lastSpokenTime > 0 &&
        (now - lastSpokenTime) < cooldownMs * 2) {
      return null;
    }

    _lastSpokenMap[displayLabel] = now;
    _lastSpokenAnnouncement = announcement;
    return announcement;
  }

  int estimateDistanceFromBox(double areaRatio) {
    if (areaRatio > 0.35) return 50;
    if (areaRatio > 0.15) return 80;
    if (areaRatio > 0.05) return 120;
    if (areaRatio > 0.015) return 180;
    return 250;
  }

  void reset() {
    _lastSpokenMap.clear();
    _lastSpokenAnnouncement = null;
  }
}

