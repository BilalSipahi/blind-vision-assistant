import '../data/market_database.dart';
import '../data/product_catalog.dart';
import '../../../services/logging/app_logger.dart';
import '../domain/barcode.dart';
import '../domain/product.dart';

enum ProductLookupStatus {
  found,

  /// Kayıtların hiçbirinde yok.
  notFound,

  /// Telefonda yok, internetteki kataloglara da ulaşılamadı.
  offline,

  /// Mağazanın kendi barkodu (tartılı ürün); internette aranmaz.
  storeInternal,
}

class ProductLookup {
  const ProductLookup(this.status, {this.product, this.layer});
  final ProductLookupStatus status;
  final Product? product;
  final RecognitionLayer? layer;
}

/// Barkoddan ürün tanıma. Market modunun geri kalanı yalnızca bunu görür.
abstract interface class ProductRecognizer {
  Future<ProductLookup> recognize(ProductBarcode barcode);
}

/// Katman 1: kendi ürünler → telefondaki kayıt → açık veri / ek katalog.
///
/// Bulunan açık veri kaydı telefonda saklanır; ikinci okutmada internet
/// gerekmez. Eski kayıt, internet varsa yenilenir, yoksa yine kullanılır.
class LayeredProductRecognizer implements ProductRecognizer {
  LayeredProductRecognizer({
    required this._database,
    required this._catalogs,
    this.maxCacheAge = const Duration(days: 30),
    this.retryAfter = const Duration(minutes: 5),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final MarketDatabase _database;
  final Future<List<ProductCatalog>> Function() _catalogs;

  /// Bileşenler değişebilir; bundan eski kayıt yeniden sorulur.
  final Duration maxCacheAge;

  /// "Bulunamadı" cevabı bu süre boyunca yeniden sorulmaz (sunucu sınırı).
  final Duration retryAfter;
  final DateTime Function() _clock;
  final Map<String, DateTime> _notFoundAt = <String, DateTime>{};

  @override
  Future<ProductLookup> recognize(ProductBarcode barcode) async {
    final code = barcode.value;
    final own = await _local(() => _database.ownProduct(code));
    final cached = await _local(() => _database.cachedProduct(code));
    if (own != null) return _hit(_withKnownAllergens(own, cached), RecognitionLayer.localCache);

    final now = _clock();
    final fetchedAt = cached?.fetchedAt;
    if (cached != null && fetchedAt != null && now.difference(fetchedAt) < maxCacheAge) {
      return _hit(cached, RecognitionLayer.localCache);
    }
    if (barcode.isStoreInternal) return const ProductLookup(ProductLookupStatus.storeInternal);

    final missedAt = _notFoundAt[code];
    if (missedAt != null && now.difference(missedAt) < retryAfter) {
      return const ProductLookup(ProductLookupStatus.notFound);
    }

    var offline = false;
    for (final catalog in await _catalogs()) {
      final result = await catalog.lookup(code);
      final product = result.product;
      if (product != null) {
        _notFoundAt.remove(code);
        await _local(() => _database.cacheProduct(product));
        return _hit(product, RecognitionLayer.openFoodFacts);
      }
      if (result.status == CatalogStatus.offline) {
        offline = true;
        // İnternet yoksa kullanıcıyı ikinci bir süre dolana kadar bekletme.
        if (catalog.source != ProductSource.customCatalog) break;
      }
    }
    if (cached != null) return _hit(cached, RecognitionLayer.localCache);
    if (offline) return const ProductLookup(ProductLookupStatus.offline);
    _notFoundAt[code] = now;
    return const ProductLookup(ProductLookupStatus.notFound);
  }

  /// Kullanıcı ürüne kendi adını verdiyse alerjen bilgisi kaybolmasın: açık
  /// veri kaydı yalnızca bellekte eklenir, kendi tablosuna yazılmaz.
  static Product _withKnownAllergens(Product own, Product? cached) => cached == null
      ? own
      : Product(
          source: own.source,
          barcode: own.barcode,
          name: own.name,
          brand: own.brand ?? cached.brand,
          quantity: own.quantity ?? cached.quantity,
          ingredients: own.ingredients ?? cached.ingredients,
          allergenTags: cached.allergenTags,
          traceTags: cached.traceTags,
          fetchedAt: own.fetchedAt,
        );

  static ProductLookup _hit(Product p, RecognitionLayer layer) =>
      ProductLookup(ProductLookupStatus.found, product: p, layer: layer);

  /// Veritabanı açılamazsa (disk dolu vb.) tanıma yine internetle sürer.
  Future<T?> _local<T>(Future<T> Function() action) async {
    try {
      return await action();
    } catch (e, st) {
      log.warning('Market', 'Ürün veritabanı kullanılamadı', e, st);
      return null;
    }
  }
}
