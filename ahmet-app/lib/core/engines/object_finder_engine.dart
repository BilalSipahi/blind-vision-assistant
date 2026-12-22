import '../models/detection_result.dart';
import '../models/obstacle_alert.dart';
import '../models/sensor_reading.dart';
import 'decision_engine.dart';

/// Aktif "Eşyamı Bul" motorunun bir karedeki arama geri bildirimi.
class ObjectFinderFeedback {
  const ObjectFinderFeedback({
    required this.targetLabel,
    required this.found,
    this.azimuth = 0.0,
    this.distanceCm,
    this.spokenHint,
    this.sonarUrgency = AlertUrgency.low,
    this.match,
  });

  final String targetLabel;
  final bool found;
  final double azimuth;
  final int? distanceCm;
  final String? spokenHint;
  final AlertUrgency sonarUrgency;

  /// Hedefle eşleşen en büyük kutu (bulunamadıysa `null`).
  final DetectionResult? match;
}

/// İleri aşama "Eşyamı Bul" (Sıcak-Soğuk 3B Sonar) özelliği için hazırlanmış
/// bağımsız temel motor.
///
/// NOT: Kullanıcı kararı doğrultusunda nesne tanıma kesinliği tamamen oturana
/// kadar aktif arayüze bağlanmamıştır; hazır mimari temel olarak test edilmiştir.
class ObjectFinderEngine {
  ObjectFinderEngine({
    DecisionEngine? decisionEngine,
    this.hintCooldown = const Duration(milliseconds: 2200),
  }) : _decisionEngine = decisionEngine ?? DecisionEngine();

  final DecisionEngine _decisionEngine;
  final Duration hintCooldown;

  String? _targetTurkishLabel;
  Set<String> _matchLabels = const <String>{};
  DateTime? _lastHintAt;

  bool get isActive => _targetTurkishLabel != null;
  String? get activeTarget => _targetTurkishLabel;

  /// Aranacak Türkçe nesne adını (ör. `'kapı'`, `'sandalye'`, `'şişe'`) kilitler.
  /// [matchLabels] verilirse bu etiketlerden herhangi biri de hedef sayılır
  /// (ör. `'çanta'` için `'sırt çantası'`, `'el çantası'`).
  void setTarget(String turkishLabel, {Set<String>? matchLabels}) {
    final normalized = turkishLabel.trim().toLowerCase();
    if (normalized.isEmpty) return;
    _targetTurkishLabel = normalized;
    _matchLabels = <String>{
      normalized,
      ...?matchLabels?.map((l) => l.toLowerCase()),
    };
    _lastHintAt = null;
  }

  /// Aktif aramayı sonlandırır.
  void clearTarget() {
    _targetTurkishLabel = null;
    _matchLabels = const <String>{};
    _lastHintAt = null;
  }

  /// Anlık tespitlerde hedef nesneyi arar; bulunursa yön + mesafe + 3B sonar
  /// ipucu üretir.
  ObjectFinderFeedback? evaluate({
    required List<DetectionResult> detections,
    SensorReading? sensorReading,
    DateTime? now,
  }) {
    final target = _targetTurkishLabel;
    if (target == null) return null;

    final currentTime = now ?? DateTime.now();
    final matches = detections.where((d) {
      final mapped = _decisionEngine.getDisplayLabel(d.label)?.toLowerCase();
      return mapped != null && _matchLabels.contains(mapped);
    }).toList();

    if (matches.isEmpty) {
      return ObjectFinderFeedback(
        targetLabel: target,
        found: false,
      );
    }

    matches.sort((a, b) => b.boxAreaRatio.compareTo(a.boxAreaRatio));
    final best = matches.first;

    final hasFreshSensor =
        sensorReading != null && sensorReading.isFresh(now: currentTime);
    final isCenter =
        best.normalizedCenterX >= 0.30 && best.normalizedCenterX <= 0.70;
    final distCm = (hasFreshSensor && isCenter)
        ? sensorReading.filteredCm
        : DecisionEngine.estimateDistance(
            areaRatio: best.boxAreaRatio,
            depthProximity: best.depthProximity,
          );

    final canSpeak = _lastHintAt == null ||
        currentTime.difference(_lastHintAt!) >= hintCooldown;
    String? hint;
    if (canSpeak) {
      _lastHintAt = currentTime;
      final distText = DecisionEngine.formatTurkishDistance(distCm);
      hint = '$target bulundu: ${best.clockDirection}, $distText.';
    }

    final urgency = distCm < 100
        ? AlertUrgency.critical
        : (distCm <= 200 ? AlertUrgency.high : AlertUrgency.medium);

    return ObjectFinderFeedback(
      targetLabel: target,
      found: true,
      azimuth: best.azimuth,
      distanceCm: distCm,
      spokenHint: hint,
      sonarUrgency: urgency,
      match: best,
    );
  }
}
