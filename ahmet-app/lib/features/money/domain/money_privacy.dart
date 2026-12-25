/// Gizli mod: para tutarı hoparlörden söylenmez ve ekrana yazılmaz.
///
/// Kulaklık takılıyken tutar kulaklıktan söylenir. Takılı değilse yalnızca tek
/// bir banknotun değeri titreşimle verilir; toplam titreşimle verilmez, çünkü
/// yanlış anlaşılabilir.
class MoneyPrivacy {
  const MoneyPrivacy._();

  static final RegExp _amount = RegExp(r'\d[\d.,]*\s*(türk lirası|lira|tl|kuruş)', caseSensitive: false);
  static final RegExp _addedNote = RegExp(r'^(\d+) lira eklendi\.');
  static final RegExp _onlyNote = RegExp(r'^Toplam (\d+) lira\. 1 adet \1 lira\.');
  static final RegExp _sentenceEnd = RegExp(r'(?<=[.!?])\s+');

  static bool mentionsAmount(String text) => _amount.hasMatch(text);

  /// Cümle tek bir banknotu anlatıyorsa değeri (lira), yoksa `null`.
  static int? singleNote(String text) {
    final match = _addedNote.firstMatch(text) ?? _onlyNote.firstMatch(text);
    final lira = match == null ? null : int.parse(match[1]!);
    return pulses.containsKey(lira) ? lira : null;
  }

  /// Banknot değeri → bir uzun titreşimden sonraki kısa titreşim sayısı.
  static const Map<int, int> pulses = <int, int>{5: 1, 10: 2, 20: 3, 50: 4, 100: 5, 200: 6};

  /// Hoparlörden söylenecek hâli: tutar çıkar, uyarılar ("paraları ayırın") kalır.
  static String speech(String text) => _mask(
        text,
        singleNote(text) != null ? 'Tutar gizli, titreşimi say.' : 'Tutar gizli. Duymak için kulaklık tak.',
      );

  static String screen(String text) => _mask(text, 'Tutar gizli.');

  static String _mask(String text, String replacement) => mentionsAmount(text)
      ? <String>[replacement, ...text.split(_sentenceEnd).where((s) => !mentionsAmount(s))].join(' ')
      : text;

  static const String onMessage =
      'Gizli mod açık. Tutarı yalnızca kulaklıktan söylerim, ekrana yazmam. '
      'Kulaklık yoksa tek bir banknotu titreşimle bildiririm. Bir uzun titreşimden sonraki kısa titreşimleri say. '
      'Beşlik bir, onluk iki, yirmilik üç, ellilik dört, yüzlük beş, iki yüzlük altı.';
  static const String offMessage = 'Gizli mod kapalı. Tutarları sesli söylerim.';
}
