/// Türkçe metin yardımcıları (komut ayrıştırma ve eşya sözlüğü ortak kullanır).
library;

/// Türkçe kurallarıyla küçük harfe çevirir ("İLAÇ" → "ilaç", "IŞIK" → "ışık").
///
/// Dart'ın `toLowerCase`'i Türkçe İ/I'yı bilmez: 'İ' → 'i' + birleşik nokta olur.
String turkishLowerCase(String input) =>
    input.replaceAll('İ', 'i').replaceAll('I', 'ı').toLowerCase();

/// Karşılaştırma için sadeleştirir: küçük harf, aksansız, noktalamasız, tek
/// boşluklu ("Şarj cihazımı bul!" → "sarj cihazimi bul").
String normalizeTurkish(String input) {
  return turkishLowerCase(input)
      .replaceAll('ç', 'c')
      .replaceAll('ğ', 'g')
      .replaceAll('ı', 'i')
      .replaceAll('ö', 'o')
      .replaceAll('ş', 's')
      .replaceAll('ü', 'u')
      .replaceAll('â', 'a')
      .replaceAll('î', 'i')
      .replaceAll('û', 'u')
      .replaceAll(RegExp(r'[^\w\s]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}
