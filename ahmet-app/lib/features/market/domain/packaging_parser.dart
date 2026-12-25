import '../../../core/text/turkish_text.dart';
import 'packaging_text.dart';
import 'product.dart';

/// Ambalaj yazısından alan ayıklama. Yalnızca gerçekten okunan metni döndürür.
class PackagingParser {
  const PackagingParser._();

  static final RegExp _ingredientsStart = RegExp(r'\b(icindekiler|ingredients|bilesenler)\b');
  static final RegExp _ingredientsEnd = RegExp(
    r'\b(besin (ogeleri|degerleri)|enerji|nutrition|uretici|uretim yeri|ithalatci|saklama|serin|'
    r'son (tuketim|kullanma)|tavsiye edilen|net (agirlik|miktar)|menşei|mensei|musteri|tuketici|isletme kayit)\b',
  );
  static final RegExp _allergenLine = RegExp(r'\balerjen\w*|\ballergens?\b|eser miktar|icerebilir|may contain');

  /// Bu güvenin altındaki satırlar alerjen kanıtı sayılmaz.
  static const double minConfidence = 0.5;

  /// "İçindekiler: …" bölümü ve ayrı yazılmış alerjen satırları; başlık
  /// okunamadıysa `null` (rastgele yazıdan "içindekiler" çıkarılmaz).
  static String? ingredients(PackagingText text) {
    final out = <String>[];
    var inside = false;
    var hasHeading = false;
    for (final line in text.lines) {
      if ((line.confidence ?? 1) < minConfidence) continue;
      final key = normalizeTurkish(line.text);
      if (_ingredientsStart.hasMatch(key)) {
        inside = true;
        hasHeading = true;
      } else if (inside && _ingredientsEnd.hasMatch(key)) {
        inside = false;
      }
      if (inside || _allergenLine.hasMatch(key)) out.add(line.text.trim());
    }
    if (out.isEmpty) return null;
    final joined = out.join('\n');
    return hasHeading && joined.length < 20 ? null : joined;
  }

  /// En büyük harflerle yazılmış satırlar: genellikle marka ve ürün adı.
  static List<String> headline(PackagingText text, {int max = 3}) {
    final candidates = <PackagingLine>[
      for (final l in text.lines)
        if ((l.confidence ?? 1) >= minConfidence && _isName(l.text)) l,
    ];
    if (candidates.isEmpty) return const <String>[];
    final tallest = candidates.map((l) => l.height).reduce((a, b) => a > b ? a : b);
    final big = tallest <= 0
        ? candidates.take(max).toList()
        : (candidates.where((l) => l.height >= tallest * 0.45).toList()
              ..sort((a, b) => b.height.compareTo(a.height)))
            .take(max)
            .toList();
    big.sort((a, b) => a.top.compareTo(b.top));
    return <String>[for (final l in big) l.text.trim()];
  }

  static bool _isName(String s) {
    final letters = RegExp(r'[a-zA-ZçğıöşüÇĞİÖŞÜ]').allMatches(s).length;
    return letters >= 3 && letters * 2 >= s.replaceAll(' ', '').length && s.trim().split(RegExp(r'\s+')).length <= 6;
  }

  static final RegExp _amount = RegExp(
    r'(?<![\d.,])(\d{1,4}(?:[.,]\d{1,2})?)\s?(kg|gr?|gram|ml|cl|lt?|litre)(?![a-zA-ZçğıöşüÇĞİÖŞÜ])',
    caseSensitive: false,
  );

  /// Net miktar; birden çok farklı miktar varsa (besin tablosu) yalnızca "net"
  /// yazan satıra güvenilir.
  static String? amount(PackagingText text) {
    final all = <String>{};
    for (final l in text.lines) {
      final key = normalizeTurkish(l.text);
      final m = _amount.firstMatch(l.text);
      if (m == null) continue;
      if (RegExp(r'\bnet\b').hasMatch(key)) return m[0]!.trim();
      all.add(m[0]!.trim().toLowerCase().replaceAll(' ', ''));
    }
    return all.length == 1 ? all.first : null;
  }

  static final RegExp _minutes = RegExp(r'\b\d{1,3}(?: \d{1,3})? ?(dk|dakika|min|minutes?)\b');
  static final RegExp _cookWord = RegExp(r'pisir|hasla|kayna|firin|demle|bekle|kizart|cook|boil|bake');

  /// Pişirme süresi geçen satır(lar), olduğu gibi.
  static String? cookingInstruction(PackagingText text) {
    for (var i = 0; i < text.lines.length; i++) {
      if (!_minutes.hasMatch(normalizeTurkish(text.lines[i].text))) continue;
      final around = <String>[
        if (i > 0) text.lines[i - 1].text,
        text.lines[i].text,
        if (i + 1 < text.lines.length) text.lines[i + 1].text,
      ];
      if (around.any((l) => _cookWord.hasMatch(normalizeTurkish(l)))) return text.lines[i].text.trim();
    }
    return null;
  }

  static const Set<String> _questionWords = <String>{
    'bu', 'bunun', 'su', 'urun', 'urunun', 'paket', 'paketin', 'ne', 'nedir', 'neli', 'nasil', 'kac', 'hangi', 'var', //
    'mi', 'mu', 'icinde', 'ici', 'bunda', 'icerisinde', 'iceriyor', 'nerede', 'midir', 've', 'ile', 'icin', 'bir', 'bana', 'soyle',
  };

  /// Soruda geçen anlamlı kelimeyi içeren satır ("aroması ne" → "Çilek aromalı").
  static String? lineAbout(PackagingText text, String question) {
    final keys = normalizeTurkish(question)
        .split(' ')
        .where((w) => w.length >= 4 && !_questionWords.contains(w))
        .map((w) => w.length > 5 ? w.substring(0, 5) : w)
        .toList();
    if (keys.isEmpty) return null;
    for (final l in text.lines) {
      final words = normalizeTurkish(l.text).split(' ');
      if (keys.any((k) => words.any((w) => w.startsWith(k)))) return l.text.trim();
    }
    return null;
  }

  /// Uzun yazıyı dinlenebilir uzunlukta keser.
  static String forSpeech(String text, {int maxChars = 420}) {
    final flat = Product.speakQuantity(text.replaceAll(RegExp(r'\s+'), ' ').trim());
    if (flat.length <= maxChars) return flat;
    final cut = flat.lastIndexOf(' ', maxChars);
    return '${flat.substring(0, cut > 0 ? cut : maxChars)}. Devamı var.';
  }
}
