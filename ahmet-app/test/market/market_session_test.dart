import 'dart:async';
import 'dart:typed_data';

import 'package:blindvision/features/market/application/market_controller.dart';
import 'package:blindvision/features/market/application/market_session.dart';
import 'package:blindvision/features/market/application/product_recognizer.dart';
import 'package:blindvision/features/market/data/market_database.dart';
import 'package:blindvision/features/market/data/market_quality_analyzer.dart';
import 'package:blindvision/features/market/data/market_vlm.dart';
import 'package:blindvision/features/market/domain/allergen.dart';
import 'package:blindvision/features/market/domain/barcode.dart';
import 'package:blindvision/features/market/domain/market_command.dart';
import 'package:blindvision/features/market/domain/market_quality.dart';
import 'package:blindvision/features/market/domain/packaging_text.dart';
import 'package:blindvision/features/market/domain/product.dart';
import 'package:blindvision/services/vision/frame_source.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final ProductBarcode _wafer = ProductBarcode.tryParse('8690504158912')!;
final ProductBarcode _other = ProductBarcode.tryParse('96385074')!;

const Product _waferProduct = Product(
  source: ProductSource.openFoodFacts,
  barcode: '8690504158912',
  name: 'Çikolatalı Gofret',
  brand: 'Ülker',
  quantity: '36 g',
  ingredients: 'Şeker, buğday unu, süt tozu',
  allergenTags: <String>{'en:milk', 'en:gluten'},
);

class _Recognizer implements ProductRecognizer {
  final Map<String, ProductLookup> answers = <String, ProductLookup>{
    _wafer.value: const ProductLookup(
      ProductLookupStatus.found,
      product: _waferProduct,
      layer: RecognitionLayer.openFoodFacts,
    ),
  };
  Completer<void>? gate;

  @override
  Future<ProductLookup> recognize(ProductBarcode barcode) async {
    await gate?.future;
    return answers[barcode.value] ?? const ProductLookup(ProductLookupStatus.notFound);
  }
}

class _Camera implements MarketCamera {
  @override
  VisionFrame? latestFrame = VisionFrame.jpeg(bytes: Uint8List(0));

  /// Sırayla çekilecek fotoğrafların yazısı; bitince fotoğraf çekilemez.
  final List<PackagingText> photos = <PackagingText>[];
  int taken = 0;

  @override
  Future<PackagingText?> readPhoto() async {
    taken++;
    return photos.isEmpty ? null : photos.removeAt(0);
  }
}

class _Quality extends MarketQualityAnalyzer {
  MarketQualityReport? report;

  @override
  Future<MarketQualityReport?> analyzeFrame(VisionFrame frame) async => report;
}

class _Vlm implements MarketVlm {
  MarketVlmAnswer answer = const MarketVlmAnswer(MarketVlmStatus.unavailable);
  final List<String> asked = <String>[];

  @override
  bool isAvailable = false;

  @override
  Future<MarketVlmAnswer> ask(String question, VisionFrame frame, {PackagingText? packText}) async {
    asked.add(question);
    return answer;
  }
}

class _Ui implements MarketUiSink {
  MarketUiState state = const MarketUiState();
  final List<MarketAnnouncement> said = <MarketAnnouncement>[];

  @override
  void report(MarketUiState s) => state = s;

  @override
  void announce(String text, {bool important = false, MarketCue cue = MarketCue.none}) =>
      said.add(MarketAnnouncement(id: said.length + 1, text: text, important: important, cue: cue));
}

PackagingText _pack(List<String> lines, {double height = .06}) => PackagingText(
      lines: <PackagingLine>[
        for (final (i, l) in lines.indexed)
          PackagingLine(l, left: .1, right: .8, top: .1 + i * .1, bottom: .1 + i * .1 + height),
      ],
    );

void main() {
  setUpAll(sqfliteFfiInit);

  late MarketDatabase db;
  late _Recognizer recognizer;
  late _Camera camera;
  late _Quality quality;
  late _Vlm vlm;
  late _Ui ui;
  late MarketSession session;
  late DateTime now;

  setUp(() {
    now = DateTime(2026, 12, 26, 10);
    db = MarketDatabase(factory: databaseFactoryFfiNoIsolate, path: inMemoryDatabasePath);
    recognizer = _Recognizer();
    camera = _Camera();
    quality = _Quality();
    vlm = _Vlm();
    ui = _Ui();
    session = MarketSession(
      recognizer: recognizer,
      database: db,
      ui: ui,
      camera: camera,
      vlm: vlm,
      quality: quality,
      readTimeout: const Duration(milliseconds: 60),
      clock: () => now,
    )..enter();
  });

  tearDown(() async {
    await session.dispose();
    await db.close();
  });

  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 30));

  Future<void> scan(ProductBarcode code) async {
    for (var i = 0; i < 2; i++) {
      session.onBarcode(code, now);
      now = now.add(const Duration(milliseconds: 200));
    }
    await settle();
  }

  Future<void> see(PackagingText text, {int times = 1, Duration step = const Duration(milliseconds: 500)}) async {
    for (var i = 0; i < times; i++) {
      session.onPackagingText(text, now);
      await settle();
      now = now.add(step);
    }
  }

  Future<String?> ask(String sentence) =>
      session.handle(MarketCommandParser.parse(sentence, marketActive: true) ??
          MarketCommand(MarketCommandType.question, text: sentence));

  group('Tarama ve tanıma', () {
    test('tek okuma yetmez; iki okumada ürün bir kez söylenir', () async {
      session.onBarcode(_wafer, now);
      await settle();
      expect(ui.said, isEmpty);
      await scan(_wafer);
      await scan(_wafer);
      expect(ui.said.map((a) => a.text), <String>['Ülker Çikolatalı Gofret 36 gram.']);
      expect(ui.state.taramaDurumu, ScanStatus.found);
      expect(ui.state.aktifKatman, RecognitionLayer.openFoodFacts);
    });

    test('alerjen uyarısı ürün adından önce gelir', () async {
      await ask('Süt alerjim var');
      await scan(_wafer);
      expect(ui.said.single.text, startsWith('Dikkat, alerjen uyarısı! Süt içeriyor. Ülker'));
      expect(ui.said.single.cue, MarketCue.allergen);
      expect(ui.state.alerjenUyarisi.single.allergen, Allergen.milk);
    });

    test('profil var, kayıtta içindekiler yoksa güvenli denmez', () async {
      recognizer.answers[_other.value] = const ProductLookup(
        ProductLookupStatus.found,
        product: Product(source: ProductSource.openFoodFacts, name: 'Kraker'),
        layer: RecognitionLayer.openFoodFacts,
      );
      await ask('Süt alerjim var');
      await scan(_other);
      expect(ui.said.single.text, 'Kraker. Alerjen bilgisi doğrulanamadı, güvenli kabul etmeyin.');
      expect(ui.said.single.cue, MarketCue.found);
    });

    test('arama sürerken moddan çıkılırsa sonuç söylenmez', () async {
      recognizer.gate = Completer<void>();
      await scan(_wafer);
      expect(ui.state.taramaDurumu, ScanStatus.lookingUp);
      session.exit();
      recognizer.gate!.complete();
      await settle();
      expect(ui.said, isEmpty);
    });

    test('internet yokken söylenir, ambalajdan ad okunur ve ürün kaydedilir', () async {
      recognizer.answers[_other.value] = const ProductLookup(ProductLookupStatus.offline);
      await scan(_other);
      expect(ui.said.single.text, startsWith('İnternete ulaşamadım'));
      expect(ui.state.hataDurumu, MarketError.offline);

      await see(_pack(<String>['KÖY PEYNİRİ']), times: 2);
      expect(ui.said.last.text, 'Ambalajda KÖY PEYNİRİ yazıyor. Kaydetmek için ürünü kaydet deyin.');
      expect(await ask('Ürünü kaydet'), 'KÖY PEYNİRİ adıyla kaydedildi. Barkodu bir daha okutunca tanırım.');
      expect((await db.ownProduct(_other.value))!.name, 'KÖY PEYNİRİ');
      expect(await db.cachedProduct(_other.value), isNull);
    });

    test('barkod birkaç saniye görünmezse yön verilir, tekrarlanmaz', () async {
      await see(_pack(<String>['küçük yazı'], height: .01), times: 8, step: const Duration(seconds: 1));
      expect(ui.said.map((a) => a.text), <String>['Barkod henüz görünmüyor, paketi yavaşça çevirin.']);
    });
  });

  group('Son kullanma tarihi', () {
    test('iki okuma tutunca söylenir', () async {
      camera.photos.add(_pack(<String>['SKT 15.08.2027']));
      final answer = ask('Son kullanma tarihi ne?');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      session.onPackagingText(_pack(<String>['SKT 15.08.2027']), now);
      expect(await answer, 'Son kullanma tarihi 15 Ağustos 2027.');
      expect(ui.said.map((a) => a.text), <String>['Okuyorum, sabit tutun.']);
    });

    test('okumalar çelişirse ya da tek kalırsa tahmin edilmez, sebep söylenir', () async {
      quality.report = const MarketQualityReport(
        meanLuma: 150, sharpness: 100, glareRatio: .2, glareZone: GlareZone.top, issue: MarketQualityIssue.glare, //
      );
      camera.photos.add(_pack(<String>['SKT 15.08.2027']));
      final answer = ask('Son kullanma tarihi ne?');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      session.onPackagingText(_pack(<String>['SKT 15.03.2027']), now);
      expect(
        await answer,
        'Son kullanma tarihi parlama nedeniyle net değil. Paketin üst kısmını hafifçe geriye eğin.',
      );
      expect(ui.state.hataDurumu, MarketError.unreadable);
    });

    test('modelin söylediği ama telefonun okumadığı tarih aktarılmaz', () async {
      vlm
        ..isAvailable = true
        ..answer = const MarketVlmAnswer(MarketVlmStatus.answered, answer: '15.08.2027', quote: 'SKT 15.08.2027');
      expect(await ask('Son kullanma tarihi ne?'), startsWith('Son kullanma tarihi net okunamadı.'));
    });

    test('açıkça görünen geçmiş tarih bir kez kendiliğinden söylenir', () async {
      await see(_pack(<String>['SKT 01.12.2026'], height: .01), times: 4);
      expect(ui.said.map((a) => a.text), <String>['Dikkat, son kullanma tarihi geçmiş: 1 Aralık 2026.']);
    });

    test('önceki paketin tarihi yeni pakete taşınmaz', () async {
      await see(_pack(<String>['SKT 15.08.2027'], height: .01), times: 2);
      expect(await ask('Son kullanma tarihi ne?'), startsWith('Son kullanma tarihi net okunamadı.'));
    });
  });

  group('Alerjen sorusu', () {
    test('profildeki alerjen uyarı olarak söylenir, ikinci kez konuşulmaz', () async {
      await ask('Süt alerjim var');
      await scan(_wafer);
      expect(await ask('İçinde süt var mı?'), '');
      expect(ui.said.last.cue, MarketCue.allergen);
    });

    test('okunamayan içindekilerde güvenli ret', () async {
      expect(
        await ask('İçinde süt var mı?'),
        'İçindekiler listesi net okunamadı. Paketi yavaşça çevirip kameraya düz tutun. '
        'Alerjen bilgisi doğrulanamadı, güvenli kabul etmeyin.',
      );
    });

    test('listede görünmeyen alerjen için bile "yok" denmez', () async {
      camera.photos.add(_pack(<String>['İçindekiler: Domates, tuz.']));
      final answer = await ask('İçinde süt var mı?');
      expect(answer, contains('görünmüyor, ama liste eksik olabilir'));
      expect(answer, isNot(contains('içermiyor')));
    });

    test('paketten okunan içindekiler profille kendiliğinden karşılaştırılır', () async {
      await ask('Yumurta alerjim var');
      await see(_pack(<String>['İçindekiler: Un, YUMURTA, tuz.'], height: .01), times: 3);
      final warnings = ui.said.where((a) => a.cue == MarketCue.allergen);
      expect(warnings.single.text, 'Dikkat, alerjen uyarısı! Yumurta içeriyor.');
    });
  });

  group('Serbest soru', () {
    test('model yoksa ambalaj yazısından cevaplanır; cevap yoksa açıkça söylenir', () async {
      camera.photos.addAll(<PackagingText>[_pack(<String>['Çilek aromalı']), _pack(<String>['Çilek aromalı'])]);
      expect(await ask('Aroması ne?'), 'Ambalajda şöyle yazıyor: Çilek aromalı.');
      expect(await ask('Kaç yaşından büyükler yiyebilir?'), endsWith('Akıllı tarama şu an kullanılamıyor.'));
    });

    test('doğrulanamayan model cevabı öyle işaretlenir', () async {
      vlm
        ..isAvailable = true
        ..answer = const MarketVlmAnswer(MarketVlmStatus.answered, answer: 'Muz aromalı.');
      expect(await ask('Aroması ne?'), 'Akıllı tarama şöyle diyor, yazıyı doğrulayamadım: Muz aromalı.');
    });

    test('çevre sorusu genel asistana bırakılır, fotoğraf çekilmez', () async {
      expect(await ask('Etrafımda ne var?'), isNull);
      expect(camera.taken, 0);
    });
  });

  group('Fiyat, sepet ve liste', () {
    Future<String?> readPrice(PackagingText label) async {
      camera.photos.add(label);
      final answer = ask('Fiyat etiketi oku');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      session.onPackagingText(label, now);
      return answer;
    }

    test('sepete ekle, fiyatı etiketten tamamla, toplamı söyle, geri al', () async {
      await ask('Listeme gofret ekle');
      await scan(_wafer);
      expect(
        await ask('Sepete iki tane ekle'),
        '2 adet Çikolatalı Gofret sepete eklendi. Fiyatı bilinmiyor, etiketi okutursanız eklerim. '
        'Listenizdeki gofret alındı olarak işaretlendi.',
      );
      expect(await ask('Listemde ne kaldı?'), 'Listenizdeki her şey alındı.');
      expect(
        await readPrice(_pack(<String>['Ülker Çikolatalı Gofret', '12,50 TL'])),
        'Ülker Çikolatalı Gofret. Fiyatı 12 lira 50 kuruş. '
        'Sepetteki Çikolatalı Gofret için bu fiyat eklendi.',
      );
      expect(await ask('Tahmini sepet toplamım ne?'), 'Sepetin tahmini toplamı 25 lira. 2 ürün var.');
      expect(await ask('Geri al'), 'Sepete ekleme geri alındı.');
      expect(await ask('Sepetimde ne var?'), 'Sepetiniz boş.');
      expect(await ask('Listemde ne kaldı?'), 'Listede 1 ürün kaldı: gofret.');
    });

    test('iki etiket karışırsa fiyat söylenmez', () async {
      final answer = await readPrice(const PackagingText(lines: <PackagingLine>[
        PackagingLine('32,50 TL', left: .1, right: .4, top: .3, bottom: .45),
        PackagingLine('41,90 TL', left: .6, right: .9, top: .3, bottom: .44),
      ]));
      expect(answer, 'Birden fazla fiyat görüyorum, hangisi bu ürünün emin değilim. Etikete biraz yaklaşın.');
    });

    test('alerjenli ürün sepete eklenirken de uyarılır', () async {
      await scan(_wafer);
      await ask('Süt alerjim var');
      expect(await ask('Sepete ekle'), startsWith('Dikkat, alerjen uyarısı! Süt içeriyor.'));
    });

    test('ürün sayısı sınırsızdır', () async {
      for (var i = 0; i < 60; i++) {
        await ask('Sepete ürün${String.fromCharCode(97 + i % 26)}${String.fromCharCode(97 + i ~/ 26)} ekle');
      }
      expect(await db.cart(), hasLength(60));
    });

    test('veritabanı açılamazsa uygulama durmaz', () async {
      final broken = MarketSession(
        recognizer: recognizer,
        database: MarketDatabase(factory: databaseFactoryFfiNoIsolate, path: 'Z:/olmayan/klasor/market.db'),
        ui: ui,
        camera: camera,
        clock: () => now,
      );
      addTearDown(broken.dispose);
      expect(
        await broken.handle(const MarketCommand(MarketCommandType.readCart)),
        'Bunu şu an yapamadım, lütfen tekrar deneyin.',
      );
    });
  });

  test('dikey kaydırma alt işlevleri: her biri ne yapılacağını söyler, soru da alt işlevi değiştirir', () async {
    for (final t in MarketTask.values) {
      expect(session.selectTask(t), startsWith(t.title.split(' ').first), reason: t.name);
      expect((session.task, ui.state.aktifAltIslev), (t, t));
    }
    await ask('Sepetimde ne var?');
    expect(session.task, MarketTask.cart);
    session.exit();
    session.enter();
    expect(session.task, MarketTask.productScan);
  });

  test('arayüz durumu seyreltilir, anons hemen iletilir', () async {
    final provider = NotifierProvider<MarketController, MarketUiState>(
      () => MarketController(throttle: const Duration(milliseconds: 40)),
    );
    final container = ProviderContainer();
    addTearDown(container.dispose);
    var builds = 0;
    container.listen(provider, (_, _) => builds++);
    final c = container.read(provider.notifier);
    for (var i = 0; i < 50; i++) {
      c.report(MarketUiState(taramaDurumu: i.isEven ? ScanStatus.idle : ScanStatus.reading));
    }
    c.report(const MarketUiState(taramaDurumu: ScanStatus.found));
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(container.read(provider).taramaDurumu, ScanStatus.found);
    expect(builds, lessThanOrEqualTo(2));
    c.announce('Merhaba');
    expect(container.read(provider).announcement!.text, 'Merhaba');
  });
}
