import '../../../core/text/turkish_text.dart';
import 'product.dart';

/// Türk Gıda Kodeksi / AB'nin bildirimi zorunlu 14 alerjeni.
///
/// [_words] sadeleştirilmiş (aksansız, küçük harf) kök kalıplarıdır; Türkçe ve
/// İngilizce ambalajları kapsar.
enum Allergen {
  gluten('gluten', 'Gluten', <String>['en:gluten'],
      r'gluten(?!siz)\w*|bugday\w*|arpa(?!cik)\w*|cavdar\w*|yulaf\w*|irmi[kg]\w*|bulgur\w*|kavuzlu|siyez\w*|malt|wheat|barley|rye|oats?|spelt'),
  milk('sut', 'Süt', <String>['en:milk'],
      r'sut(?:e|u\w*|tozu\w*|lu|lac\w*)?|laktoz(?!suz)\w*|peynir\w*|tereyag\w*|kaymak\w*|yogur[td]\w*|kazein\w*|kefir\w*|milk|lactose|butter|cheese|cream|whey|casein\w*|yogh?urt'),
  eggs('yumurta', 'Yumurta', <String>['en:eggs'], r'yumurta(?!siz)\w*|mayonez\w*|albumin\w*|lizozim\w*|eggs?|lysozyme|mayonnaise'),
  peanuts('yer_fistigi', 'Yer fıstığı', <String>['en:peanuts'], r'yerfistig\w*|fisti[kg]\w*|peanuts?|groundnuts?|arasid\w*'),
  soy('soya', 'Soya', <String>['en:soybeans'], r'soya\w*|soy|soybeans?'),
  nuts('kuruyemis', 'Sert kabuklu kuruyemiş', <String>['en:nuts'],
      r'findi[kg]\w*|badem\w*|ceviz\w*|kaju\w*|antepfistig\w*|fisti[kg]\w*|pekan\w*|makademya\w*|kuruyemis\w*|hazelnuts?|almonds?|walnuts?|cashews?|pistachios?|pecans?|macadamias?|nuts?'),
  sesame('susam', 'Susam', <String>['en:sesame-seeds'], r'susam\w*|tahin\w*|sesame|tahini'),
  fish('balik', 'Balık', <String>['en:fish'], r'bali[kg]\w*|hamsi\w*|somon\w*|fish|anchov\w*|salmon|tuna'),
  crustaceans('kabuklu_deniz', 'Kabuklu deniz ürünü', <String>['en:crustaceans'],
      r'karides\w*|yengec\w*|istakoz\w*|kerevit\w*|kabuklular\w*|crustaceans?|shrimps?|prawns?|crabs?|lobsters?'),
  molluscs('yumusakca', 'Midye ve yumuşakça', <String>['en:molluscs'],
      r'midye\w*|kalamar\w*|ahtapot\w*|yumusakca\w*|molluscs?|mussels?|squids?|octopus|oysters?'),
  celery('kereviz', 'Kereviz', <String>['en:celery'], r'kereviz\w*|celery|celeriac'),
  mustard('hardal', 'Hardal', <String>['en:mustard'], r'hardal\w*|mustard'),
  lupin('aci_bakla', 'Acı bakla', <String>['en:lupin'], r'acibakla\w*|lupin\w*'),
  sulphites('sulfit', 'Sülfit', <String>['en:sulphur-dioxide-and-sulphites'],
      r'sulfit\w*|metabisulfit\w*|kukurtdioksit\w*|sulphites?|sulfites?|e ?22[0-8]');

  const Allergen(this.id, this.title, this.tags, this._words);

  /// Veritabanında saklanan kimlik.
  final String id;
  final String title;
  final List<String> tags;
  final String _words;

  static final Map<Allergen, RegExp> _patterns = <Allergen, RegExp>{
    for (final a in Allergen.values) a: RegExp('\\b(?:${a._words})\\b'),
  };

  static Allergen? fromId(String id) {
    for (final a in Allergen.values) {
      if (a.id == id) return a;
    }
    return null;
  }

  /// Birden çok kelimeli adları tek kelimeye indirir ve adı alerjene benzeyen
  /// ama olmayan malzemeleri (hindistan cevizi, kakao yağı) ayıklar.
  static final List<(RegExp, String)> _rewrites = <(RegExp, String)>[
    (RegExp(r'\b(?:kucuk )?hindistan ?ceviz\w*(?: sut\w*| yag\w*)?'), ' '),
    (RegExp(r'\bmuskat ceviz\w*'), ' '),
    (RegExp(r'\bcoconut(?: milk| cream| butter)?|\bnutmeg'), ' '),
    (RegExp(r'\b(?:cocoa|cacao|shea) butter'), ' '),
    (RegExp(r'\bpeanut butter'), 'peanut'),
    (RegExp(r'\b(soya|badem|findik|kaju|yulaf|pirinc) sut\w*'), r'$1'),
    (RegExp(r'\b(soy|soya|almond|oat|rice|hazelnut) milk'), r'$1'),
    (RegExp(r'\byer fistig?\w*'), 'yerfistigi'),
    (RegExp(r'\b(?:antep|sam) fisti[kg]\w*'), 'antepfistigi'),
    (RegExp(r'\baci bakla\w*'), 'acibakla'),
    (RegExp(r'\bkukurt dioksit\w*'), 'kukurtdioksit'),
    // "Glutensiz", "süt içermez": yalnızca hemen önündeki malzemeyi siler.
    (RegExp(r'\b\w+ (?:icermez|icermemekte\w*|bulunmaz|bulunmamakta\w*)'), ' '),
    (RegExp(r'\b(?:gluten|lactose|milk|dairy|egg|nut|soy) free'), ' '),
  ];

  /// Serbest metinde geçen alerjenler ("içinde yer fıstığı var mı" gibi
  /// sorularda ve içindekiler listesinde).
  static Set<Allergen> findIn(String text) {
    var t = normalizeTurkish(text);
    for (final (pattern, replacement) in _rewrites) {
      t = t.replaceAllMapped(pattern, (m) => replacement == r'$1' ? m[1]! : replacement);
    }
    return <Allergen>{
      for (final e in _patterns.entries)
        if (e.value.hasMatch(t)) e.key,
    };
  }

  /// Kullanıcının söylediği ad: "laktoz", "fıstık", "gluten", "kuruyemiş".
  static Set<Allergen> fromSpeech(String speech) => findIn(speech);
}

enum AllergenPresence { contains, mayContain }

class AllergenHit {
  const AllergenHit(this.allergen, this.presence);
  final Allergen allergen;
  final AllergenPresence presence;

  @override
  bool operator ==(Object other) =>
      other is AllergenHit && other.allergen == allergen && other.presence == presence;

  @override
  int get hashCode => Object.hash(allergen, presence);

  @override
  String toString() => '${allergen.id}:${presence.name}';
}

/// Bir ürünün alerjen bilgisi: etiketler, içindekiler ve ambalaj yazısı birlikte.
///
/// Kayıtlar birbirini tutmayabildiği için (etikette olmayan alerjen içindekiler
/// metninde geçebiliyor) kaynakların hepsi taranır, biri bile bulursa sayılır.
class AllergenAnalysis {
  const AllergenAnalysis({required this.hits, required this.hasEvidence});

  final Set<AllergenHit> hits;

  /// İçindekiler ya da alerjen bilgisi gerçekten okunabildi mi?
  final bool hasEvidence;

  static const AllergenAnalysis none =
      AllergenAnalysis(hits: <AllergenHit>{}, hasEvidence: false);

  static final RegExp _trace = RegExp(
    r'icerebilir|bulunabilir|eser miktar|iz miktar|may contain|traces? of|bulasma',
  );

  /// Sıradan malzeme adları. Hiçbiri geçmiyorsa metin bilinmeyen bir dildedir
  /// ya da bozuk okunmuştur; "alerjen görünmüyor" demeye yetmez.
  static final RegExp _knownIngredient = RegExp(
    r'\b(seker\w*|tuz\w*|su|suyu|un|unu|yag\w*|nisasta\w*|aroma\w*|maya\w*|asit\w*|vitamin\w*|domates\w*|misir\w*|pirinc\w*|et|eti|'
    r'sirke\w*|baharat\w*|kakao\w*|sugar|salt|water|oil|flour|starch|yeast|acid|flavou?rings?|rice|corn|tomato\w*|vinegar|cocoa)\b',
  );

  /// [packHits] aynı paketin önceki karelerinde görülen alerjenlerdir.
  static AllergenAnalysis of({
    Product? product,
    String? ingredientsOnPack,
    Set<AllergenHit> packHits = const <AllergenHit>{},
  }) {
    final contains = <Allergen>{};
    final traces = <Allergen>{};
    for (final h in packHits) {
      (h.presence == AllergenPresence.contains ? contains : traces).add(h.allergen);
    }
    // Yalnızca "eser miktarda" etiketi olan kayıt içindekileri bilmiyor demektir.
    var evidence = product != null && product.allergenTags.isNotEmpty;
    if (product != null) {
      for (final a in Allergen.values) {
        if (a.tags.any(product.allergenTags.contains)) contains.add(a);
        if (a.tags.any(product.traceTags.contains)) traces.add(a);
      }
    }
    for (final text in <String?>[product?.ingredients, ingredientsOnPack]) {
      if (text == null || text.trim().isEmpty) continue;
      if (_knownIngredient.hasMatch(normalizeTurkish(text))) evidence = true;
      for (final segment in text.split(RegExp(r'[.;\n]+'))) {
        final found = Allergen.findIn(segment);
        (_trace.hasMatch(normalizeTurkish(segment)) ? traces : contains).addAll(found);
      }
    }
    return AllergenAnalysis(
      hasEvidence: evidence,
      hits: <AllergenHit>{
        for (final a in contains) AllergenHit(a, AllergenPresence.contains),
        for (final a in traces.difference(contains)) AllergenHit(a, AllergenPresence.mayContain),
      },
    );
  }

  /// Yalnızca kullanıcının profilindekiler.
  Set<AllergenHit> matching(Set<Allergen> profile) =>
      hits.where((h) => profile.contains(h.allergen)).toSet();

  static const String unverified = 'Alerjen bilgisi doğrulanamadı, güvenli kabul etmeyin.';

  /// "Dikkat, alerjen uyarısı! Süt içeriyor. Yumurta içerebilir."
  static String warningSentence(Set<AllergenHit> hits) {
    String join(AllergenPresence p) =>
        hits.where((h) => h.presence == p).map((h) => h.allergen.title).join(', ');
    final contains = join(AllergenPresence.contains);
    final may = join(AllergenPresence.mayContain);
    return <String>[
      'Dikkat, alerjen uyarısı!',
      if (contains.isNotEmpty) '$contains içeriyor.',
      if (may.isNotEmpty) '$may eser miktarda içerebilir.',
    ].join(' ');
  }
}
