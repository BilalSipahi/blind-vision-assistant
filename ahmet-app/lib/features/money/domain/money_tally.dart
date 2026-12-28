/// Para panelinde ne gösterildiği.
enum TallyPhase {
  /// Tek karede okundu, henüz doğrulanmadı: ekranda görünür, söylenmez.
  reading,

  /// Kameranın önündeki paraların doğrulanmış toplamı.
  visible,

  /// Tek tek sayma sürüyor; toplam birikir.
  counting,

  /// Biten saymanın sonucu, yeni para gösterilene kadar.
  finished,

  /// Fiş ve POS okunuyor; para toplanmaz.
  receipt,
}

/// Ekrandaki toplam.
class MoneyTally {
  const MoneyTally({
    this.phase = TallyPhase.visible,
    this.kurus = 0,
    this.counts = const <String, int>{},
  });

  final TallyPhase phase;
  final int kurus;

  /// `para_tanima` anahtarları: `b100TL`, `m50kr`.
  final Map<String, int> counts;

  int get pieces => counts.values.fold(0, (t, n) => t + n);
  bool get isEmpty => pieces == 0;
}
