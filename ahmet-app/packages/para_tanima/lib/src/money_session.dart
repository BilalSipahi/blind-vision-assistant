import 'money_models.dart';

/// Art arda gelen sonuçları süzer ve ne söyleneceğine karar verir.
///
/// * Normal: aynı okuma üst üste [needed] kez görülünce toplam bir kez söylenir; değişmedikçe tekrarlanmaz.
///   Kalabalık masada her karede birkaç para kaçabilir. Bu yüzden son [_windowSize] okuma birleştirilir: en az
///   iki kez görülen banknot, sonraki karede kaçsa da sayılır; madeni paralarda en sık görülen okuma alınır.
///   Üst üste duran veya tanınmayan para varsa kullanıcı uyarılır; ekranı göremeyen biri eksik toplamı fark edemez.
/// * Tek tek say: [startCounting] ile açılır. Gösterilen para eklenir; masa boşaltılmadan yanına konan para da
///   yalnız kendisi kadar eklenir. Bir kısmı kaldırılıp başkası konduysa hangisinin yeni olduğu bilinemez, söylenir.
class MoneySession {
  MoneySession({this.needed = 2, this.neededEmpty = 2, int Function()? clockMs})
      : _now = clockMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final int needed, neededEmpty;
  final int Function() _now;

  String? _candidate;
  int _streak = 0;
  String? _spoken;
  String? _last;
  bool _counting = false, _armed = true;
  final List<Map<String, int>> _steps = <Map<String, int>>[];

  /// Sayılmış olup hâlâ masada duran paralar ve son üç okuma (tek tek saymada).
  Map<String, int> _placed = const <String, int>{};
  final List<Map<String, int>> _recent = <Map<String, int>>[];
  int _hintAt = -1000000;
  int _emptySince = -1;

  static const int _windowSize = 5;
  final List<Map<String, int>> _window = <Map<String, int>>[];
  final Set<String> _seenTogether = <String>{};
  Map<String, int> _spokenCounts = const <String, int>{};
  String? _mergedId;
  int _mergedStreak = 0;

  // Son okumalarda tanınmayan parça / üst üste para var mıydı; en son hangi uyarı söylendi (0 yok, 1 üst üste, 2 eksik)
  final List<int> _doubts = <int>[];
  int _warned = 0;
  static const String _missingText = 'Dikkat, tanıyamadığım para olabilir, toplam eksik kalmış olabilir. Paraları ayırın.';
  static const String _stackedText = 'Paralar üst üste duruyor. Altta kalan para sayılmamış olabilir, ayırıp yeniden gösterin.';

  bool get isCounting => _counting;
  int get steps => _steps.length;

  Map<String, int> get sumCounts {
    final c = <String, int>{};
    for (final s in _steps) {
      s.forEach((k, v) => c[k] = (c[k] ?? 0) + v);
    }
    return c;
  }

  int get sumKurus => _kurus(sumCounts);

  /// Kameranın önündeki paraların en son söylenen toplamı (tek tek saymada boştur).
  Map<String, int> get visibleCounts => _spokenCounts;
  int get visibleKurus => _kurus(_spokenCounts);

  static int _kurus(Map<String, int> c) => c.entries.fold(0, (t, e) {
        final n = int.parse(e.key.replaceAll(RegExp('[^0-9]'), ''));
        return t + (e.key.endsWith('kr') ? n : n * 100) * e.value;
      });

  static String _id(Map<String, int> c) => (c.entries.map((e) => '${e.key}:${e.value}').toList()..sort()).join(',');

  /// Yeni sonucu işler; söylenecek bir şey varsa döndürür.
  String? add(MoneyResult r) {
    final counts = r.counts, id = _id(counts);
    if (id == _candidate) {
      _streak++;
    } else {
      _candidate = id;
      _streak = 1;
    }
    if (!_counting) _remember(counts);
    if (_counting) {
      _recent.add(counts);
      if (_recent.length > 3) _recent.removeAt(0);
    }
    _doubts.add(r.unexplained ? 2 : r.stacked ? 1 : 0);
    if (_doubts.length > _windowSize) _doubts.removeAt(0);
    if (r.isEmpty) {
      if (_emptySince < 0) _emptySince = _now();
      if (_streak < neededEmpty) return null;
      _spoken = null;
      _forget();
      if (_counting && !_armed) {
        _armed = true;
        _placed = const <String, int>{};
        _recent.clear();
        return _say('Sıradaki parayı koyun.');
      }
      return _hint(r);
    }
    _emptySince = -1;
    if (!_counting) return _addMerged(id);
    return _addCounted(counts, id);
  }

  String? _addCounted(Map<String, int> counts, String id) {
    // Son üç okumanın ikisinde görülen paralar; tek karelik yanılma ve kaçırma etkilemez
    final sure = _confirmed();
    if (_armed) {
      if (_streak >= needed) return _count(counts, counts);
      return _recent.length == 3 && sure.isNotEmpty ? _count(sure, sure) : null;
    }
    final extra = <String, int>{
      for (final e in sure.entries)
        if (e.value > (_placed[e.key] ?? 0)) e.key: e.value - (_placed[e.key] ?? 0)
    };
    if (extra.isEmpty) return null;
    if (_placed.entries.every((e) => (sure[e.key] ?? 0) >= e.value)) return _count(extra, sure);
    // Sayılmış paraların hiçbiri üç karedir yoksa masadaki para yenisiyle değiştirilmiştir
    if (!counts.keys.any(_placed.containsKey)) {
      return _recent.any((c) => c.keys.any(_placed.containsKey)) ? null : _count(sure, sure);
    }
    if (_streak < needed || id == _spoken) return null;
    _spoken = id;
    return _say('Önce önceki parayı kaldırın.');
  }

  Map<String, int> _confirmed() {
    final out = <String, int>{};
    for (final k in <String>{for (final c in _recent) ...c.keys}) {
      final n = <int>[for (final c in _recent) c[k] ?? 0]..sort();
      final second = n.length > 1 ? n[n.length - 2] : 0;
      if (second > 0) out[k] = second;
    }
    return out;
  }

  /// [added] toplama girer; masada artık [placed] duruyor.
  String _count(Map<String, int> added, Map<String, int> placed) {
    final beside = _kurus(added) < _kurus(placed);
    _steps.add(added);
    _placed = placed;
    _armed = false;
    final doubt = _doubt() > 0 ? ' Dikkat, altında başka para olabilir.' : '';
    return _say('${moneyText(_kurus(added))} eklendi. Toplam ${moneyText(sumKurus)}.$doubt${beside ? '' : ' Parayı kaldırın.'}');
  }

  String? _addMerged(String rawId) {
    final m = _merged(), id = _id(m);
    if (id == _mergedId) {
      _mergedStreak++;
    } else {
      _mergedId = id;
      _mergedStreak = 1;
    }
    if (m.isEmpty) return null;
    final doubt = _doubt(), settled = _mergedStreak >= 2 || (id == rawId && _streak >= needed);
    if (id == _spoken) {
      // Toplam aynı kaldı: yalnız yeni bir kuşku doğduysa ya da bütün kuşkular bittiyse konuşulur
      if (doubt > _warned) {
        _warned = doubt;
        return _say(doubt == 2 ? _missingText : _stackedText);
      }
      if (_warned == 0 || _doubts.length < _windowSize || _doubts.any((d) => d > 0)) return null;
      _warned = 0;
      return _say('Paralar artık ayrı. Toplam ${moneyText(_kurus(m))}.');
    }
    if (!settled) return null;
    _spoken = id;
    _spokenCounts = m;
    final text = '${doubt == 2 ? 'En az' : 'Toplam'} ${moneyText(_kurus(m))}. ${describe(m)}.';
    if (doubt <= _warned) return _say(text);
    _warned = doubt;
    return _say('$text ${doubt == 2 ? _missingText : _stackedText}');
  }

  /// Tek karelik yanılma uyarı doğurmaz: son okumaların en az ikisinde ve yarıya yakınında görülmelidir.
  int _doubt() {
    final n = _doubts.length, missing = _doubts.where((d) => d == 2).length, any = _doubts.where((d) => d > 0).length;
    bool enough(int c) => c >= 2 && c * 5 >= n * 2;
    return enough(missing) ? 2 : enough(any) ? 1 : 0;
  }

  static String _pair(String a, String b) => a.compareTo(b) < 0 ? '$a $b' : '$b $a';

  void _remember(Map<String, int> counts) {
    _window.add(counts);
    if (_window.length > _windowSize) _window.removeAt(0);
    final n = counts.keys.where((k) => k.startsWith('b')).toList();
    for (final a in n) {
      for (final b in n) {
        _seenTogether.add(_pair(a, b));
      }
    }
  }

  void _forget() {
    _window.clear();
    _doubts.clear();
    _warned = 0;
    _seenTogether.clear();
    _spokenCounts = const <String, int>{};
    _mergedId = null;
    _mergedStreak = 0;
  }

  /// Son okumaların ortak sonucu.
  Map<String, int> _merged() {
    final out = <String, int>{};
    final keys = <String>{for (final w in _window) ...w.keys.where((k) => k.startsWith('b'))};
    final lastSeen = <String, int>{for (final k in keys) k: _window.lastIndexWhere((w) => w.containsKey(k))};
    // En son görülenden başlanır: hiç aynı karede görünmemiş iki banknot art arda gösterilmiştir, toplanmaz
    for (final k in keys.toList()..sort((a, b) => lastSeen[b]!.compareTo(lastSeen[a]!))) {
      final c = <int>[for (final w in _window) w[k] ?? 0];
      final recent = c.sublist(c.length > 4 ? c.length - 4 : 0).fold<int>(0, (m, v) => v > m ? v : m);
      final sorted = List<int>.of(c)..sort();
      var n = sorted.length > 1 ? sorted[sorted.length - 2] : 0;
      final said = _spokenCounts[k] ?? 0;
      if (said > n) n = said < recent ? said : recent; // söylenen banknot tek karelik kaçırmayla düşmez
      if (recent == 0) n = 0;
      if (n > 0 && out.keys.every((o) => _seenTogether.contains(_pair(o, k)))) out[k] = n;
    }
    out.addAll(_mergedCoins());
    return out;
  }

  Map<String, int> _mergedCoins() {
    final sets = <Map<String, int>>[
      for (final w in _window)
        <String, int>{
          for (final e in w.entries)
            if (e.key.startsWith('m')) e.key: e.value
        }
    ];
    final votes = <String, int>{};
    for (final s in sets) {
      votes[_id(s)] = (votes[_id(s)] ?? 0) + 1;
    }
    Map<String, int>? best;
    for (final s in sets.reversed) {
      if (best == null || votes[_id(s)]! > votes[_id(best)]!) best = s;
    }
    if (best != null && votes[_id(best)]! >= 2) return best;
    if (sets.length < _windowSize) return const <String, int>{};
    // Beş okuma da farklıysa her paranın ortanca adedi alınır
    final out = <String, int>{};
    for (final k in <String>{for (final s in sets) ...s.keys}) {
      final c = <int>[for (final s in sets) s[k] ?? 0]..sort();
      if (c[c.length ~/ 2] > 0) out[k] = c[c.length ~/ 2];
    }
    return out;
  }

  String? _hint(MoneyResult r) {
    final now = _now();
    if (now - _hintAt < 9000 || now - _emptySince < 3000) return null;
    final h = r.brightness < 45
        ? 'Ortam karanlık. Işığı açın.'
        : r.sharpness < 5
            ? 'Görüntü net değil. Telefonu sabit tutun.'
            : 'Para görünmüyor. Telefonu paranın üstünde otuz santim yukarıda tutun.';
    _hintAt = now;
    return h;
  }

  String _say(String s) {
    _hintAt = _now();
    return _last = s;
  }

  /// Son söyleneni tekrar eder.
  String repeat() => _last ?? 'Henüz sayılmış para yok.';

  String startCounting() {
    _counting = true;
    _armed = true;
    _steps.clear();
    _reset();
    return _say('Tek tek sayma açık. Parayı kameranın altına koyun.');
  }

  /// Son eklenen parayı geri alır.
  String undo() {
    if (_steps.isEmpty) return _say('Geri alınacak para yok.');
    final s = _steps.removeLast();
    return _say('${moneyText(_kurus(s))} çıkarıldı. Toplam ${moneyText(sumKurus)}.');
  }

  /// Saymayı bitirir ve toplamı söyler. Sonucu saklamak için önce [sumCounts] ve [sumKurus] okunmalıdır.
  String finishCounting() {
    final s = _steps.isEmpty ? 'Hiç para sayılmadı.' : 'Sayma bitti. Toplam ${moneyText(sumKurus)}. ${describe(sumCounts)}.';
    _counting = false;
    _armed = true;
    _steps.clear();
    _forget();
    _spoken = _candidate; // kameranın altında kalan son para hemen yeniden okunmasın
    return _say(s);
  }

  void _reset() {
    _candidate = null;
    _streak = 0;
    _spoken = null;
    _emptySince = -1;
    _placed = const <String, int>{};
    _recent.clear();
    _forget();
  }

  /// Moddan çıkıp geri dönünce çağrılır.
  void reset() {
    _reset();
    _last = null;
    _counting = false;
    _armed = true;
    _steps.clear();
  }
}
