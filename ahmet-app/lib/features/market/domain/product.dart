/// Ürün bilgisinin geldiği yer.
enum ProductSource {
  /// Kullanıcının kendi kaydettiği ürün (açık veriyle karışmaz).
  ownProduct('own', 'kendi kaydınız'),
  openFoodFacts('off', 'Open Food Facts'),
  openBeautyFacts('obf', 'Open Beauty Facts'),

  /// Ayarlardan verilen ek katalog adresi.
  customCatalog('custom', 'ek katalog');

  const ProductSource(this.id, this.spokenName);
  final String id;
  final String spokenName;

  static ProductSource fromId(String? id) => ProductSource.values
      .firstWhere((s) => s.id == id, orElse: () => ProductSource.customCatalog);
}

/// Tanıma katmanı (deneme kaydındaki `tanima_katmani`).
enum RecognitionLayer {
  localCache('local_cache', 'telefondaki kayıt'),
  openFoodFacts('open_food_facts', 'açık ürün veritabanı'),
  onDeviceOcr('on_device_ocr', 'ambalaj yazısı'),
  localVlm('local_vlm', 'yerel akıllı tarama');

  const RecognitionLayer(this.logName, this.spokenName);
  final String logName;
  final String spokenName;
}

/// Bir ürünün bilinen bilgileri. Boş alan "bilinmiyor" demektir; hiçbir alan
/// tahminle doldurulmaz.
class Product {
  const Product({
    required this.source,
    this.barcode,
    this.name,
    this.brand,
    this.quantity,
    this.ingredients,
    this.allergenTags = const <String>{},
    this.traceTags = const <String>{},
    this.fetchedAt,
  });

  final ProductSource source;
  final String? barcode;
  final String? name;
  final String? brand;

  /// "500 g", "1 L".
  final String? quantity;
  final String? ingredients;

  /// Open Food Facts etiketleri (`en:milk`).
  final Set<String> allergenTags;
  final Set<String> traceTags;
  final DateTime? fetchedAt;

  /// Marka → ad → miktar; ad markayla başlıyorsa marka iki kez söylenmez.
  String get spokenTitle {
    final n = name?.trim() ?? '';
    final b = brand?.split(',').first.trim() ?? '';
    final q = quantity?.trim() ?? '';
    final parts = <String>[
      if (b.isNotEmpty && !_fold(n).contains(_fold(b))) b,
      if (n.isNotEmpty) n,
      if (q.isNotEmpty && !_fold(n).replaceAll(' ', '').contains(_fold(q).replaceAll(' ', ''))) speakQuantity(q),
    ];
    return parts.isEmpty ? 'Adı kayıtlı olmayan ürün' : parts.join(' ');
  }

  /// Sepette ve listede görünen kısa ad.
  String get shortName {
    final n = name?.trim() ?? '';
    return n.isNotEmpty ? n : (brand?.split(',').first.trim() ?? 'Ürün');
  }

  bool get isNamed => (name?.trim().isNotEmpty ?? false) || (brand?.trim().isNotEmpty ?? false);

  static String _fold(String s) => s.replaceAll('İ', 'i').replaceAll('I', 'ı').toLowerCase();

  static final RegExp _unit = RegExp(
    r'(\d+(?:[.,]\d+)?)\s*(kg|gr?|gram|ml|cl|lt?|litre)(?![a-zçğıöşü])',
    caseSensitive: false,
  );

  /// "36 g" → "36 gram" (konuşma motoru kısaltmayı harf harf okumasın).
  static String speakQuantity(String quantity) => quantity.replaceAllMapped(_unit, (m) {
        final unit = switch (m[2]!.toLowerCase()) {
          'kg' => 'kilogram',
          'g' || 'gr' || 'gram' => 'gram',
          'ml' => 'mililitre',
          'cl' => 'santilitre',
          _ => 'litre',
        };
        return '${m[1]} $unit';
      });
}
