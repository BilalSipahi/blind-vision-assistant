import 'package:blindvision/core/engines/voice_command_router.dart';
import 'package:blindvision/features/money/domain/money_tally.dart';
import 'package:blindvision/features/money/presentation/money_panel.dart';
import 'package:blindvision/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  void phone(WidgetTester tester) {
    // Denenen telefon: 1080 x 2400, 2,75 yoğunluk.
    tester.view
      ..physicalSize = const Size(1080, 2400)
      ..devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
  }

  testWidgets('toplam ve döküm yazılır, gizli modda yazılmaz', (tester) async {
    phone(tester);
    final tally = ValueNotifier<MoneyTally>(const MoneyTally());
    Future<void> show({bool hidden = false}) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MoneyPanel(tally: tally, hidden: hidden, onStart: () {}, onUndo: () {}, onFinish: () {}),
        ),
      ),
    );
    await show();
    expect(find.text('Para bekleniyor'), findsOneWidget);

    tally.value = const MoneyTally(kurus: 15050, counts: <String, int>{'b100TL': 1, 'b50TL': 1, 'm50kr': 1});
    await tester.pump();
    expect(find.text('150 lira 50 kuruş'), findsOneWidget);
    expect(find.text('1 adet 100 lira, 1 adet 50 lira, 1 adet 50 kuruş'), findsOneWidget);

    await show(hidden: true);
    expect(find.text('Tutar gizli'), findsOneWidget);
    expect(find.byKey(const Key('money_breakdown')), findsNothing);
  });

  testWidgets('ana ekran: Para modunda "Tek tek say" düğmesi saymayı açar, "Bitir" kapatır', (tester) async {
    phone(tester);
    await tester.pumpWidget(const BlindVisionApp(autoStartPlatformServices: false));
    expect(find.byKey(const Key('money_panel')), findsNothing);
    await tester.tap(find.byKey(const Key('mode_tab_money')));
    await tester.pumpAndSettle();
    expect(find.text('Para ve Ödeme'), findsOneWidget);

    await tester.tap(find.byKey(const Key('btn_money_count')));
    await tester.pumpAndSettle();
    expect(find.text('TEK TEK SAYMA • 0 PARA'), findsOneWidget);
    expect(find.byKey(const Key('btn_money_undo')), findsOneWidget);
    expect(find.text('Para ve Ödeme'), findsOneWidget, reason: 'düğme mod değiştirmez');

    await tester.tap(find.byKey(const Key('btn_money_finish')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('btn_money_count')), findsOneWidget);

    // Yazılı kısma dokunmak ekranın başka yeriyle aynıdır: sıradaki mod.
    await tester.tapAt(tester.getCenter(find.byKey(const Key('money_total'))));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('money_panel')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('"paraları topla" saymayı açar, "toplam ne kadar" toplamı söyler', () {
    VoiceCommandType type(String s) => VoiceCommandRouter.parse(s).type;
    for (final s in <String>['Paraları topla', 'paramı topla', 'para toplama', 'toplamaya başla', 'tek tek topla', 'saymaya başla']) {
      expect(type(s), VoiceCommandType.moneyStartCounting, reason: s);
    }
    expect(type('toplamayı bitir'), VoiceCommandType.moneyFinishCounting);
    expect(type('Toplam ne kadar'), VoiceCommandType.moneyTotal);
    expect(type('sepet toplamı ne kadar'), VoiceCommandType.market);
  });
}
