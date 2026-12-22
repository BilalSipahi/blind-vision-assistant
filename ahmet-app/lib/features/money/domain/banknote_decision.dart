import 'dart:math' as math;

import '../../../core/models/detection_result.dart';
import 'denomination.dart';

/// Tek karenin sonucu. Ölçüm CSV'sinde [code] yazılır.
enum DecisionOutcome {
  /// Tek banknot, yüksek güven: söylenebilir (canlıda ayrıca oylamaya girer).
  accepted('kabul'),

  /// Banknot var ama güven eşiğin altında: söylenmez.
  lowConfidence('dusuk_guven'),

  /// Birbirinden ayrı birden fazla banknot: tutar söylenmez.
  multiple('coklu'),

  /// Aynı yerde farklı kupürler: söylenmez.
  conflicting('celiski'),

  /// Banknot yok.
  none('yok');

  const DecisionOutcome(this.code);
  final String code;
}

class BanknoteDecision {
  const BanknoteDecision(this.outcome, {this.best, this.candidates = const <MoneyCandidate>[]});

  final DecisionOutcome outcome;

  /// En güvenli aday (kabul değilse bile; ölçüm ve günlük için).
  final MoneyCandidate? best;
  final List<MoneyCandidate> candidates;

  bool get isAccepted => outcome == DecisionOutcome.accepted;
  Denomination? get denomination => isAccepted ? best?.denomination : null;
}

/// Tek karede "söylenebilir mi?" kararı. Yanlış tutar söylemek hiç
/// söylememekten kötü olduğu için varsayılan eşikler tutucudur.
class BanknoteDecider {
  const BanknoteDecider({
    this.acceptConfidence = 0.85,
    this.considerConfidence = 0.5,
    this.sameObjectIou = 0.3,
    this.flags = MoneyFeatureFlags.defaults,
  });

  /// Kabul için en düşük güven.
  final double acceptConfidence;

  /// Bu güvenin üstündeki her banknot "görünüyor" sayılır (çokluk/çelişki için).
  final double considerConfidence;

  /// Bu örtüşmenin üstündeki iki kutu aynı nesnedir.
  final double sameObjectIou;
  final MoneyFeatureFlags flags;

  /// Tanınan ve izin verilen adaylar, güvene göre azalan.
  List<MoneyCandidate> candidatesOf(List<DetectionResult> detections) {
    final out = <MoneyCandidate>[];
    for (final d in detections) {
      final denom = Denomination.fromLabel(d.label);
      if (denom == null || !flags.allows(denom)) continue;
      out.add(MoneyCandidate(denom, d));
    }
    out.sort((a, b) => b.confidence.compareTo(a.confidence));
    return out;
  }

  BanknoteDecision decide(List<DetectionResult> detections) {
    final all = candidatesOf(detections);
    if (all.isEmpty) return const BanknoteDecision(DecisionOutcome.none);
    final best = all.first;
    final visible = all.where((c) => c.confidence >= considerConfidence).toList();
    if (visible.isEmpty) {
      return BanknoteDecision(DecisionOutcome.lowConfidence, best: best, candidates: all);
    }

    // Görünen adayları nesnelere ayır (örtüşenler aynı nesne).
    final objects = <List<MoneyCandidate>>[];
    for (final c in visible) {
      final group = objects.where((g) => iou(g.first.detection, c.detection) >= sameObjectIou).firstOrNull;
      if (group == null) {
        objects.add(<MoneyCandidate>[c]);
      } else {
        group.add(c);
      }
    }
    if (objects.length > 1) {
      return BanknoteDecision(DecisionOutcome.multiple, best: best, candidates: all);
    }
    if (objects.single.any((c) => c.denomination != best.denomination)) {
      return BanknoteDecision(DecisionOutcome.conflicting, best: best, candidates: all);
    }
    return BanknoteDecision(
      best.confidence >= acceptConfidence ? DecisionOutcome.accepted : DecisionOutcome.lowConfidence,
      best: best,
      candidates: all,
    );
  }

  static double iou(DetectionResult a, DetectionResult b) {
    final w = math.min(a.right, b.right) - math.max(a.left, b.left);
    final h = math.min(a.bottom, b.bottom) - math.max(a.top, b.top);
    if (w <= 0 || h <= 0) return 0;
    final inter = w * h;
    final union = a.boxAreaRatio + b.boxAreaRatio - inter;
    return union <= 0 ? 0 : inter / union;
  }
}
