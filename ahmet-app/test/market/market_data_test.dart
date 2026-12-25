import 'dart:convert';
import 'dart:io';

import 'package:blindvision/features/lost_item/data/openai_compatible_vlm_detector.dart';
import 'package:blindvision/features/lost_item/data/vlm_config.dart';
import 'package:blindvision/features/market/application/product_recognizer.dart';
import 'package:blindvision/features/market/data/market_database.dart';
import 'package:blindvision/features/market/data/market_quality_analyzer.dart';
import 'package:blindvision/features/market/data/market_vlm.dart';
import 'package:blindvision/features/market/data/product_catalog.dart';
import 'package:blindvision/features/market/domain/allergen.dart';
import 'package:blindvision/features/market/domain/barcode.dart';
import 'package:blindvision/features/market/domain/market_quality.dart';
import 'package:blindvision/features/market/domain/packaging_text.dart';
import 'package:blindvision/features/market/domain/price_label.dart';
import 'package:blindvision/features/market/domain/product.dart';
import 'package:blindvision/features/market/evaluation/market_trial_controller.dart';
import 'package:blindvision/features/market/evaluation/market_trial_log.dart';
import 'package:blindvision/features/market/evaluation/ocr_sample_store.dart';
import 'package:blindvision/services/vision/frame_source.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const String _code = '8690504158912';
final ProductBarcode _barcode = ProductBarcode.tryParse(_code)!;

String _offBody({String code = _code, String name = 'Çikolatalı Gofret'}) => jsonEncode(<String, Object?>{
      'code': code,
      'status': 1,
      'product': <String, Object?>{
        'code': code,
        'product_name': name,
        'product_name_tr': '',
        'brands': 'Ülker',
        'quantity': '36 g',
        'ingredients_text_tr': 'Şeker, buğday unu, süt tozu',
        'allergens_tags': <String>['en:gluten', 'en:milk'],
        'traces_tags': <String>[],
      },
    });

http.Response _json(String body, [int status = 200]) => http.Response.bytes(utf8.encode(body), status);

img.Image _textured(int base) {
  final im = img.Image(width: 160, height: 160);
  for (final p in im) {
    final v = base + ((p.x ~/ 4 + p.y ~/ 4).isEven ? 40 : -40);
    p.setRgb(v, v, v);
  }
  return im;
}

class _Reader implements PackagingTextReader {
  const _Reader();
  @override
  String get engineName => 'sahte';
  @override
  Future<PackagingText?> readFrame(VisionFrame frame) async => null;
  @override
  Future<PackagingText?> readImageFile(String path) async =>
      const PackagingText(lines: <PackagingLine>[PackagingLine('5" boru')]);
}

void main() {
  setUpAll(sqfliteFfiInit);

  late MarketDatabase db;
  setUp(() => db = MarketDatabase(factory: databaseFactoryFfiNoIsolate, path: inMemoryDatabasePath));
  tearDown(() => db.close());

  group('Veritabanı', () {
    test('açık veri ve kendi ürünler ayrı tablolarda durur', () async {
      final off = OpenFactsCatalog.parse(_offBody(), _code, ProductSource.openFoodFacts)!;
      await db.cacheProduct(off);
      expect(await db.ownProduct(_code), isNull);
      final cached = (await db.cachedProduct(_code))!;
      expect(cached.name, 'Çikolatalı Gofret');
      expect(cached.allergenTags, <String>{'en:gluten', 'en:milk'});
      expect(cached.source, ProductSource.openFoodFacts);

      await db.saveOwnProduct(const Product(source: ProductSource.ownProduct, barcode: _code, name: 'Gofretim'));
      await db.saveOwnProduct(const Product(source: ProductSource.ownProduct, barcode: _code, name: 'Gofret'));
      expect((await db.ownProduct(_code))!.name, 'Gofret');
      expect((await db.cachedProduct(_code))!.name, 'Çikolatalı Gofret');
    });

    test('profil, liste, sepet ve ayar kalıcıdır', () async {
      await db.setAllergen(Allergen.milk, enabled: true);
      await db.setAllergen(Allergen.milk, enabled: true);
      await db.setAllergen(Allergen.nuts, enabled: true);
      await db.setAllergen(Allergen.nuts, enabled: false);
      expect(await db.allergenProfile(), <Allergen>{Allergen.milk});

      final id = await db.addToCart(name: 'Süt', unitPrice: const Money(3250));
      await db.updateCart(id, quantity: 3);
      final item = (await db.cart()).single;
      expect((item.quantity, item.unitPrice, item.total), (3, const Money(3250), const Money(9750)));

      await db.setSetting('k', 'v');
      expect(await db.setting('k'), 'v');
      await db.setSetting('k', '');
      expect(await db.setting('k'), isNull);
    });
  });

  group('Ürün katalogları', () {
    test('istekte yalnızca barkod, alan listesi ve genel uygulama adı gider', () async {
      late http.BaseRequest seen;
      final catalog = OpenFactsCatalog.food(MockClient((r) async {
        seen = r;
        return _json(_offBody());
      }));
      final result = await catalog.lookup(_code);
      expect(result.product!.spokenTitle, 'Ülker Çikolatalı Gofret 36 gram');
      expect(seen.url.host, 'world.openfoodfacts.org');
      expect(seen.url.path, '/api/v2/product/$_code');
      expect(seen.url.queryParameters.keys, <String>['fields']);
      expect(seen.headers['User-Agent'], 'BlindVision/1.0');
    });

    test('bulunamadı, çevrimdışı, bozuk ve başka barkodlu cevap', () async {
      Future<CatalogStatus> status(MockClient c) async => (await OpenFactsCatalog.food(c).lookup(_code)).status;
      expect(await status(MockClient((_) async => _json('{"status":0}', 404))), CatalogStatus.notFound);
      expect(await status(MockClient((_) async => _json('', 503))), CatalogStatus.offline);
      expect(await status(MockClient((_) async => throw const SocketException('yok'))), CatalogStatus.offline);
      expect(await status(MockClient((_) async => _json('<html>'))), CatalogStatus.notFound);
      expect(await status(MockClient((_) async => _json(_offBody(code: '5449000000996')))), CatalogStatus.notFound);
    });

    test('ek katalog adresi denetlenir', () {
      final c = MockClient((_) async => _json('{}'));
      expect(OpenFactsCatalog.custom('https://ornek.com/u/{barcode}', c), isNotNull);
      expect(OpenFactsCatalog.custom('https://ornek.com/u/', c), isNull);
      expect(OpenFactsCatalog.custom('ftp://ornek.com/{barcode}', c), isNull);
      expect(OpenFactsCatalog.custom('{barcode}', c), isNull);
      // Düz (Open Food Facts sarmalı olmayan) cevap da okunur.
      final p = OpenFactsCatalog.parse('{"name":"Köy Peyniri","brand":"Yerel"}', _code, ProductSource.customCatalog)!;
      expect(p.spokenTitle, 'Yerel Köy Peyniri');
    });
  });

  group('Katmanlı tanıma', () {
    late int calls;
    late http.Response Function(http.Request) respond;
    var now = DateTime(2026, 12, 26, 10);

    LayeredProductRecognizer build() {
      final client = MockClient((r) async {
        calls++;
        return respond(r);
      });
      return LayeredProductRecognizer(
        database: db,
        catalogs: () async => <ProductCatalog>[OpenFactsCatalog.food(client), OpenFactsCatalog.beauty(client)],
        clock: () => now,
      );
    }

    setUp(() {
      calls = 0;
      now = DateTime.now();
      respond = (_) => _json(_offBody());
    });

    test('internetten bulunan ürün saklanır, ikinci okutmada internet gerekmez', () async {
      final r = build();
      final first = await r.recognize(_barcode);
      expect((first.status, first.layer), (ProductLookupStatus.found, RecognitionLayer.openFoodFacts));
      respond = (_) => throw const SocketException('yok');
      final second = await r.recognize(_barcode);
      expect((second.status, second.layer), (ProductLookupStatus.found, RecognitionLayer.localCache));
      expect(calls, 1);

      // Eskiyen kayıt yenilenmek istenir; internet yoksa yine kullanılır.
      now = now.add(const Duration(days: 40));
      expect((await r.recognize(_barcode)).layer, RecognitionLayer.localCache);
      expect(calls, 2);
    });

    test('bulunamayan barkod iki katalogda aranır, hemen yeniden sorulmaz', () async {
      respond = (_) => _json('{"status":0}', 404);
      final r = build();
      expect((await r.recognize(_barcode)).status, ProductLookupStatus.notFound);
      expect((await r.recognize(_barcode)).status, ProductLookupStatus.notFound);
      expect(calls, 2);
    });

    test('internet yoksa ikinci katalog beklenmez ve sonradan yeniden denenir', () async {
      respond = (_) => throw const SocketException('yok');
      final r = build();
      expect((await r.recognize(_barcode)).status, ProductLookupStatus.offline);
      expect(calls, 1);
      respond = (_) => _json(_offBody());
      expect((await r.recognize(_barcode)).status, ProductLookupStatus.found);
    });

    test('mağaza barkodu internete sorulmaz', () async {
      final r = build();
      expect((await r.recognize(ProductBarcode.tryParse('2000000000008')!)).status, ProductLookupStatus.storeInternal);
      expect(calls, 0);
    });

    test('kendi adı verilen ürün, bilinen alerjenlerini kaybetmez', () async {
      final r = build();
      await r.recognize(_barcode);
      await db.saveOwnProduct(const Product(source: ProductSource.ownProduct, barcode: _code, name: 'Çocuğun gofreti'));
      final p = (await r.recognize(_barcode)).product!;
      expect((p.source, p.name), (ProductSource.ownProduct, 'Çocuğun gofreti'));
      expect(p.allergenTags, contains('en:milk'));
      expect((await db.ownProduct(_code))!.allergenTags, isEmpty);
    });

    test('veritabanı bozuksa tanıma internetle sürer', () async {
      final broken = MarketDatabase(factory: databaseFactoryFfiNoIsolate, path: 'Z:/olmayan/klasor/market.db');
      final r = LayeredProductRecognizer(
        database: broken,
        catalogs: () async => <ProductCatalog>[OpenFactsCatalog.food(MockClient((_) async => _json(_offBody())))],
      );
      expect((await r.recognize(_barcode)).status, ProductLookupStatus.found);
    });
  });

  group('Yerel VLM doğrulayıcısı', () {
    const pack = PackagingText(lines: <PackagingLine>[PackagingLine('Çilek aromalı'), PackagingLine('Kaynar suda 8 dakika pişirin')]);
    MarketVlmAnswer check(Object json, {PackagingText? text = pack}) =>
        LocalMarketVlm.validate(json is String ? json : jsonEncode(json), packText: text);

    test('yazıyla desteklenen cevap doğrulanır', () {
      final a = check(<String, Object>{'readable': true, 'answer': 'Pişirme süresi 8 dakika.', 'quote': 'Kaynar suda 8 dakika pişirin'});
      expect((a.status, a.verified), (MarketVlmStatus.answered, true));
      final b = check(<String, Object>{'readable': true, 'answer': 'Muz aromalı.', 'quote': 'Muz aromalı'});
      expect((b.status, b.verified), (MarketVlmStatus.answered, false));
    });

    test('okunmayan sayı, okunamadı ve bozuk cevap reddedilir', () {
      expect(check(<String, Object>{'readable': true, 'answer': '12 dakika.', 'quote': ''}).status, MarketVlmStatus.unreadable);
      expect(
        check(<String, Object>{'readable': true, 'answer': 'SKT 15.08.2027', 'quote': ''}, text: null).status,
        MarketVlmStatus.unreadable,
      );
      final glare = check(<String, Object>{'readable': false, 'answer': '', 'problem': 'glare'});
      expect((glare.status, glare.issue), (MarketVlmStatus.unreadable, MarketQualityIssue.glare));
      expect(check('Bence süt var').status, MarketVlmStatus.unreadable);
    });

    test('"içermiyor" ve "güvenli" iddiası hiç aktarılmaz', () {
      for (final s in <String>['Süt içermiyor.', 'Gluten içermez.', 'Sizin için güvenli.', 'İçinde yok.']) {
        expect(check(<String, Object>{'readable': true, 'answer': s, 'quote': ''}).status, MarketVlmStatus.unreadable, reason: s);
      }
    });

    test('kayıp eşya istemcisiyle aynı sunucuya sorar; hata uygulamayı durdurmaz', () async {
      Map<String, dynamic>? body;
      final detector = OpenAiCompatibleVlmDetector(
        config: const VlmConfig(baseUrl: 'http://192.168.1.20:11434', model: 'qwen'),
        client: MockClient((r) async {
          body = jsonDecode(r.body) as Map<String, dynamic>;
          return _json(jsonEncode(<String, Object>{
            'choices': <Object>[
              <String, Object>{
                'message': <String, Object>{
                  'content': '{"readable":true,"answer":"Çilek aromalı.","quote":"Çilek aromalı","problem":"none"}',
                },
              },
            ],
          }));
        }),
        imageLoader: (_, _) async => _textured(120),
      );
      final frame = VisionFrame.jpeg(bytes: img.encodeJpg(_textured(120)));
      final a = await LocalMarketVlm(detector).ask('Aroması ne?', frame, packText: pack);
      expect((a.answer, a.verified), ('Çilek aromalı.', true));
      expect(jsonEncode(body), contains('Aroması ne?'));

      final off = OpenAiCompatibleVlmDetector(
        config: const VlmConfig(baseUrl: 'http://192.168.1.20:11434', model: 'qwen'),
        client: MockClient((_) async => throw const SocketException('yok')),
        imageLoader: (_, _) async => _textured(120),
      );
      final vlm = LocalMarketVlm(off);
      expect((await vlm.ask('x', frame)).status, MarketVlmStatus.unavailable);
      expect((await vlm.ask('x', frame)).status, MarketVlmStatus.unavailable);
      expect(vlm.isAvailable, isFalse);
      expect(LocalMarketVlm(OpenAiCompatibleVlmDetector(config: const VlmConfig(baseUrl: '', model: ''))).isAvailable, isFalse);
    });
  });

  group('Kalite kapısı', () {
    const analyzer = MarketQualityAnalyzer();

    test('temiz, karanlık, bulanık ve parlayan kare ayırt edilir', () {
      expect(analyzer.analyze(_textured(130)).issue, isNull);
      expect(analyzer.analyze(img.Image(width: 160, height: 160)..clear(img.ColorRgb8(130, 130, 130))).issue, MarketQualityIssue.blurry);
      final dark = img.Image(width: 160, height: 160);
      for (final p in dark) {
        final v = (p.x + p.y).isEven ? 40 : 12;
        p.setRgb(v, v, v);
      }
      expect(analyzer.analyze(dark).issue, MarketQualityIssue.dark);
      final glare = _textured(130);
      img.fillRect(glare, x1: 40, y1: 0, x2: 110, y2: 40, color: img.ColorRgb8(255, 255, 255));
      final r = analyzer.analyze(glare);
      expect((r.issue, r.glareZone), (MarketQualityIssue.glare, GlareZone.top));
      expect(
        RetakeGuidance.of('Son kullanma tarihi', r),
        'Son kullanma tarihi parlama nedeniyle net değil. Paketin üst kısmını hafifçe geriye eğin.',
      );
    });

    test('beyaz ama patlamamış ambalaj parlama sayılmaz', () => expect(analyzer.analyze(_textured(205)).issue, isNull));

    test('kenara dayanan yazı kadraj dışı sayılır', () {
      PackagingLine at(double l, double r) => PackagingLine('yazı', left: l, right: r, top: .1, bottom: .2);
      expect(MarketQualityAnalyzer.isCropped(PackagingText(lines: <PackagingLine>[at(0, .5), at(0, .4), at(.1, .5)])), isTrue);
      expect(MarketQualityAnalyzer.isCropped(PackagingText(lines: <PackagingLine>[at(.1, .5), at(.2, .4), at(.1, .5)])), isFalse);
    });
  });

  test('karşılaştırma örneği: fotoğraf saklanır, okunan metin tabloya eklenir', () async {
    final dir = await Directory.systemTemp.createTemp('ocr_sample');
    addTearDown(() => dir.delete(recursive: true));
    final photo = await File('${dir.path}/cekim.jpg').writeAsBytes(<int>[1, 2, 3]);
    final store = OcrSampleStore(directory: () async => dir);
    expect(await store.add(photo.path, const _Reader(), PackagingType.tin), 1);
    expect(await store.add(photo.path, const _Reader(), PackagingType.tin), 2);
    final folder = await store.folder();
    expect(await File('${folder.path}/0002.jpg').readAsBytes(), <int>[1, 2, 3]);
    final lines = await File('${folder.path}/ornekler.csv').readAsLines();
    expect(lines, hasLength(3));
    expect(lines.first, endsWith(OcrSampleStore.header.join(',')));
    expect(lines.last, matches(r'^"0002\.jpg","teneke","sahte","\d+","5"" boru","","",""$'));
  });

  group('Deneme kaydı', () {
    test('kayıt, işaretleme, CSV/JSON ve gruplu rapor', () async {
      final dir = await Directory.systemTemp.createTemp('market_trial');
      addTearDown(() => dir.delete(recursive: true));
      final store = MarketTrialStore(directory: () async => dir);
      final provider = NotifierProvider<MarketTrialController, MarketTrialState>(
        () => MarketTrialController(store: store, clock: () => DateTime(2026, 12, 26, 10)),
      );
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final c = container.read(provider.notifier);
      final t0 = DateTime(2026, 12, 26, 10);

      c.packSeen(t0);
      expect(container.read(provider).active, isNull, reason: 'kapalıyken kayıt yok');

      c
        ..setEnabled(true)
        ..packSeen(t0)
        ..productResult(query: _code, layer: RecognitionLayer.openFoodFacts, at: t0.add(const Duration(milliseconds: 2400)))
        ..fieldAnswered(TrialField.expiry, refused: true, reason: 'parlama')
        ..fieldAnswered(TrialField.allergen, refused: false)
        ..mark(TrialField.allergen, correct: true)
        ..mark(TrialField.price, correct: true)
        ..packGone(t0)
        ..setPackaging(PackagingType.tin)
        ..packSeen(t0)
        ..productResult(query: '96385074', at: t0, error: 'kayitta_yok')
        ..packGone(t0);

      final s = container.read(provider);
      final a = s.trials.first, b = s.trials.last;
      expect((a.sessionId, a.no, b.no), ('20261226_100000', 1, 2));
      expect((a.expiry, a.allergen, a.price), (ReadingVerdict.safeRefusal, ReadingVerdict.correct, ReadingVerdict.notAsked));
      expect((a.recovered, a.seconds, b.recovered), (true, 2.4, null));
      expect((b.found, b.error, b.packaging), (false, 'kayitta_yok', PackagingType.tin));
      expect(s.report.byPackaging.keys, <String>['Karton', 'Teneke']);
      expect(s.report.overall.line, '2 denemede 1 ürün, yüzde 50, ortalama 2,4 saniye, güvenli ret yüzde 50');

      final csv = MarketTrialStore.toCsv(s.trials).split('\n');
      expect(csv.first, startsWith('\uFEFFoturum_id,deneme_no,barkod_veya_sorgu,ambalaj_tipi,tanima_katmani'));
      expect(csv[1], startsWith('20261226_100000,1,$_code,karton,open_food_facts,E,guvenli_red,dogru,yok,2.4,E,'));

      await store.save(s.trials);
      final loaded = await store.load();
      expect(loaded.map((t) => t.toJson()), s.trials.map((t) => t.toJson()));
    });
  });
}
