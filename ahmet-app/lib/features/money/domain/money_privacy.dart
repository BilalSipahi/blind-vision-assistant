/// Para tutarı çevredekilerin de duyacağı hoparlörden nasıl bildirilsin?
enum AmountVoice {
  /// Kulaklıkta sesli, kulaklık yoksa titreşim kodu.
  private,

  /// Kulaklık yoksa kısık sesle.
  whisper,

  /// Varsayılan: her zaman sesli.
  aloud;

  /// Hiç ayarlanmadıysa sesli. Kayıt bozuksa kullanıcının gizliyi seçmiş
  /// olabileceği varsayılır.
  static AmountVoice fromName(String? name) => name == null
      ? AmountVoice.aloud
      : values.where((v) => v.name == name).firstOrNull ?? AmountVoice.private;
}

/// Tutarı gizleme kuralları.
///
/// Titreşimle yalnızca tek bir banknot bildirilir; toplam bildirilmez, çünkü
/// yanlış anlaşılabilir.
abstract final class MoneyPrivacy {
  static final RegExp _amount = RegExp(r'\d[\d.,]*\s*(türk lirası|lira|tl|kuruş)', caseSensitive: false);
  static final RegExp _addedNote = RegExp(r'^(\d+) lira eklendi\.');
  static final RegExp _onlyNote = RegExp(r'^Toplam (\d+) lira\. 1 adet \1 lira\.');
  static final RegExp _sentenceEnd = RegExp(r'(?<=[.!?])\s+');

  static bool mentionsAmount(String text) => _amount.hasMatch(text);

  /// Cümle tek bir banknotu anlatıyorsa değeri (lira), yoksa `null`.
  static int? singleNote(String text) {
    final match = _addedNote.firstMatch(text) ?? _onlyNote.firstMatch(text);
    final lira = match == null ? null : int.parse(match[1]!);
    return codes.containsKey(lira) ? lira : null;
  }

  /// Banknot → titreşim kodu (`.` kısa, `-` uzun).
  ///
  /// Küçük banknotlar yalnızca kısa, büyükler uzunla başlar: 5 ile 50, 20 ile
  /// 200 hem ilk darbede hem sayıda ayrılır. Hiçbiri üç darbeyi geçmez.
  static const Map<int, String> codes = <int, String>{5: '.', 10: '..', 20: '...', 50: '-.', 100: '-', 200: '--'};

  /// Kod alıştırmasında söylenen ad; tutar gibi görünmediği için gizlenmez.
  static const Map<int, String> names = <int, String>{
    5: 'Beşlik', 10: 'Onluk', 20: 'Yirmilik', 50: 'Ellilik', 100: 'Yüzlük', 200: 'İki yüzlük', //
  };

  static String describeCode(int lira) => switch (codes[lira]!) {
        '.' => 'bir kısa',
        '..' => 'iki kısa',
        '...' => 'üç kısa',
        '-.' => 'bir uzun bir kısa',
        '-' => 'bir uzun',
        _ => 'iki uzun',
      };

  /// Hoparlörden söylenecek hâli: tutar çıkar, uyarılar ("paraları ayırın") kalır.
  static String speech(String text) => _mask(
        text,
        singleNote(text) != null
            ? 'Tutar gizli, titreşimi dinle.'
            : 'Tutar gizli. Duymak için kulaklık tak ya da fısılda de.',
      );

  static String screen(String text) => _mask(text, 'Tutar gizli.');

  static String _mask(String text, String replacement) => mentionsAmount(text)
      ? <String>[replacement, ...text.split(_sentenceEnd).where((s) => !mentionsAmount(s))].join(' ')
      : text;

  /// Para moduna girerken, tutar gizliyken bir kez söylenir.
  static const String intro =
      'Kulaklık takılı değil, tutarı titreşimle bildiririm. Kodları öğrenmek için titreşim kodlarını öğret, '
      'sesli duymak için sesli söyle de.';

  static String message(AmountVoice voice) => switch (voice) {
        AmountVoice.private =>
          'Gizli mod açık. Tutarı yalnızca kulaklıktan söylerim, ekrana yazmam. Kulaklık yoksa tek bir banknotu '
              'titreşimle bildiririm. Kodları öğrenmek için titreşim kodlarını öğret de.',
        AmountVoice.whisper => 'Fısıltı modu açık. Kulaklık yoksa tutarı kısık sesle söylerim.',
        AmountVoice.aloud => 'Gizli mod kapalı. Tutarları sesli söylerim.',
      };
}
