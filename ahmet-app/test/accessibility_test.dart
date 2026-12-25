import 'package:blindvision/core/models/app_mode.dart';
import 'package:blindvision/features/home/eyes_free_actions.dart';
import 'package:blindvision/app/service_providers.dart';
import 'package:blindvision/main.dart';
import 'package:blindvision/services/audio/audio_coordinator.dart';
import 'package:blindvision/ui/blind_vision_home.dart';
import 'package:blindvision/ui/theme/app_theme.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// WCAG göreli parlaklığına göre kontrast oranı.
double _contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final hi = la > lb ? la : lb;
  final lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  setUpAll(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final name in <String>[
      'xyz.luan/audioplayers',
      'xyz.luan/audioplayers.global',
      'flutter_tts',
    ]) {
      messenger.setMockMethodCallHandler(
        MethodChannel(name),
        (_) async => null,
      );
    }
  });

  Future<void> pumpApp(
    WidgetTester tester, {
    double textScale = 1,
    List<Override> overrides = const <Override>[],
  }) async {
    // Tipik bir Android telefon: 411 x 891 dp.
    tester.view.physicalSize = const Size(1233, 2673);
    tester.view.devicePixelRatio = 3;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      BlindVisionApp(autoStartPlatformServices: false, overrides: overrides),
    );
    await tester.pump();
  }

  SemanticsNode surfaceNode(WidgetTester tester) => tester.getSemantics(
    find
        .ancestor(
          of: find.byKey(const Key('eyes_free_surface')),
          matching: find.byType(Semantics),
        )
        .first,
  );

  /// Kamera alanının anlamsal düğümü (ekran okuyucunun gördüğü).
  final surface = find.semantics.byLabel(RegExp('BlindVision kamera alanı'));

  void performCustom(WidgetTester tester, EyesFreeAction action) {
    tester.semantics.customAction(surface, action.semanticsAction);
  }

  group('Ekran okuyucu (TalkBack / VoiceOver)', () {
    testWidgets('kamera alanı tüm eylemleri Türkçe adlarıyla sunar', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await pumpApp(tester);

      final node = surfaceNode(tester);
      final data = node.getSemanticsData();
      expect(data.label, contains('Aktif mod: Serbest Yürüyüş'));
      expect(data.hint, contains('iki kez dokun'));
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      expect(data.hasAction(SemanticsAction.longPress), isTrue);
      expect(data.hasAction(SemanticsAction.customAction), isTrue);
      const subFunctionActions = <EyesFreeAction>{
        EyesFreeAction.nextSubFunction,
        EyesFreeAction.previousSubFunction,
      };
      Iterable<int> idsOf(Iterable<EyesFreeAction> actions) => actions.map(
        (a) => CustomSemanticsAction.getIdentifier(a.semanticsAction),
      );
      expect(
        data.customSemanticsActionIds,
        unorderedEquals(
          idsOf(EyesFreeAction.values.where((a) => !subFunctionActions.contains(a))),
        ),
      );

      // Alt işlevi olan modda iki eylem daha eklenir.
      await tester.tap(find.byKey(const Key('mode_tab_market')));
      await tester.pumpAndSettle();
      expect(
        surfaceNode(tester).getSemanticsData().customSemanticsActionIds,
        unorderedEquals(idsOf(EyesFreeAction.values)),
      );
      handle.dispose();
    });

    testWidgets('"Sonraki mod" ve "Önceki mod" eylemleri modu değiştirir', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await pumpApp(tester);

      performCustom(tester, EyesFreeAction.nextMode);
      await tester.pumpAndSettle();
      expect(find.text(AppMode.lostItem.title), findsWidgets);
      expect(
        surfaceNode(tester).getSemanticsData().label,
        contains('Aktif mod: ${AppMode.lostItem.title}'),
      );

      performCustom(tester, EyesFreeAction.previousMode);
      performCustom(tester, EyesFreeAction.previousMode);
      await tester.pumpAndSettle();
      expect(find.text(AppMode.market.title), findsWidgets);
      handle.dispose();
    });

    testWidgets('ekran okuyucuda tek "iki kez dokun" mod özetini okur', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await pumpApp(tester);
      final before = tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => t.data)
          .toList();

      tester.semantics.tap(surface);
      await tester.pump(const Duration(milliseconds: 400));

      final after = tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => t.data)
          .toList();
      expect(after, isNot(equals(before)), reason: 'Özet ekrana yazılmalı');
      handle.dispose();
    });

    testWidgets('Android dokunma hedefi, etiket ve kontrast kuralları', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await pumpApp(tester);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      handle.dispose();
    });
  });

  group('TalkBack açıkken uygulama kendi sesiyle konuşmaz', () {
    testWidgets(
      'cümle durum kartının canlı bölgesine yazılır, tekrarı da okunur',
      (tester) async {
        final handle = tester.ensureSemantics();
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(accessibleNavigation: true);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
        // Sahte ses donanımı: TTS çağrılırsa kaydedilir (çağrılmamalı).
        final ttsCalls = <String>[];
        final coordinator = AudioCoordinator(
          onSpeak: (text, {required bool force}) async {
            ttsCalls.add(text);
            return SpeakOutcome.started;
          },
          onStopSpeech: () async {},
          isSpeechActive: () => false,
          onPlaySonar: (_) async {},
          onStopSonar: () async {},
        );
        await pumpApp(
          tester,
          overrides: <Override>[
            audioCoordinatorProvider.overrideWithValue(coordinator),
          ],
        );
        expect(coordinator.screenReaderActive, isTrue);

        final live = find.semantics.byPredicate(
          (node) => node.getSemanticsData().flagsCollection.isLiveRegion,
        );
        Future<String> say(String text) async {
          await coordinator.silenceAll();
          await coordinator.speak(
            text,
            priority: AudioPriority.userInteraction,
          );
          await tester.pump();
          return live.evaluate().single.getSemanticsData().label;
        }

        final first = await say('Para ve ödeme modu.');
        expect(first, 'Para ve ödeme modu.');
        // Aynı cümle: canlı bölge değişmeli ki TalkBack yeniden okusun.
        final again = await say('Para ve ödeme modu.');
        expect(again.trim(), 'Para ve ödeme modu.');
        expect(again, isNot(first));
        expect(ttsCalls, isEmpty);
        handle.dispose();
      },
    );

    testWidgets('TalkBack kapalıyken ekran okuyucu modu kapalı', (
      tester,
    ) async {
      await pumpApp(tester);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(BlindVisionHome)),
      );
      expect(
        container.read(audioCoordinatorProvider).screenReaderActive,
        isFalse,
      );
    });
  });

  group('Yazı büyütme', () {
    for (final scale in <double>[1.3, 2.0]) {
      testWidgets('sistem yazısı ${scale}x iken ana ekran taşmaz', (
        tester,
      ) async {
        await pumpApp(tester, textScale: scale);
        expect(tester.takeException(), isNull);
        for (final mode in AppMode.values) {
          await tester.tap(find.byKey(Key('mode_tab_${mode.name}')));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: mode.title);
        }
      });
    }
  });

  group('Renk kontrastı (siyah zemin)', () {
    test('metin renkleri AAA (7:1), acil kırmızısı ve kenarlıklar AA', () {
      const bg = AppColors.background;
      expect(_contrast(AppColors.text, bg), greaterThanOrEqualTo(7));
      expect(_contrast(AppColors.textSecondary, bg), greaterThanOrEqualTo(7));
      expect(_contrast(AppColors.accent, bg), greaterThanOrEqualTo(7));
      expect(_contrast(AppColors.secondary, bg), greaterThanOrEqualTo(7));
      expect(_contrast(AppColors.critical, bg), greaterThanOrEqualTo(4.5));
      expect(_contrast(AppColors.outline, bg), greaterThanOrEqualTo(3));
      expect(
        _contrast(AppColors.onAccent, AppColors.accent),
        greaterThanOrEqualTo(7),
      );
    });

    test('her modun vurgu rengi siyah zeminde en az 7:1', () {
      for (final mode in AppMode.values) {
        expect(
          _contrast(mode.accentColor, AppColors.background),
          greaterThanOrEqualTo(7),
          reason: mode.title,
        );
      }
    });

    test('tema koyu ve ana vurgu neon yeşil', () {
      final theme = buildAppTheme();
      expect(theme.brightness, Brightness.dark);
      expect(theme.colorScheme.primary, AppColors.accent);
      expect(theme.textTheme.bodyMedium!.fontSize, greaterThanOrEqualTo(17));
    });
  });
}
