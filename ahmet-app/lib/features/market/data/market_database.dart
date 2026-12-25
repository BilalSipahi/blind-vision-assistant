import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../domain/allergen.dart';
import '../domain/price_label.dart';
import '../domain/product.dart';
import '../domain/shopping.dart';

/// Market modunun telefondaki SQLite veritabanı.
///
/// Açık veri (Open Food Facts, ODbL lisansı) ile kullanıcının kendi ürünleri
/// bilerek ayrı tablolardadır; biri ötekine kopyalanmaz.
class MarketDatabase {
  MarketDatabase({this._factory, this._path});

  static const String fileName = 'market.db';
  static const int schemaVersion = 1;

  final DatabaseFactory? _factory;
  final String? _path;
  Future<Database>? _opening;

  static const List<String> schema = <String>[
    '''
CREATE TABLE catalog_cache (
  barcode TEXT PRIMARY KEY,
  source TEXT NOT NULL,
  name TEXT, brand TEXT, quantity TEXT, ingredients TEXT,
  allergen_tags TEXT NOT NULL DEFAULT '[]',
  trace_tags TEXT NOT NULL DEFAULT '[]',
  fetched_at INTEGER NOT NULL
)''',
    '''
CREATE TABLE own_products (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  barcode TEXT UNIQUE,
  name TEXT NOT NULL,
  brand TEXT, quantity TEXT, ingredients TEXT,
  created_at INTEGER NOT NULL
)''',
    'CREATE TABLE allergen_profile (allergen TEXT PRIMARY KEY)',
    '''
CREATE TABLE shopping_list (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  name TEXT NOT NULL,
  bought INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL
)''',
    '''
CREATE TABLE cart (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  name TEXT NOT NULL,
  barcode TEXT,
  quantity INTEGER NOT NULL DEFAULT 1,
  unit_price_kurus INTEGER,
  created_at INTEGER NOT NULL
)''',
    'CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
  ];

  Future<Database> get _db => _opening ??= _open().onError((Object e, StackTrace st) {
        _opening = null; // sonraki istekte yeniden denensin
        Error.throwWithStackTrace(e, st);
      });

  Future<Database> _open() async {
    final factory = _factory ?? databaseFactory;
    return factory.openDatabase(
      _path ?? '${await factory.getDatabasesPath()}/$fileName',
      options: OpenDatabaseOptions(
        version: schemaVersion,
        onCreate: (db, _) async {
          final batch = db.batch();
          schema.forEach(batch.execute);
          await batch.commit(noResult: true);
        },
      ),
    );
  }

  static int get _now => DateTime.now().millisecondsSinceEpoch;

  // --- Ürünler ---------------------------------------------------------------

  Future<Product?> ownProduct(String barcode) async {
    final rows = await (await _db).query('own_products', where: 'barcode = ?', whereArgs: <Object>[barcode], limit: 1);
    if (rows.isEmpty) return null;
    final r = rows.first;
    return Product(
      source: ProductSource.ownProduct,
      barcode: r['barcode'] as String?,
      name: r['name'] as String?,
      brand: r['brand'] as String?,
      quantity: r['quantity'] as String?,
      ingredients: r['ingredients'] as String?,
      fetchedAt: DateTime.fromMillisecondsSinceEpoch(r['created_at'] as int),
    );
  }

  /// Aynı barkod yeniden kaydedilirse eskisinin yerine geçer.
  Future<void> saveOwnProduct(Product product) async {
    await (await _db).insert(
      'own_products',
      <String, Object?>{
        'barcode': product.barcode,
        'name': product.name,
        'brand': product.brand,
        'quantity': product.quantity,
        'ingredients': product.ingredients,
        'created_at': _now,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<Product?> cachedProduct(String barcode) async {
    final rows = await (await _db).query('catalog_cache', where: 'barcode = ?', whereArgs: <Object>[barcode], limit: 1);
    if (rows.isEmpty) return null;
    final r = rows.first;
    Set<String> tags(String column) => (jsonDecode(r[column] as String) as List<Object?>).whereType<String>().toSet();
    return Product(
      source: ProductSource.fromId(r['source'] as String?),
      barcode: barcode,
      name: r['name'] as String?,
      brand: r['brand'] as String?,
      quantity: r['quantity'] as String?,
      ingredients: r['ingredients'] as String?,
      allergenTags: tags('allergen_tags'),
      traceTags: tags('trace_tags'),
      fetchedAt: DateTime.fromMillisecondsSinceEpoch(r['fetched_at'] as int),
    );
  }

  Future<void> cacheProduct(Product product) async {
    assert(product.source != ProductSource.ownProduct, 'Kendi ürünler ayrı tabloda tutulur');
    await (await _db).insert(
      'catalog_cache',
      <String, Object?>{
        'barcode': product.barcode,
        'source': product.source.id,
        'name': product.name,
        'brand': product.brand,
        'quantity': product.quantity,
        'ingredients': product.ingredients,
        'allergen_tags': jsonEncode(product.allergenTags.toList()),
        'trace_tags': jsonEncode(product.traceTags.toList()),
        'fetched_at': (product.fetchedAt ?? DateTime.now()).millisecondsSinceEpoch,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  // --- Alerji profili --------------------------------------------------------

  Future<Set<Allergen>> allergenProfile() async {
    final rows = await (await _db).query('allergen_profile');
    return <Allergen>{for (final r in rows) ?Allergen.fromId(r['allergen'] as String)};
  }

  Future<void> setAllergen(Allergen allergen, {required bool enabled}) async {
    final db = await _db;
    if (enabled) {
      await db.insert('allergen_profile', <String, Object?>{'allergen': allergen.id}, conflictAlgorithm: ConflictAlgorithm.ignore);
    } else {
      await db.delete('allergen_profile', where: 'allergen = ?', whereArgs: <Object>[allergen.id]);
    }
  }

  // --- Alışveriş listesi -----------------------------------------------------

  Future<List<ShoppingItem>> shoppingList() async => <ShoppingItem>[
        for (final r in await (await _db).query('shopping_list', orderBy: 'id'))
          ShoppingItem(id: r['id'] as int, name: r['name'] as String, bought: r['bought'] == 1),
      ];

  Future<void> addToList(String name, {bool bought = false}) async => (await _db)
      .insert('shopping_list', <String, Object?>{'name': name, 'bought': bought ? 1 : 0, 'created_at': _now});

  Future<void> setBought(int id, {required bool bought}) async => (await _db)
      .update('shopping_list', <String, Object?>{'bought': bought ? 1 : 0}, where: 'id = ?', whereArgs: <Object>[id]);

  Future<void> removeFromList(int id) async => (await _db).delete('shopping_list', where: 'id = ?', whereArgs: <Object>[id]);

  // --- Sepet -----------------------------------------------------------------

  Future<List<CartItem>> cart() async => <CartItem>[
        for (final r in await (await _db).query('cart', orderBy: 'id'))
          CartItem(
            id: r['id'] as int,
            name: r['name'] as String,
            barcode: r['barcode'] as String?,
            quantity: r['quantity'] as int,
            unitPrice: r['unit_price_kurus'] == null ? null : Money(r['unit_price_kurus'] as int),
          ),
      ];

  Future<int> addToCart({required String name, String? barcode, int quantity = 1, Money? unitPrice}) async =>
      (await _db).insert('cart', <String, Object?>{
        'name': name,
        'barcode': barcode,
        'quantity': quantity,
        'unit_price_kurus': unitPrice?.kurus,
        'created_at': _now,
      });

  Future<void> updateCart(int id, {int? quantity, Money? unitPrice}) async => (await _db).update(
        'cart',
        <String, Object?>{'quantity': ?quantity, 'unit_price_kurus': ?unitPrice?.kurus},
        where: 'id = ?',
        whereArgs: <Object>[id],
      );

  Future<void> removeFromCart(int id) async => (await _db).delete('cart', where: 'id = ?', whereArgs: <Object>[id]);

  // --- Ayarlar ---------------------------------------------------------------

  Future<String?> setting(String key) async {
    final rows = await (await _db).query('settings', where: 'key = ?', whereArgs: <Object>[key], limit: 1);
    return rows.isEmpty ? null : rows.first['value'] as String;
  }

  Future<void> setSetting(String key, String? value) async {
    final db = await _db;
    if (value == null || value.isEmpty) {
      await db.delete('settings', where: 'key = ?', whereArgs: <Object>[key]);
    } else {
      await db.insert('settings', <String, Object?>{'key': key, 'value': value}, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  Future<void> close() async {
    final opening = _opening;
    _opening = null;
    if (opening != null) await (await opening).close();
  }
}
