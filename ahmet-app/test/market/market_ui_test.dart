import 'package:blindvision/app/service_providers.dart';
import 'package:blindvision/core/models/app_mode.dart';
import 'package:blindvision/features/market/application/market_controller.dart';
import 'package:blindvision/features/market/data/market_database.dart';
import 'package:blindvision/features/market/domain/allergen.dart';
import 'package:blindvision/features/market/domain/product.dart';
import 'package:blindvision/features/market/evaluation/market_trial_controller.dart';
import 'package:blindvision/features/market/evaluation/market_trial_log.dart';
import 'package:blindvision/features/market/presentation/market_settings_sheet.dart';
import 'package:blindvision/features/market/presentation/market_status_card.dart';
import 'package:blindvision/features/market/presentation/market_test_sheet.dart';
import 'package:blindvision/main.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

final MarketUiState _warning = MarketUiState(
  taramaDurumu: ScanStatus.found,
  bulunanUrun: const Product(source: ProductSource.openFoodFacts, name: 'Gofret'),
  aktifKatman: RecognitionLayer.openFoodFacts,
  alerjenUyarisi: <AllergenHit>{const AllergenHit(Allergen.milk, AllergenPresence.contains)},
);

class _FixedMarket extends MarketController {
  @override
  MarketUiState build() => _warning;
}

class _MemoryStore extends MarketTrialStore {
  @override
  Future<List<MarketTrial>> load() async => <MarketTrial>[];
  @override
  Future<void> save(List<MarketTrial> trials) async {}
}

/// Kalıcılık `market_data_test.dart`'ta gerçek SQLite ile sınanır; ekran
/// testlerinin sahte saatinde veritabanı ilerlemez.
class _MemoryDatabase extends MarketDatabase {
  final Set<Allergen> profile = <Allergen>{};
  final Map<String, String> settings = <String, String>{};

  @override
  Future<Set<Allergen>> allergenProfile() async => <Allergen>{...profile};
  @override
  Future<void> setAllergen(Allergen a, {required bool enabled}) async => enabled ? profile.add(a) : profile.remove(a);
  @override
  Future<String?> setting(String key) async => settings[key];
  @override
  Future<void> setSetting(String key, String? value) async => settings[key] = value ?? '';
}

void main() {
  testWidgets('bilgi kartı dokunuşu yutmaz: karta dokununca da mod değişir', (tester) async {
    await tester.pumpWidget(const BlindVisionApp(autoStartPlatformServices: false));
    expect(find.byKey(const Key('market_status_card')), findsNothing);
    await tester.tap(find.byKey(const Key('mode_tab_market')));
    await tester.pumpAndSettle();
    await tester.tapAt(tester.getCenter(find.byKey(const Key('market_status_card'))));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text(AppMode.market.next.spokenAnnouncement), findsOneWidget);
    await tester.pumpAndSettle();
  });

  testWidgets('alerjen uyarısı renkten bağımsız yazıyla ve ekran okuyucuya verilir', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [marketControllerProvider.overrideWith(_FixedMarket.new)],
        child: const MaterialApp(home: Scaffold(body: MarketStatusCard())),
      ),
    );
    expect(find.textContaining('ALERJEN: Süt'), findsOneWidget);
    expect(
      find.bySemanticsLabel(RegExp('^Alerjen uyarısı: Süt\\. Ürün tarama • Gofret • Kaynak: ')),
      findsOneWidget,
    );
    await expectLater(tester, meetsGuideline(textContrastGuideline));
    semantics.dispose();
  });

  testWidgets('alerji profili sayfadan açılıp kapatılır, kalıcıdır ve söylenir', (tester) async {
    final db = _MemoryDatabase();
    final spoken = <String>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          marketDatabaseProvider.overrideWithValue(db),
          platformServicesEnabledProvider.overrideWithValue(false),
        ],
        child: MaterialApp(home: Scaffold(body: MarketSettingsSheet(onSpeak: (t) async => spoken.add(t)))),
      ),
    );
    await tester.pumpAndSettle();
    final milk = find.byKey(const Key('allergen_sut'));
    await tester.scrollUntilVisible(milk, 200, scrollable: find.byType(Scrollable).first);
    await tester.tap(milk);
    await tester.pumpAndSettle();
    expect(spoken, <String>['Süt profile eklendi.']);
    expect(tester.widget<SwitchListTile>(milk).value, isTrue);
    expect(db.profile, <Allergen>{Allergen.milk});

    final url = find.byKey(const Key('market_catalog_url'));
    await tester.scrollUntilVisible(url, 200, scrollable: find.byType(Scrollable).first);
    await tester.enterText(url, 'https://ornek.com/urun');
    await tester.scrollUntilVisible(find.text('Kataloğu kaydet'), 200, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.text('Kataloğu kaydet'));
    await tester.pumpAndSettle();
    expect(spoken.last, startsWith('Adres geçersiz.'));
    expect(db.settings, isEmpty);
  });

  testWidgets('deneme sayfası: kayıt aç, ambalaj seç, sonucu işaretle, raporu oku', (tester) async {
    final spoken = <String>[];
    final container = ProviderContainer(
      overrides: [
        platformServicesEnabledProvider.overrideWithValue(false),
        marketTrialProvider.overrideWith(() => MarketTrialController(store: _MemoryStore())),
      ],
    );
    addTearDown(container.dispose);
    tester.view
      ..physicalSize = const Size(1200, 4000)
      ..devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(home: Scaffold(body: MarketTestSheet(onSpeak: (t) async => spoken.add(t)))),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('market_trial_switch')));
    await tester.tap(find.byKey(const Key('packaging_teneke')));
    final trial = container.read(marketTrialProvider.notifier);
    final t = DateTime(2026, 12, 26);
    trial
      ..packSeen(t)
      ..productResult(query: '96385074', layer: RecognitionLayer.localCache, at: t)
      ..fieldAnswered(TrialField.expiry, refused: false);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Doğru'));
    await tester.pumpAndSettle();
    final latest = container.read(marketTrialProvider).latest!;
    expect((latest.packaging, latest.expiry), (PackagingType.tin, ReadingVerdict.correct));
    trial.packGone(t);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Raporu sesli oku'));
    expect(spoken.last, contains('1'));
    expect(tester.takeException(), isNull);
  });
}
