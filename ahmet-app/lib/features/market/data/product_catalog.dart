import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../domain/product.dart';

enum CatalogStatus { found, notFound, offline }

class CatalogResult {
  const CatalogResult._(this.status, this.product);
  const CatalogResult.notFound() : this._(CatalogStatus.notFound, null);

  /// İnternet yok, süre doldu ya da sunucu cevap vermiyor.
  const CatalogResult.offline() : this._(CatalogStatus.offline, null);
  const CatalogResult.found(Product product) : this._(CatalogStatus.found, product);

  final CatalogStatus status;
  final Product? product;
}

/// Barkoddan ürün bilgisi veren çevrimiçi kaynak. Hata fırlatmaz.
abstract interface class ProductCatalog {
  ProductSource get source;
  Future<CatalogResult> lookup(String barcode);
}

/// Open Food Facts / Open Beauty Facts (aynı API) ve aynı biçimde cevap veren
/// ek katalog. Sunucuya yalnızca barkod ile uygulama adı/sürümü gider.
class OpenFactsCatalog implements ProductCatalog {
  OpenFactsCatalog({
    required this.source,
    required this._uriFor,
    required this._client,
    this.timeout = const Duration(seconds: 4),
  });

  factory OpenFactsCatalog.food(http.Client client) => OpenFactsCatalog(
        source: ProductSource.openFoodFacts,
        client: client,
        uriFor: (code) => _openFacts('world.openfoodfacts.org', code),
      );

  factory OpenFactsCatalog.beauty(http.Client client) => OpenFactsCatalog(
        source: ProductSource.openBeautyFacts,
        client: client,
        uriFor: (code) => _openFacts('world.openbeautyfacts.org', code),
      );

  /// Ayarlardan verilen adres: `https://ornek.com/urun/{barcode}`.
  /// Adres geçersizse `null`.
  static OpenFactsCatalog? custom(String template, http.Client client) {
    if (!isValidTemplate(template)) return null;
    return OpenFactsCatalog(
      source: ProductSource.customCatalog,
      client: client,
      uriFor: (code) => Uri.parse(template.trim().replaceAll('{barcode}', code)),
    );
  }

  static bool isValidTemplate(String template) {
    final uri = Uri.tryParse(template.trim().replaceAll('{barcode}', '8690504158912'));
    return template.contains('{barcode}') &&
        uri != null &&
        (uri.isScheme('https') || uri.isScheme('http')) &&
        uri.host.isNotEmpty;
  }

  static const String userAgent = 'BlindVision/1.0';
  static const String _fields =
      'code,product_name,product_name_tr,brands,quantity,ingredients_text,ingredients_text_tr,allergens_tags,traces_tags';

  static Uri _openFacts(String host, String code) =>
      Uri.https(host, '/api/v2/product/$code', <String, String>{'fields': _fields});

  @override
  final ProductSource source;
  final Uri Function(String barcode) _uriFor;
  final http.Client _client;
  final Duration timeout;

  @override
  Future<CatalogResult> lookup(String barcode) async {
    try {
      final res = await _client.get(_uriFor(barcode), headers: const <String, String>{'User-Agent': userAgent}).timeout(timeout);
      if (res.statusCode == 404) return const CatalogResult.notFound();
      if (res.statusCode != 200) return const CatalogResult.offline();
      final product = parse(utf8.decode(res.bodyBytes, allowMalformed: true), barcode, source);
      return product == null ? const CatalogResult.notFound() : CatalogResult.found(product);
    } catch (_) {
      return const CatalogResult.offline();
    }
  }

  /// Adı da markası da olmayan kayıt "bulunamadı" sayılır. Cevaptaki barkod
  /// sorulandan farklıysa kayıt kullanılmaz.
  static Product? parse(String body, String barcode, ProductSource source) {
    Object? json;
    try {
      json = jsonDecode(body);
    } on FormatException {
      return null;
    }
    if (json is! Map) return null;
    final Map<Object?, Object?> data = json['product'] is Map ? json['product'] as Map : json;
    final code = '${data['code'] ?? json['code'] ?? barcode}';
    if (_trimZeros(code) != _trimZeros(barcode)) return null;

    String? text(List<String> keys) {
      for (final k in keys) {
        final v = data[k];
        if (v is String && v.trim().isNotEmpty) return v.replaceAll(RegExp(r'\s+'), ' ').trim();
      }
      return null;
    }

    Set<String> tags(String key) => data[key] is List ? (data[key] as List).whereType<String>().toSet() : const <String>{};

    final product = Product(
      source: source,
      barcode: barcode,
      name: text(const <String>['product_name_tr', 'product_name', 'name']),
      brand: text(const <String>['brands', 'brand']),
      quantity: text(const <String>['quantity']),
      ingredients: text(const <String>['ingredients_text_tr', 'ingredients_text', 'ingredients']),
      allergenTags: tags('allergens_tags'),
      traceTags: tags('traces_tags'),
      fetchedAt: DateTime.now(),
    );
    return product.isNamed ? product : null;
  }

  static String _trimZeros(String s) => s.replaceFirst(RegExp(r'^0+'), '');
}
