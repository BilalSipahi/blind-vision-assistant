/// Aynı değer kısa sürede en az iki ayrı karede okunmadan "kesin" sayılmaz.
///
/// Barkod, tarih ve fiyat için ortak kural: tek karede yanlış okunan bir rakam
/// kullanıcıya gerçekmiş gibi söylenmez.
class ReadingConsensus<T> {
  ReadingConsensus({this.window = const Duration(seconds: 8), this.required = 2});

  final Duration window;
  final int required;
  final List<(T, DateTime)> _readings = <(T, DateTime)>[];

  void add(T value, DateTime at) {
    _prune(at);
    _readings.add((value, at));
  }

  /// Yeterince tekrarlanan ve çelişmeyen değer. Başka bir değer de aynı
  /// güçte okunduysa `null`.
  T? confirmed(DateTime now) {
    _prune(now);
    final counts = <T, int>{};
    for (final (value, _) in _readings) {
      counts[value] = (counts[value] ?? 0) + 1;
    }
    final ranked = counts.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    if (ranked.isEmpty || ranked.first.value < required) return null;
    if (ranked.length > 1 && ranked[1].value * 2 > ranked.first.value) return null;
    return ranked.first.key;
  }

  /// Hiç okuma var mı (kesinleşmemiş olsa da)?
  bool hasAny(DateTime now) {
    _prune(now);
    return _readings.isNotEmpty;
  }

  void clear() => _readings.clear();

  void _prune(DateTime now) => _readings.removeWhere((r) => now.difference(r.$2) > window);
}
