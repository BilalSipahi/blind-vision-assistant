import 'package:blindvision/core/engines/voice_command_router.dart';
import 'package:blindvision/core/models/app_mode.dart';
import 'package:blindvision/features/market/domain/allergen.dart';
import 'package:blindvision/features/market/domain/barcode.dart';
import 'package:blindvision/features/market/domain/consensus.dart';
import 'package:blindvision/features/market/domain/expiry.dart';
import 'package:blindvision/features/market/domain/market_command.dart';
import 'package:blindvision/features/market/domain/packaging_parser.dart';
import 'package:blindvision/features/market/domain/packaging_text.dart';
import 'package:blindvision/features/market/domain/price_label.dart';
import 'package:blindvision/features/market/domain/product.dart';
import 'package:blindvision/features/market/domain/shopping.dart';
import 'package:flutter_test/flutter_test.dart';

PackagingText pack(List<String> lines) =>
    PackagingText(lines: <PackagingLine>[for (final l in lines) PackagingLine(l)]);

/// Konumlu satır: (metin, sol, üst, sağ, alt).
PackagingText label(List<(String, double, double, double, double)> lines) => PackagingText(
      lines: <PackagingLine>[
        for (final (t, l, top, r, b) in lines) PackagingLine(t, left: l, top: top, right: r, bottom: b),
      ],
    );

void main() {
  final now = DateTime(2026, 12, 26);

  group('Barkod', () {
    test('kontrol basamağı tutmayan kod kabul edilmez', () {
      expect(ProductBarcode.tryParse('8690504158912')?.value, '8690504158912');
      expect(ProductBarcode.tryParse('8690504158913'), isNull);
      expect(ProductBarcode.tryParse('96385074')?.value, '96385074');
      expect(ProductBarcode.tryParse('https://ornek.com'), isNull);
      expect(ProductBarcode.tryParse('12345'), isNull);
    });

    test('UPC-A, UPC-E, GTIN-14 ve karekod bağlantısı aynı biçime gelir', () {
      expect(ProductBarcode.tryParse('036000291452')?.value, '0036000291452');
      expect(ProductBarcode.tryParse('04252614', isUpcE: true)?.value, '0042100005264');
      expect(ProductBarcode.tryParse('08690504158912')?.value, '8690504158912');
      expect(ProductBarcode.tryParse('https://id.gs1.org/01/08690504158912?17=270101')?.value, '8690504158912');
      // Koli barkodu içindeki ürün değildir.
      expect(ProductBarcode.tryParse('18690504158919'), isNull);
    });

    test('mağazanın kendi barkodu ayırt edilir', () {
      expect(ProductBarcode.tryParse('2000000000008')!.isStoreInternal, isTrue);
      expect(ProductBarcode.tryParse('8690504158912')!.isStoreInternal, isFalse);
      expect(ProductBarcode.tryParse('0036000291452')!.isStoreInternal, isFalse);
    });
  });

  group('Alerjen', () {
    Set<String> ids(String s) => Allergen.findIn(s).map((a) => a.id).toSet();

    test('Türkçe ve İngilizce içindekilerde bulunur', () {
      expect(ids('Buğday unu, şeker, SÜT TOZU, yumurta, soya lesitini'), <String>{'gluten', 'sut', 'yumurta', 'soya'});
      expect(ids('wheat flour, whey powder, hazelnuts'), <String>{'gluten', 'sut', 'kuruyemis'});
      expect(ids('YER FISTIĞI'), <String>{'yer_fistigi'});
      expect(ids('antep fıstığı'), <String>{'kuruyemis'});
      // Türü yazmayan "fıstık" ikisi de olabilir.
      expect(ids('fıstık ezmesi'), <String>{'yer_fistigi', 'kuruyemis'});
    });

    test('benzer adlı ama alerjen olmayan malzemeler sayılmaz', () {
      expect(ids('hindistan cevizi sütü, kakao yağı, cocoa butter, arpacık soğanı'), isEmpty);
      expect(ids('glutensiz, laktoz içermez, gluten free'), isEmpty);
      expect(ids('badem sütü'), <String>{'kuruyemis'});
      expect(ids('laktozsuz süt'), <String>{'sut'});
    });

    test('etiket, iz bilgisi ve içindekiler birlikte taranır', () {
      // Gerçek kayıttaki tutarsızlık: yumurta yalnızca metinde geçiyor.
      final a = AllergenAnalysis.of(
        product: const Product(
          source: ProductSource.openFoodFacts,
          ingredients: 'Sugar, wheat flour. May contain traces of egg products.',
          allergenTags: <String>{'en:milk'},
          traceTags: <String>{'en:nuts'},
        ),
      );
      expect(a.hasEvidence, isTrue);
      expect(a.hits, <AllergenHit>{
        const AllergenHit(Allergen.milk, AllergenPresence.contains),
        const AllergenHit(Allergen.gluten, AllergenPresence.contains),
        const AllergenHit(Allergen.eggs, AllergenPresence.mayContain),
        const AllergenHit(Allergen.nuts, AllergenPresence.mayContain),
      });
      expect(
        AllergenAnalysis.warningSentence(a.matching(<Allergen>{Allergen.milk, Allergen.eggs})),
        'Dikkat, alerjen uyarısı! Süt içeriyor. Yumurta eser miktarda içerebilir.',
      );
    });

    test('yalnızca iz etiketi, bilinmeyen dil ya da boş kayıt kanıt sayılmaz', () {
      AllergenAnalysis of({String? ingredients, Set<String> traces = const <String>{}}) => AllergenAnalysis.of(
            product: Product(source: ProductSource.openFoodFacts, ingredients: ingredients, traceTags: traces),
          );
      expect(of().hasEvidence, isFalse);
      expect(of(traces: <String>{'en:nuts'}).hasEvidence, isFalse);
      expect(of(ingredients: 'Zucker, Weizenmehl, Milch').hasEvidence, isFalse);
      expect(of(ingredients: 'Domates, tuz').hasEvidence, isTrue);
    });
  });

  group('Son kullanma tarihi', () {
    ExpiryDate? read(String s) => ExpiryParser.parse(s, now: now).date;

    test('etiketli biçimler okunur', () {
      for (final (text, spoken) in <(String, String)>[
        ('SKT: 15.08.2027', '15 Ağustos 2027'),
        ('T.E.T.T. 15/08/27', '15 Ağustos 2027'),
        ('SON TÜKETİM TARİHİ\n03 02 2027', '3 Şubat 2027'),
        ('TETT 08/2027', 'Ağustos 2027'),
        ('EXP 12 AUG 2027', '12 Ağustos 2027'),
        ('Tavsiye edilen tüketim tarihi: 5 ŞUB 2027', '5 Şubat 2027'),
        ('best before 2027-03-09', '9 Mart 2027'),
      ]) {
        final d = read(text);
        expect(d?.spoken, spoken, reason: text);
        expect(d!.labeled, isTrue, reason: text);
      }
    });

    test('üretim tarihi son kullanma sanılmaz', () {
      expect(read('ÜT: 01.02.2026 SKT: 01.02.2027')?.spoken, '1 Şubat 2027');
      expect(read('Üretim Tarihi  Son Kullanma Tarihi\n01.02.2026 01.02.2027')?.spoken, '1 Şubat 2027');
      expect(read('Üretim tarihi: 01.02.2026'), isNull);
    });

    test('etiketsiz tarih kesin sayılmaz; anlamsız sayı tarih değildir', () {
      expect(read('L1234 15.08.2027')!.labeled, isFalse);
      expect(read('SKT 45.13.2027'), isNull);
      expect(read('SKT 15.08.2077'), isNull);
      expect(read('24,95 TL'), isNull);
      expect(read('0212 555 44 33'), isNull);
    });

    test('tarihin başka yüzde olduğunu söyleyen yazı yer ipucu verir', () {
      final scan = ExpiryParser.parse('Son tüketim tarihi ve parti no kapak üzerindedir.', now: now);
      expect(scan.date, isNull);
      expect(scan.placeHint, 'kapağın üzerinde');
    });

    test('geçmiş ve kalan gün', () {
      expect(read('SKT 25.12.2026')!.isExpired(now), isTrue);
      expect(read('SKT 26.12.2026')!.isExpired(now), isFalse);
      expect(read('SKT 12/2026')!.isExpired(now), isFalse);
      expect(read('SKT 29.12.2026')!.daysLeft(now), 3);
    });
  });

  test('uzlaşma: tek okuma ve çelişen okuma kesinleşmez', () {
    final c = ReadingConsensus<int>(window: const Duration(seconds: 5));
    c.add(1, now);
    expect(c.confirmed(now), isNull);
    c.add(2, now);
    c.add(1, now);
    expect(c.confirmed(now), 1);
    c.add(2, now);
    expect(c.confirmed(now), isNull);
    expect(c.confirmed(now.add(const Duration(seconds: 6))), isNull);
  });

  group('Ambalaj', () {
    test('içindekiler yalnızca başlığı okunduysa alınır', () {
      expect(PackagingParser.ingredients(pack(<String>['Çikolatalı Gofret', 'süt dolu lezzet'])), isNull);
      expect(
        PackagingParser.ingredients(pack(<String>[
          'İçindekiler: Şeker, buğday unu,',
          'süt tozu.',
          'Besin Öğeleri 100 g',
          'Eser miktarda fındık içerebilir.',
        ])),
        'İçindekiler: Şeker, buğday unu,\nsüt tozu.\nEser miktarda fındık içerebilir.',
      );
    });

    test('miktar, pişirme süresi ve soruya uyan satır', () {
      expect(PackagingParser.amount(pack(<String>['100 g için', 'Net 500 g'])), '500 g');
      expect(PackagingParser.amount(pack(<String>['100 g', '30 g'])), isNull);
      expect(
        PackagingParser.cookingInstruction(pack(<String>['Kaynar suda', '8-10 dakika pişirin'])),
        '8-10 dakika pişirin',
      );
      expect(PackagingParser.cookingInstruction(pack(<String>['30 dakikada kapınızda'])), isNull);
      expect(PackagingParser.lineAbout(pack(<String>['Net 200 ml', 'Çilek aromalı']), 'aroması ne'), 'Çilek aromalı');
    });

    test('ürün başlığı markayı iki kez söylemez', () {
      const p = Product(source: ProductSource.openFoodFacts, name: 'Ülker Çikolatalı Gofret', brand: 'Ülker', quantity: '36 g');
      expect(p.spokenTitle, 'Ülker Çikolatalı Gofret 36 gram');
      const q = Product(source: ProductSource.openFoodFacts, name: 'Tam Yağlı Süt', brand: 'Pınar,Yaşar', quantity: '1 L');
      expect(q.spokenTitle, 'Pınar Tam Yağlı Süt 1 litre');
    });
  });

  group('Fiyat etiketi', () {
    test('ad, fiyat ve birim fiyat', () {
      final p = PriceLabelParser.parse(label(<(String, double, double, double, double)>[
        ('Çilek Reçeli 380 g', .1, .10, .7, .16),
        ('84,90 TL', .3, .25, .8, .45),
        ('Birim fiyat: 223,42 TL/kg', .1, .5, .6, .54),
        ('Fiyat değişiklik tarihi: 01.12.2026', .1, .6, .6, .63),
        ('Menşei: Türkiye', .1, .65, .4, .68),
      ]));
      expect(p.isClear, isTrue);
      expect(p.name, 'Çilek Reçeli 380 g');
      expect(p.price!.spoken, '84 lira 90 kuruş');
      expect(p.unitPrice!.spoken, 'kilogram fiyatı 223 lira 42 kuruş');
    });

    test('küçük yazılmış kuruş büyük liranın yanına eklenir', () {
      final p = PriceLabelParser.parse(label(<(String, double, double, double, double)>[
        ('Ayran 1 L', .1, .1, .5, .16),
        ('32', .3, .3, .5, .5),
        ('50 TL', .51, .3, .6, .38),
      ]));
      expect(p.price!.spoken, '32 lira 50 kuruş');
    });

    test('komşu etiketle karışınca fiyat söylenmez', () {
      final two = PriceLabelParser.parse(label(<(String, double, double, double, double)>[
        ('Süt', .1, .1, .3, .16),
        ('32,50 TL', .1, .3, .4, .45),
        ('41,90 TL', .6, .3, .9, .44),
      ]));
      expect(two.problem, PriceLabelProblem.ambiguous);
      expect(two.price, isNull);
      final mismatch = PriceLabelParser.parse(label(<(String, double, double, double, double)>[
        ('Reçel 380 g', .1, .1, .5, .16),
        ('84,90 TL', .3, .25, .8, .45),
        ('99,00 TL/kg', .1, .5, .6, .54),
      ]));
      expect(mismatch.problem, PriceLabelProblem.mismatch);
    });

    test('küçük ikinci fiyat ayrıca bildirilir; miktar ve tarih fiyat değildir', () {
      final p = PriceLabelParser.parse(label(<(String, double, double, double, double)>[
        ('Bal 850 g', .1, .1, .5, .16),
        ('249,90 TL', .3, .25, .8, .45),
        ('299,90 TL', .3, .5, .5, .56),
      ]));
      expect(p.price!.kurus, 24990);
      expect(p.otherPrice!.kurus, 29990);
      final none = PriceLabelParser.parse(label(<(String, double, double, double, double)>[
        ('Ayran 1,50 L', .1, .1, .5, .16),
        ('15.08.2027', .1, .3, .5, .36),
      ]));
      expect(none.problem, PriceLabelProblem.noPrice);
    });
  });

  group('Sepet', () {
    test('fiyatı bilinmeyenler toplama katılmaz ve söylenir', () {
      final s = CartSummary(const <CartItem>[
        CartItem(id: 1, name: 'Süt', quantity: 2, unitPrice: Money(3250)),
        CartItem(id: 2, name: 'Ekmek'),
      ]);
      expect(s.spokenTotal, 'Sepetin tahmini toplamı 65 lira. 3 ürün var. 1 ürünün fiyatı bilinmiyor, toplama katılmadı.');
      expect(s.spokenContents, 'Sepette 2 adet Süt, Ekmek var.');
      expect(CartSummary(const <CartItem>[]).spokenTotal, 'Sepetiniz boş.');
    });

    test('ek alan adlar eşleşir, benzer başka ürünler eşleşmez', () {
      expect(ItemNames.matches('ekmeği', 'Ekmek'), isTrue);
      expect(ItemNames.matches('sütü', 'süt'), isTrue);
      expect(ItemNames.matches('domatesleri', 'Domates'), isTrue);
      expect(ItemNames.matches('süt', 'Pınar Tam Yağlı Süt 1 litre'), isTrue);
      expect(ItemNames.matches('süt', 'Sütlaç'), isFalse);
      expect(ItemNames.matches('ekmek', 'Ekler'), isFalse);
    });
  });

  group('Komutlar', () {
    String? parse(String s, {bool market = true, bool reminder = false}) =>
        MarketCommandParser.parse(s, marketActive: market, reminderActive: reminder)?.toString();

    test('market modunda ürün soruları', () {
      const cases = <String, String>{
        'Son kullanma tarihi ne?': 'readExpiry',
        'Tarihi geçmiş mi?': 'readExpiry',
        'İçinde süt ürünü var mı?': 'checkAllergens [sut]',
        'Bunda gluten var mı': 'checkAllergens [gluten]',
        'Alerjen var mı?': 'checkAllergens',
        'Alerjim olan bir şey var mı?': 'checkAllergens',
        'İçinde palm yağı var mı?': 'checkIngredient [palm yagi]',
        'İçindekiler neler?': 'readIngredients',
        'İçinde ne var?': 'readIngredients',
        'Fiyat etiketi oku': 'readPrice',
        'Bu kaç lira?': 'readPrice',
        'Kaç gram?': 'readAmount',
        'Gramajı ne kadar?': 'readAmount',
        'Ağırlığı ne kadar?': 'readAmount',
        'Bunun fiyatı ne kadar?': 'readPrice',
        'Kilosu kaç lira?': 'readPrice',
        'Adı ne?': 'describeProduct',
        'Ürünün adı ne?': 'describeProduct',
        'Bunun ismi ne?': 'describeProduct',
        'Süt var mı?': 'checkAllergens [sut]',
        'Yiyebilir miyim?': 'checkAllergens',
        'Bunu yiyebilir miyim?': 'checkAllergens',
        'Benim için güvenli mi?': 'checkAllergens',
        'Bana zararlı mı?': 'checkAllergens',
        'Sakıncalı mı?': 'checkAllergens',
        'Ne zamana kadar kullanabilirim?': 'readExpiry',
        'Tekrar tara': 'scanBarcode',
        'Markası ne?': 'readBrand',
        'Pişirme süresi kaç dakika?': 'readCooking',
        'Ne yazıyor?': 'readText',
        'Bu ne?': 'describeProduct',
        'Barkod tara': 'scanBarcode',
        'Sepete ekle': 'addToCart',
        'Bunu sepete ekle': 'addToCart',
        'Sepete iki tane ekle': 'addToCart x2',
        'Sepete ekmek ekle': 'addToCart [ekmek]',
        'Sepetten ekmeği çıkar': 'removeFromCart [ekmeği]',
        'Tahmini sepet toplamım ne?': 'cartTotal',
        'Toplam ne kadar?': 'cartTotal',
        'Sepetimde ne var?': 'readCart',
        'Sepeti boşalt': 'clearCart',
        'Fiyatı 25 lira 50 kuruş': 'setPrice 25 lira 50 kuruş',
        'Bu ürünü kaydet': 'saveProduct',
        'Ürünü köy ekmeği olarak kaydet': 'saveProduct [köy ekmeği]',
        'Geri al': 'undo',
        'Ekmek aldım': 'markBought [Ekmek]',
      };
      for (final e in cases.entries) {
        expect(parse(e.key), e.value, reason: e.key);
      }
    });

    test('liste ve alerji her modda; hatırlatıcıda "liste" ilaçlarındır', () {
      const cases = <String, String>{
        'Listeme ekmek ekle': 'addToList [ekmek]',
        'Alışveriş listesine süt ve 2 kilo domates ekle': 'addToList [süt, 2 kilo domates]',
        'Listemde ne kaldı?': 'readList',
        'Listemden ekmeği sil': 'removeFromList [ekmeği]',
        'Süt alerjim var': 'addAllergies [sut]',
        'Yumurtaya alerjim var': 'addAllergies [yumurta]',
        'Yumurta alerjimi sil': 'removeAllergies [yumurta]',
        'Alerjilerim neler?': 'readAllergies',
        'Market ayarlarını aç': 'openSettings',
        'Market testi': 'openTestPanel',
      };
      for (final e in cases.entries) {
        expect(parse(e.key, market: false), e.value, reason: e.key);
      }
      expect(parse('Listeme aspirin ekle', market: false, reminder: true), isNull);
      expect(parse('İlaçlarımı listele', market: false), isNull);
      expect(parse('İlaç listeme aspirin ekle', market: false), isNull);
    });

    test('başka özelliklerin cümlelerine karışmaz', () {
      for (final s in <String>[
        'Yol güvenli mi?', 'Karşıya geçmem güvenli mi?', 'Engel var mı?', 'Yakında araba var mı?', //
        'Çantamı bul', 'Sepetim nerede', 'Para modu', 'Önümde ne var?', 'Neredeyim', 'Feneri aç', 'İlacımı içtim', //
      ]) {
        expect(parse(s), isNull, reason: s);
      }
      for (final s in <String>['Son kullanma tarihi ne?', 'Bu kaç lira?', 'Toplam ne kadar?', 'İçinde ne var?']) {
        expect(parse(s, market: false), isNull, reason: s);
      }
    });

    test('"tekrar ara" son cümleyi okumaz, aramayı yeniden başlatır', () {
      for (final s in <String>['Tekrar ara', 'Bir daha ara', 'Yeniden bul', 'Aramaya devam et']) {
        expect(VoiceCommandRouter.parse(s).type, VoiceCommandType.resumeLostItemSearch, reason: s);
      }
      for (final s in <String>['Tekrar', 'Tekrar et', 'Bir daha söyle', 'Tekrar oku']) {
        expect(VoiceCommandRouter.parse(s).type, VoiceCommandType.repeatLast, reason: s);
      }
    });

    test('yönlendirici market bağlamını kullanır', () {
      expect(VoiceCommandRouter.parse('Toplam ne kadar').type, VoiceCommandType.moneyTotal);
      expect(VoiceCommandRouter.parse('Toplam ne kadar', marketActive: true).type, VoiceCommandType.market);
      expect(VoiceCommandRouter.parse('Para modu', marketActive: true).targetMode, AppMode.money);
      expect(VoiceCommandRouter.parse('Listeme ekmek ekle').market!.type, MarketCommandType.addToList);
      expect(VoiceCommandRouter.parse('Mavi kupa nerede', marketActive: true).type, VoiceCommandType.findLostItem);
      expect(VoiceCommandRouter.parse('Hangi moddayım', marketActive: true).type, VoiceCommandType.whichMode);
    });
  });
}
