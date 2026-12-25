import 'dart:io';

import 'package:blindvision/core/models/app_mode.dart';
import 'package:blindvision/features/money/domain/money_privacy.dart';
import 'package:blindvision/features/user_study/application/study_controller.dart';
import 'package:blindvision/features/user_study/data/study_store.dart';
import 'package:blindvision/features/user_study/domain/study_record.dart';
import 'package:blindvision/features/user_study/presentation/study_sheet.dart';
import 'package:blindvision/features/voice/voice_command_handler.dart';
import 'package:blindvision/main.dart';
import 'package:blindvision/ui/blind_vision_home.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _MemoryStore extends StudyStore {
  _MemoryStore([this.saved = const <StudyRecord>[]]);
  List<StudyRecord> saved;
  bool broken = false;

  @override
  Future<List<StudyRecord>> load() async => saved;
  @override
  Future<void> save(List<StudyRecord> records) async {
    if (broken) throw const FileSystemException('disk dolu');
    saved = records;
  }
}

void main() {
  late Duration now;
  void pass(int ms) => now += Duration(milliseconds: ms);

  setUp(() => now = Duration.zero);

  ProviderContainer container(StudyStore store) {
    final c = ProviderContainer(
      overrides: [studyProvider.overrideWith(() => StudyController(store: store, elapsed: () => now))],
    );
    addTearDown(c.dispose);
    return c;
  }

  group('Test Modu kaydı', () {
    test('mod, komut, yineleme ve gecikme yalnızca görev sürerken sayılır', () async {
      final store = _MemoryStore();
      final c = container(store);
      final study = c.read(studyProvider.notifier);
      study.start(StudyTask.g1a);
      expect(c.read(studyProvider).active, isNull, reason: 'katılımcı seçilmeden görev başlamaz');

      study
        ..selectParticipant('K3')
        ..modeChanged()
        ..commandHeard('findLostItem:şişe');
      pass(5000);
      study.start(StudyTask.g1a);
      pass(1000);
      study.commandHeard('findLostItem:şişe');
      pass(400);
      study
        ..responseStarted()
        ..responseStarted();
      pass(2000);
      study
        ..modeChanged()
        ..commandNotHeard()
        ..commandHeard('findLostItem:şişe');
      pass(600);
      study.responseStarted();
      pass(8000);
      study.stop();
      pass(30000);
      study
        ..modeChanged()
        ..commandHeard('repeatLast');
      await study.save(StudyOutcome.assisted, helpCount: 1, criticalErrors: 1);

      final r = store.saved.single;
      expect((r.participant, r.order, r.start, r.end, r.seconds), ('K3', 1, 5.0, 17.0, 12.0));
      expect((r.commands, r.retries, r.modeChanges, r.notHeard, r.meanLatencyMs), (2, 1, 1, 1, 500));
      expect((r.outcome, r.helpCount, r.criticalErrors), (StudyOutcome.assisted, 1, 1));
      expect(c.read(studyProvider).active, isNull);
    });

    test('yanlışlıkla durdurulan görev kesintisiz sürer; vazgeçilen kaydedilmez', () async {
      final store = _MemoryStore();
      final study = container(store).read(studyProvider.notifier)
        ..selectParticipant('K1')
        ..start(StudyTask.g0b);
      pass(2000);
      study.stop();
      pass(1000);
      study.resume();
      pass(2000);
      study.stop();
      await study.save(StudyOutcome.independent);
      expect(store.saved.single.seconds, 5);

      study
        ..start(StudyTask.g0c)
        ..stop()
        ..discard();
      expect(store.saved, hasLength(1));
    });

    test('uygulama yeniden açılınca süre kaldığı yerden sürer, eski kayıt kaybolmaz', () async {
      const old = StudyRecord(
        participant: 'K1', order: 1, task: StudyTask.g0b, start: 10, end: 40, outcome: StudyOutcome.independent, //
      );
      final store = _MemoryStore(<StudyRecord>[old]);
      final study = container(store).read(studyProvider.notifier);
      await study.load();
      study
        ..selectParticipant('K1')
        ..start(StudyTask.g1a);
      pass(3000);
      study.stop();
      await study.save(StudyOutcome.independent);
      expect(store.saved.map((r) => (r.order, r.start, r.end)), <(int, double, double)>[(1, 10, 40), (2, 40, 43)]);
    });

    test('dosyaya yazılamazsa kayıt bellekte kalır ve bildirilir', () async {
      final store = _MemoryStore()..broken = true;
      final c = container(store);
      final study = c.read(studyProvider.notifier)
        ..selectParticipant('K1')
        ..start(StudyTask.g0b)
        ..stop();
      await study.save(StudyOutcome.independent);
      expect(c.read(studyProvider).storageFailed, isTrue);
      expect(c.read(studyProvider).records, hasLength(1));
    });
  });

  test('CSV ve JSON: istenen sütunlar var; tarih, saat, ad ve söz yok', () async {
    final dir = await Directory.systemTemp.createTemp('study');
    addTearDown(() => dir.delete(recursive: true));
    final store = StudyStore(directory: () async => dir);
    const record = StudyRecord(
      participant: 'K2', order: 3, task: StudyTask.g2c, start: 61.26, end: 90, //
      outcome: StudyOutcome.notCompleted, retries: 2, modeChanges: 1, meanLatencyMs: 740, criticalErrors: 1,
    );
    await store.save(<StudyRecord>[record]);
    final folder = await store.folder();
    final csv = await File('${folder.path}/test_kayitlari.csv').readAsString();
    final json = await File('${folder.path}/test_kayitlari.json').readAsString();
    for (final column in <String>[
      'katilimci_kodu', 'task_id', 'baslangic_ts', 'bitis_ts', 'mod_gecisleri', 'yeniden_deneme', //
      'basari_durumu', 'ortalama_gecikme_ms',
    ]) {
      expect(csv.split('\n').first, contains(column));
      expect(json, contains('"$column"'));
    }
    expect(csv.split('\n')[1], 'K2,3,G2C,61.3,90.0,28.7,0,0,2,1,0,0,740,1,0');
    final year = '${DateTime.now().year}';
    expect(csv + json, isNot(anyOf(contains(year), contains('tarih'), contains('saat'))));
    expect((await store.load()).single.toJson(), record.toJson());
    expect(folder.listSync(), hasLength(2), reason: 'geçici dosya kalmaz');
  });

  group('Ekran', () {
    void bigScreen(WidgetTester tester) {
      tester.view
        ..physicalSize = const Size(1200, 5000)
        ..devicePixelRatio = 2;
      addTearDown(tester.view.reset);
    }

    testWidgets('sayfa: kod seç, görevi başlat, bitir, sonucu gir, kaydet', (tester) async {
      bigScreen(tester);
      final store = _MemoryStore();
      final c = container(store);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: const MaterialApp(
            home: Scaffold(body: StudySheet(checks: <String, bool>{'Kulaklık bağlı': false})),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(find.byKey(const Key('task_G1A'))).onPressed, isNull);
      await tester.tap(find.byKey(const Key('participant_K4')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('task_G1A')));
      await tester.pumpAndSettle();
      pass(7500);
      await tester.tap(find.byKey(const Key('study_stop')));
      await tester.pumpAndSettle();
      expect(find.text('Süre: 7.5 saniye'), findsOneWidget);
      expect(tester.widget<FilledButton>(find.byKey(const Key('study_save'))).onPressed, isNull);
      await tester.tap(find.byKey(const Key('outcome_1')));
      await tester.tap(find.byKey(const Key('add_yardim')));
      await tester.tap(find.byKey(const Key('add_ret')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('study_save')));
      await tester.pumpAndSettle();
      final r = store.saved.single;
      expect((r.participant, r.seconds, r.outcome, r.helpCount, r.safeRefusals), ('K4', 7.5, StudyOutcome.assisted, 1, 1));
      expect(find.text('G1A  Şişeyi bulma  (yapıldı)'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('ana ekran: bitirme düğmesi yalnızca görev sürerken görünür, mod geçişi sayılır', (tester) async {
      bigScreen(tester);
      await tester.pumpWidget(const BlindVisionApp(autoStartPlatformServices: false));
      final c = ProviderScope.containerOf(tester.element(find.byType(BlindVisionHome)));
      const finish = Key('btn_study_finish');
      expect(find.byKey(finish), findsNothing);
      c.read(studyProvider.notifier)
        ..selectParticipant('K1')
        ..start(StudyTask.g0b);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('mode_tab_market')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(finish));
      await tester.pumpAndSettle();
      expect(find.text('G0B: Market moduna geçme'), findsOneWidget);
      expect(c.read(studyProvider).active!.end, isNotNull);
    });

    testWidgets('tutar varsayılan olarak yazılır, gizli modda ekrana yazılmaz', (tester) async {
      await tester.pumpWidget(const BlindVisionApp(autoStartPlatformServices: false));
      final home = tester.state(find.byType(BlindVisionHome)) as VoiceCommandActions;
      await tester.tap(find.byKey(const Key('mode_tab_money')));
      await tester.pumpAndSettle();
      home.showStatus('Toplam 60 lira.');
      await tester.pumpAndSettle();
      expect(find.text('Toplam 60 lira.'), findsOneWidget);

      await home.setAmountVoice(AmountVoice.private);
      home.showStatus('Toplam 70 lira. 1 adet 50 lira, 1 adet 20 lira.');
      await tester.pumpAndSettle();
      expect(find.text('Tutar gizli.'), findsOneWidget);
      expect(find.textContaining('70 lira'), findsNothing);

      await home.setAmountVoice(AmountVoice.aloud);
      home.showStatus('Toplam 70 lira.');
      await tester.pumpAndSettle();
      expect(find.text('Toplam 70 lira.'), findsOneWidget);
      expect(AppMode.money.spokenAnnouncement, isNotEmpty);
    });
  });
}
