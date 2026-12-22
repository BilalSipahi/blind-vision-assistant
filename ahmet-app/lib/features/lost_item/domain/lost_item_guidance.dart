import '../../../core/models/obstacle_alert.dart' show AlertUrgency;
import 'distance_source.dart';
import 'item_detector.dart';

/// Arama oturumunun ürettiği olaylar.
sealed class GuidanceEvent {
  const GuidanceEvent();
}

/// Söylenecek kısa cümle.
final class GuidanceSpeak extends GuidanceEvent {
  const GuidanceSpeak(this.text, {this.isFinal = false, bool important = false})
      : important = important || isFinal;
  final String text;

  /// Arama bu cümleyle bitiyor (bulundu / vazgeçildi).
  final bool isFinal;

  /// Kaçırılmaması gereken cümle: kanal meşgulken düşürülmez, acil engel
  /// sırasında da söylenir.
  final bool important;
}

/// Kulaklıkta yönü gösteren kısa 3B bip.
final class GuidanceCue extends GuidanceEvent {
  const GuidanceCue({required this.azimuthDeg, required this.distanceM, required this.urgency});
  final double azimuthDeg;
  final double distanceM;
  final AlertUrgency urgency;
}

/// Kısa titreşim; yaklaştıkça sıklaşır.
final class GuidancePulse extends GuidanceEvent {
  const GuidancePulse();
}

/// Arama bitti.
final class GuidanceEnded extends GuidanceEvent {
  const GuidanceEnded({required this.found});
  final bool found;
}

/// Arama durumu (`bulunduDurumu`).
enum SearchStatus {
  searching('ariyor'),
  seen('goruldu'),
  lost('kayboldu'),
  found('bulundu'),
  notFound('bulunamadi'),
  cancelled('iptal');

  const SearchStatus(this.logName);
  final String logName;

  bool get isTerminal => this == found || this == notFound || this == cancelled;
}

/// Tek bir kayıp eşya araması.
///
/// - Yanlış alarma karşı: cihaz içi tespit son 5 karenin en az 3'ünde
///   görülmeli; VLM tespiti 4 sn içinde aynı yerde (±0,25) iki kez gelmeli.
/// - Konuşma az: yön değişince en erken 1,8 sn, değişmese 5,5 sn'de bir kısa
///   cümle. Arayı 3B bip ve titreşim doldurur; "tekrar et" her an çalışır.
/// - Eşya kadrajdan çıkınca hemen "yok" denmez: "Az önce sağdaydı…" denir.
/// - Eşya ortada ve elle ulaşılacak kadar yakınsa bekleme süresi beklenmeden
///   "elini uzat" denir ve arama biter; başka eşyaya kendiliğinden geçilmez.
///
/// Flutter'a bağlı değildir; saat dışarıdan verilir.
class LostItemGuidance {
  LostItemGuidance({
    required this.query,
    required DateTime startedAt,
    Duration? timeout,
    this.distance = const BoxAreaDistanceEstimator(),
  })  : startedAt = startedAt,
        _lastSeenAt = startedAt,
        timeout = timeout ?? (query.inModelVocabulary ? const Duration(seconds: 30) : const Duration(seconds: 45));

  final ItemQuery query;
  final DateTime startedAt;
  final Duration timeout;
  final DistanceSource distance;

  static const int votingWindow = 5;
  static const int votesNeeded = 3;
  static const Duration vlmConfirmWindow = Duration(seconds: 4);
  static const double vlmMaxShift = 0.25;

  static const Duration directionChangeGap = Duration(milliseconds: 1800);
  static const Duration repeatGap = Duration(milliseconds: 5500);
  static const Duration qualityGap = Duration(seconds: 6);

  /// Cihaz içi model saniyede birkaç kare verir; VLM ~1–3 sn'de bir.
  static const Duration lostAfterLocal = Duration(milliseconds: 1500);
  static const Duration lostAfterVlm = Duration(seconds: 5);
  static const Duration freshLocal = Duration(milliseconds: 800);
  static const Duration freshVlm = Duration(milliseconds: 2500);

  final List<bool> _votes = <bool>[];
  ({double x, DateTime at})? _lastVlmHit;

  DateTime _lastSeenAt;
  DateTime? _lastPulseAt;
  DateTime? _lastSpokenAt;
  DateTime? _lastQualityAt;
  String? _lastInstruction;
  String? _spokenInstruction;
  double? _lastX;
  bool _everSeen = false;

  SearchStatus _status = SearchStatus.searching;
  ItemDetection? _target;
  DistanceEstimate? _distance;
  DetectorLayer? _layer;
  FrameQualityIssue? _quality;
  DateTime? foundAt;

  /// Hedefin adı ("mavi bardak").
  String get targetName => query.spokenName;
  SearchStatus get status => _status;
  bool get isEnded => _status.isTerminal;
  bool get isVisible => _status == SearchStatus.seen;
  ItemDetection? get lastTarget => _target;

  /// Son söylenen / söylenecek yön ("biraz sola, aşağı").
  String? get lastInstruction => _lastInstruction;
  double? get distanceMeters => _distance?.meters;
  DistanceEstimate? get distanceEstimate => _distance;
  DetectorLayer? get layer => _layer;
  FrameQualityIssue? get qualityIssue => _quality;

  String get _title => capitalize(targetName);

  /// Başlangıç cümlesi.
  String get startMessage => '$_title arıyorum. Telefonu göğsünün önünde dik tut, yavaşça sağa sola çevir.';

  /// Bir algılama sonucu (her karede, VLM beklerken `pending` sonuçla da).
  List<GuidanceEvent> onResult(ItemDetectionResult result, DateTime now) {
    if (isEnded) return const <GuidanceEvent>[];
    if (result.pending || result.failed) return tick(now);

    final events = <GuidanceEvent>[];
    if (result.qualityIssue != null) {
      _quality = result.qualityIssue;
      final last = _lastQualityAt;
      if (last == null || now.difference(last) >= qualityGap) {
        _lastQualityAt = now;
        events.add(GuidanceSpeak(result.qualityIssue!.message));
      }
      return events..addAll(tick(now));
    }
    _quality = null;

    final best = result.best;
    if (!_confirm(best, now)) return events..addAll(tick(now));

    final d = best!;
    _target = d;
    _layer = d.layer;
    _lastSeenAt = now;
    _lastX = d.xCenter;
    _distance = distance.estimate(d, now);
    _status = SearchStatus.seen;

    if (_withinReach(d)) {
      _status = SearchStatus.found;
      foundAt = now;
      return <GuidanceEvent>[
        GuidanceSpeak('$_title tam önünde, bir kol boyu mesafede. Elini uzat.', isFinal: true),
        const GuidanceEnded(found: true),
      ];
    }

    final instruction = describeGuidance(d.xCenter, d.yCenter);
    final since = _lastSpokenAt == null ? null : now.difference(_lastSpokenAt!);
    final changed = instruction != _spokenInstruction;
    if (since == null || (changed && since >= directionChangeGap) || since >= repeatGap) {
      final where = _whereText(instruction);
      events.add(GuidanceSpeak(_everSeen ? where : '$_title görüldü. $where'));
      _everSeen = true;
      _lastSpokenAt = now;
      _spokenInstruction = instruction;
    }
    _lastInstruction = instruction;
    return events..addAll(tick(now));
  }

  bool _confirm(ItemDetection? best, DateTime now) {
    if (best != null && best.layer == DetectorLayer.localVlm) {
      final prev = _lastVlmHit;
      _lastVlmHit = (x: best.xCenter, at: now);
      // Bir kez doğrulanmış hedefin sonraki VLM tespitleri tek başına yeter.
      if (_status == SearchStatus.seen) return true;
      return prev != null &&
          now.difference(prev.at) <= vlmConfirmWindow &&
          (prev.x - best.xCenter).abs() <= vlmMaxShift;
    }
    _votes.add(best != null);
    if (_votes.length > votingWindow) _votes.removeAt(0);
    return best != null && _votes.where((v) => v).length >= votesNeeded;
  }

  bool _withinReach(ItemDetection d) {
    if (describeGuidance(d.xCenter, d.yCenter) != 'tam önünde') return false;
    final measured = _distance;
    if (measured != null && measured.measured && measured.meters <= 0.45) return true;
    return d.area >= (d.layer == DetectorLayer.localVlm ? 0.22 : 0.30);
  }

  String _whereText(String instruction) {
    final dist = _distance == null ? null : distanceText(_distance!);
    final text = dist == null ? capitalize(instruction) : '${capitalize(instruction)}, $dist';
    return '$text.';
  }

  /// Zamana bağlı kararlar: titreşim + 3B bip, "kayboldu", zaman aşımı.
  /// Kare gelmese de düzenli çağrılmalı (100 ms'de bir).
  List<GuidanceEvent> tick(DateTime now) {
    if (isEnded) return const <GuidanceEvent>[];
    final unseen = now.difference(_lastSeenAt);
    final vlm = _layer == DetectorLayer.localVlm;
    final target = _target;

    if (_status == SearchStatus.seen && target != null && unseen < (vlm ? freshVlm : freshLocal)) {
      final meters = _distance?.meters ?? 2.0;
      final last = _lastPulseAt;
      if (last == null || now.difference(last) >= pulseInterval(meters)) {
        _lastPulseAt = now;
        return <GuidanceEvent>[
          const GuidancePulse(),
          GuidanceCue(
            azimuthDeg: (target.xCenter - 0.5) * 120,
            distanceM: meters,
            urgency: meters < 0.7
                ? AlertUrgency.high
                : meters < 1.5
                    ? AlertUrgency.medium
                    : AlertUrgency.low,
          ),
        ];
      }
      return const <GuidanceEvent>[];
    }

    if (_status == SearchStatus.seen && unseen >= (vlm ? lostAfterVlm : lostAfterLocal)) {
      _status = SearchStatus.lost;
      _target = null;
      _lastInstruction = null;
      _spokenInstruction = null;
      _lastSpokenAt = now;
      _votes.clear();
      return <GuidanceEvent>[GuidanceSpeak(lostMessage, important: true)];
    }

    if (unseen >= timeout) {
      _status = SearchStatus.notFound;
      return <GuidanceEvent>[
        GuidanceSpeak(
          _everSeen ? '$_title bir süredir görünmüyor. Arama bitti.' : '$_title görünmedi. Başka bir yerde deneyelim.',
          isFinal: true,
        ),
        const GuidanceEnded(found: false),
      ];
    }
    return const <GuidanceEvent>[];
  }

  /// "Az önce sağdaydı, telefonu biraz sağa çevir."
  String get lostMessage {
    final x = _lastX;
    if (x != null && x < 0.4) return 'Az önce soldaydı, telefonu biraz sola çevir.';
    if (x != null && x > 0.6) return 'Az önce sağdaydı, telefonu biraz sağa çevir.';
    return '$_title kadrajdan çıktı. Telefonu yavaşça geri çevir.';
  }

  /// "Tekrar et": güncel durumu hemen söyler.
  GuidanceSpeak repeat(DateTime now) {
    _lastSpokenAt = now;
    final text = switch (_status) {
      SearchStatus.seen when _lastInstruction != null => '$_title: ${_whereText(_lastInstruction!)}',
      SearchStatus.lost => lostMessage,
      SearchStatus.found => '$_title bulundu. Elini uzat.',
      SearchStatus.notFound => '$_title bulunamadı.',
      _ when _quality != null => _quality!.message,
      _ => '$_title arıyorum, henüz görmedim. Telefonu yavaşça sağa sola çevir.',
    };
    return GuidanceSpeak(text, important: true);
  }

  void cancel() {
    if (!isEnded) _status = SearchStatus.cancelled;
    _target = null;
  }

  /// Telefonun gördüğüne göre yön: "biraz sola", "sağa, aşağı", "tam önünde".
  static String describeGuidance(double x, double y) {
    final h = x < 0.2
        ? 'sola'
        : x < 0.4
            ? 'biraz sola'
            : x > 0.8
                ? 'sağa'
                : x > 0.6
                    ? 'biraz sağa'
                    : null;
    final v = y < 0.3 ? 'yukarı' : (y > 0.7 ? 'aşağı' : null);
    if (h == null && v == null) return 'tam önünde';
    if (h == null) return 'biraz $v';
    if (v == null) return h;
    return '$h, $v';
  }

  /// "yaklaşık bir kol boyu", "1,5 metre", "yaklaşık 2 metre".
  static String distanceText(DistanceEstimate e) {
    final prefix = e.measured ? '' : 'yaklaşık ';
    if (e.meters < 0.7) return '${prefix}bir kol boyu';
    final halves = (e.meters * 2).round() / 2;
    final number = halves == halves.roundToDouble()
        ? halves.toStringAsFixed(0)
        : halves.toStringAsFixed(1).replaceAll('.', ',');
    return '$prefix$number metre';
  }

  /// Titreşim/bip aralığı: 2 m'de 0,9 sn, kol boyunda ~0,15 sn.
  static Duration pulseInterval(double meters) {
    final t = ((2.0 - meters) / 1.65).clamp(0.0, 1.0);
    return Duration(milliseconds: (900 - 750 * t).round());
  }

  /// Türkçe büyük harf: "ilaç" → "İlaç", "ışık" → "Işık".
  static String capitalize(String s) {
    if (s.isEmpty) return s;
    final first = switch (s[0]) {
      'i' => 'İ',
      'ı' => 'I',
      final c => c.toUpperCase(),
    };
    return first + s.substring(1);
  }
}
