import '../../../core/models/detection_result.dart';

/// Arama oturumunun ana ekrana bildirdiği olaylar.
sealed class LostItemSearchEvent {
  const LostItemSearchEvent();
}

/// Söylenecek cümle. [final] ise arama bu cümleyle biter (bulundu / vazgeçildi).
final class SearchSpeak extends LostItemSearchEvent {
  const SearchSpeak(this.text, {this.isFinal = false, bool important = false})
    : important = important || isFinal;
  final String text;
  final bool isFinal;

  /// Kaçırılmaması gereken cümle ("kayboldu", bulundu, vazgeçildi): yön
  /// güncellemelerinden farklı olarak kanal meşgulken düşürülmez.
  final bool important;
}

/// Kısa titreşim darbesi (eşya görünürken, yaklaştıkça sıklaşır).
final class SearchPulse extends LostItemSearchEvent {
  const SearchPulse();
}

/// Arama bitti (bulundu veya zaman aşımı); hedef temizlenmeli.
final class SearchEnded extends LostItemSearchEvent {
  const SearchEnded({required this.found});
  final bool found;
}

/// Tek bir kayıp eşya araması: yön söyler, eşya görünürken yaklaştıkça
/// hızlanan titreşim verir, eşya çok yakın ve ortadaysa "elini uzat" deyip
/// biter; [timeout] boyunca göremezse vazgeçer.
///
/// Flutter'a bağlı değildir; saat dışarıdan verilir, bu yüzden test edilebilir.
/// Arkadaşın `yoldas` dalındaki `EsyaArama` akışından uyarlandı.
class LostItemSearch {
  LostItemSearch({
    required this.item,
    required DateTime startedAt,
    this.timeout = const Duration(seconds: 30),
  }) : _lastSeenAt = startedAt;

  /// Aranan eşyanın Türkçe adı (ör. `'bardak'`).
  final String item;
  final Duration timeout;

  /// Tek karelik yanlış tespite kanmamak için gereken ardışık kare sayısı.
  static const int confirmFrames = 2;

  /// Bu süre görülmezse "kayboldu" denir.
  static const Duration lostAfter = Duration(milliseconds: 1500);

  /// Bu süreden eski görüntüde titreşim verilmez.
  static const Duration pulseFreshness = Duration(milliseconds: 800);

  /// Yön değişince en erken bu kadar sonra yeniden konuşulur.
  static const Duration directionChangeGap = Duration(milliseconds: 1500);

  /// Yön değişmese de bu kadar sürede bir yön tekrarlanır.
  static const Duration repeatGap = Duration(seconds: 4);

  DateTime _lastSeenAt;
  DateTime? _lastPulseAt;
  DateTime? _lastSpokenAt;
  String? _lastDirection;
  int _consecutive = 0;
  bool _visible = false;
  bool _everSeen = false;
  bool _ended = false;

  /// Son görülen hedef (ekranda kutu ve özet için).
  DetectionResult? lastTarget;

  bool get isVisible => _visible;
  bool get isEnded => _ended;

  String get _title => capitalize(item);

  /// Bir karedeki hedef eşleşmesi ([best] = en büyük eşleşen kutu veya `null`).
  List<LostItemSearchEvent> onFrame(
    DetectionResult? best,
    DateTime now, {
    String? distanceText,
  }) {
    if (_ended) return const <LostItemSearchEvent>[];
    if (best == null) {
      _consecutive = 0;
      return tick(now);
    }
    if (++_consecutive < confirmFrames) return tick(now);

    lastTarget = best;
    _lastSeenAt = now;
    _visible = true;

    if (isWithinReach(best)) {
      _ended = true;
      return <LostItemSearchEvent>[
        SearchSpeak(
          '$_title tam önünde, çok yakın. Elini uzat.',
          isFinal: true,
        ),
        const SearchEnded(found: true),
      ];
    }

    final events = <LostItemSearchEvent>[];
    final direction = describeDirection(
      best.normalizedCenterX,
      (best.top + best.bottom) / 2,
    );
    final sinceSpoken = _lastSpokenAt == null
        ? null
        : now.difference(_lastSpokenAt!);
    final changed = direction != _lastDirection;
    if (sinceSpoken == null ||
        (changed && sinceSpoken >= directionChangeGap) ||
        sinceSpoken >= repeatGap) {
      final where = distanceText == null
          ? capitalize(direction)
          : '${capitalize(direction)}, $distanceText';
      events.add(
        SearchSpeak(_everSeen ? '$where.' : '$_title görüldü. $where.'),
      );
      _everSeen = true;
      _lastDirection = direction;
      _lastSpokenAt = now;
    }
    events.addAll(tick(now));
    return events;
  }

  /// Zamanla ilgili kararlar: titreşim, "kayboldu", zaman aşımı.
  /// Kare gelmese de düzenli çağrılmalı (ör. 100 ms'de bir).
  List<LostItemSearchEvent> tick(DateTime now) {
    if (_ended) return const <LostItemSearchEvent>[];
    final unseen = now.difference(_lastSeenAt);
    final target = lastTarget;

    if (_visible && target != null && unseen < pulseFreshness) {
      final last = _lastPulseAt;
      if (last == null ||
          now.difference(last) >= pulseInterval(target.boxAreaRatio)) {
        _lastPulseAt = now;
        return const <LostItemSearchEvent>[SearchPulse()];
      }
      return const <LostItemSearchEvent>[];
    }

    if (_visible && unseen >= lostAfter) {
      _visible = false;
      lastTarget = null;
      _lastDirection = null;
      _lastSpokenAt = now;
      return <LostItemSearchEvent>[
        SearchSpeak(
          '$_title kayboldu. Telefonu yavaşça geri çevir.',
          important: true,
        ),
      ];
    }

    if (unseen >= timeout) {
      _ended = true;
      return <LostItemSearchEvent>[
        SearchSpeak(
          _everSeen
              ? '$_title bir süredir görünmüyor. Arama bitti.'
              : '$_title görünmedi. Başka bir yerde deneyelim.',
          isFinal: true,
        ),
        const SearchEnded(found: false),
      ];
    }
    return const <LostItemSearchEvent>[];
  }

  /// Sessizce durdurur (kullanıcı iptal etti, mod değişti, yeni arama).
  void cancel() {
    _ended = true;
    lastTarget = null;
  }

  /// Görüntüdeki yer → "solda, biraz aşağıda" (telefonun gördüğüne göre).
  static String describeDirection(double x, double y) {
    final horizontal = x < 0.35 ? 'solda' : (x > 0.65 ? 'sağda' : null);
    final vertical = y < 0.35 ? 'yukarıda' : (y > 0.65 ? 'aşağıda' : null);
    if (horizontal == null && vertical == null) return 'tam önünde';
    if (horizontal == null) return 'önünde, biraz $vertical';
    if (vertical == null) return horizontal;
    return '$horizontal, biraz $vertical';
  }

  /// Titreşimler arası süre: kutu büyüdükçe (yaklaştıkça) kısalır.
  /// Uzakta ~0,9 s, çok yakında ~0,15 s.
  static Duration pulseInterval(double areaRatio) {
    final t = ((areaRatio - 0.01) / 0.29).clamp(0.0, 1.0);
    return Duration(milliseconds: (900 - 750 * t).round());
  }

  /// Eşya ortada ve görüntünün en az %30'unu kaplıyorsa elle ulaşılabilir.
  static bool isWithinReach(DetectionResult d) =>
      d.boxAreaRatio >= 0.30 &&
      describeDirection(d.normalizedCenterX, (d.top + d.bottom) / 2) ==
          'tam önünde';

  static String capitalize(String s) =>
      s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);
}
