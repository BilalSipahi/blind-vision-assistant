import '../../../core/text/turkish_text.dart';
import 'item_detector.dart';
import 'item_lexicon.dart';

/// Ayrıştırılmış arama isteği.
class ItemSearchRequest {
  const ItemSearchRequest({
    required this.query,
    required this.explicit,
    required this.searchable,
  });

  final ItemQuery query;

  /// Cümlede arama fiili var mı ("bul", "ara", "nerede", "kaybettim",
  /// "görüyor musun")? Yoksa kullanıcı yalnızca eşyanın adını söylemiştir.
  final bool explicit;

  /// Kayıp eşya araması başlatılabilir mi? ("araba nerede" gibi sokak
  /// nesneleri ve insanlar aranmaz.)
  final bool searchable;
}

/// Türkçe doğal cümleden aranan eşyayı, rengini ve niteliklerini çıkarır.
///
/// "Anahtarımı bul", "Mavi kupa nerede?", "Şarj cihazını ara", "Kitap görüyor
/// musun?", yalnızca "bardak". Sözlükte olmayan eşyalar ("tespihimi bul",
/// "abdest havlumu bul") da reddedilmez: kullanıcının sözüyle VLM katmanına
/// gider.
class ItemQueryParser {
  const ItemQueryParser._();

  /// Arama fiilleri (sadeleştirilmiş, tam kelime).
  static final RegExp _searchVerb = RegExp(
    r'(^| )(bul|bulur|bulsana|bulabilir|bulabilirmisin|buluver|ara|arar|ariyorum|arayin|arasana|arayabilir'
    r'|nerede|nerde|neredeydi|nereye|kayip|kayboldu|kaybettim|kaybolan|kaybettigim|goruyor|goruyormusun|gorebiliyor)( |$)',
  );

  /// Eşya adı sayılmayan dolgu kelimeleri.
  static const Set<String> _fillers = <String>{
    'benim', 'lutfen', 'su', 'bu', 'o', 'bir', 'acaba', 'hemen', 'simdi', 'bana', 'beni', 'sen',
    'misin', 'musun', 'mi', 'mu', 'mısın', 'yardim', 'et', 'eder', 'edermisin', 'icin', 've',
    'nerede', 'nerde', 'bul', 'bulur', 'ara', 'arar', 'goruyor', 'kayboldu', 'kaybettim', 'acil',
    'yerde', 'masada', 'odada', 'evde', 'burada', 'surada', 'etrafta', 'etrafimda', 'onumde',
    'esya', 'esyam', 'esyami', 'esyalarimi', 'sey', 'seyi', 'seyimi', 'birsey', 'bisey', 'birseyi',
  };

  static const Map<String, ItemColor> _colors = <String, ItemColor>{
    'kirmizi': ItemColor.red,
    'al': ItemColor.red,
    'turuncu': ItemColor.orange,
    'sari': ItemColor.yellow,
    'yesil': ItemColor.green,
    'mavi': ItemColor.blue,
    'lacivert': ItemColor.navy,
    'mor': ItemColor.purple,
    'eflatun': ItemColor.purple,
    'pembe': ItemColor.pink,
    'kahverengi': ItemColor.brown,
    'kahve': ItemColor.brown,
    'bej': ItemColor.beige,
    'krem': ItemColor.beige,
    'altin': ItemColor.gold,
    'siyah': ItemColor.black,
    'kara': ItemColor.black,
    'beyaz': ItemColor.white,
    'gri': ItemColor.gray,
    'fume': ItemColor.gray,
    'gumus': ItemColor.silver,
  };

  static const Map<String, ItemAttribute> _attributes = <String, ItemAttribute>{
    'buyuk': ItemAttribute.big,
    'kocaman': ItemAttribute.big,
    'kucuk': ItemAttribute.small,
    'ufak': ItemAttribute.small,
    'minik': ItemAttribute.small,
    'uzun': ItemAttribute.long,
    'kisa': ItemAttribute.short,
    'yeni': ItemAttribute.newItem,
    'eski': ItemAttribute.old,
    'bos': ItemAttribute.empty,
    'dolu': ItemAttribute.full,
    'plastik': ItemAttribute.plastic,
    'metal': ItemAttribute.metal,
    'cam': ItemAttribute.glass,
    'deri': ItemAttribute.leather,
    'kumas': ItemAttribute.fabric,
    'yuvarlak': ItemAttribute.round,
    'kare': ItemAttribute.square,
    'cizgili': ItemAttribute.striped,
    'desenli': ItemAttribute.patterned,
  };

  /// Cümle bir eşya araması mı? Değilse `null`.
  static ItemSearchRequest? parse(String rawText) {
    final normalized = normalizeTurkish(rawText);
    if (normalized.isEmpty) return null;
    final words = normalized.split(' ');
    final explicit = _searchVerb.hasMatch(normalized);

    final match = ItemLexicon.match(normalized);
    if (match != null) {
      final itemWords = <int>{
        for (var i = match.firstWord; i < match.firstWord + match.wordCount; i++) i,
      };
      final color = _colorBefore(words, match.firstWord);
      final attributes = _attributesBefore(words, match.firstWord);
      final query = ItemQuery(
        rawText: rawText.trim(),
        target: match.entry.display,
        cocoClasses: match.entry.cocoClasses,
        englishHint: match.entry.english,
        color: color,
        attributes: attributes,
      );
      if (!explicit) {
        // Fiil yoksa cümle yalnızca eşyadan (ve renk/nitelikten) oluşmalı:
        // "bardak", "mavi kupa". "Bardak çok sıcak" arama değildir.
        final rest = <String>[
          for (var i = 0; i < words.length; i++)
            if (!itemWords.contains(i) &&
                !_colors.containsKey(words[i]) &&
                !_attributes.containsKey(words[i]) &&
                !_fillers.contains(words[i]))
              words[i],
        ];
        if (rest.isNotEmpty) return null;
      }
      return ItemSearchRequest(
        query: query,
        explicit: explicit,
        searchable: match.entry.searchable,
      );
    }

    // Sözlükte yok: yalnızca açık arama fiili ve kişisel eşya biçimi ("-ım",
    // "-imi": "tespihimi bul", "abdest havlum nerede") varsa serbest arama.
    // "Eczaneyi bul", "kapı nerede" gibi yer/sahne soruları burada elenir.
    if (!explicit) return null;
    final free = _freeTarget(rawText, words);
    if (free == null) return null;
    return ItemSearchRequest(
      query: ItemQuery(
        rawText: rawText.trim(),
        target: free.target,
        color: free.color,
        attributes: free.attributes,
        fromLexicon: false,
      ),
      explicit: true,
      searchable: true,
    );
  }

  static ItemColor? _colorBefore(List<String> words, int itemStart) {
    for (var i = itemStart - 1; i >= 0 && i >= itemStart - 3; i--) {
      final c = _colorOf(words[i]);
      if (c != null) return c;
    }
    return null;
  }

  static ItemColor? _colorOf(String word) {
    final exact = _colors[word];
    if (exact != null) return exact;
    for (final entry in _colors.entries) {
      // "kırmızıyı", "maviyi" gibi ekli hâller (kısa renk adları hariç).
      if (entry.key.length >= 4 && word.startsWith(entry.key) && word.length <= entry.key.length + 3) {
        return entry.value;
      }
    }
    return null;
  }

  static List<ItemAttribute> _attributesBefore(List<String> words, int itemStart) {
    final out = <ItemAttribute>[];
    for (var i = itemStart - 1; i >= 0 && i >= itemStart - 3; i--) {
      final a = _attributes[words[i]];
      if (a != null && !out.contains(a)) out.insert(0, a);
    }
    return out;
  }

  /// "tespihimi bul" → "tespihim". Arama fiilinden önceki, dolgu olmayan
  /// kelimeler eşyadır; son kelime 1. tekil iyelik eki taşımalıdır.
  static ({String target, ItemColor? color, List<ItemAttribute> attributes})? _freeTarget(
    String rawText,
    List<String> normalizedWords,
  ) {
    final rawWords = turkishLowerCase(rawText)
        .replaceAll(RegExp(r"[^\p{L}\p{N}\s]", unicode: true), ' ')
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    if (rawWords.length != normalizedWords.length) return null;

    final verbIndex = normalizedWords.indexWhere((w) => _searchVerb.hasMatch(w));
    if (verbIndex <= 0) return null;

    final targetIdx = <int>[];
    ItemColor? color;
    final attributes = <ItemAttribute>[];
    for (var i = 0; i < verbIndex; i++) {
      final w = normalizedWords[i];
      if (_fillers.contains(w)) continue;
      final c = _colorOf(w);
      if (c != null && targetIdx.isEmpty) {
        color = c;
        continue;
      }
      final a = _attributes[w];
      if (a != null && targetIdx.isEmpty) {
        attributes.add(a);
        continue;
      }
      targetIdx.add(i);
    }
    if (targetIdx.isEmpty || targetIdx.length > 3) return null;
    final lastNorm = normalizedWords[targetIdx.last];
    if (!RegExp(r'(m|m[iu])$').hasMatch(lastNorm) || lastNorm.length < 3) return null;

    final parts = [for (final i in targetIdx) rawWords[i]];
    // Belirtme ekini at, iyelik kalsın: "tespihimi" → "tespihim".
    parts[parts.length - 1] = parts.last.replaceFirst(RegExp(r'm[ıiuü]$'), 'm');
    return (target: parts.join(' '), color: color, attributes: attributes);
  }
}
