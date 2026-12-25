import 'dart:async';

import 'package:blindvision/core/engines/voice_command_router.dart';
import 'package:blindvision/core/models/app_mode.dart';
import 'package:blindvision/features/reminder/application/medication_reminder_controller.dart';
import 'package:blindvision/features/reminder/domain/medication_command.dart';
import 'package:blindvision/features/reminder/domain/medication_command_parser.dart';
import 'package:blindvision/features/reminder/domain/medication_plan.dart';
import 'package:blindvision/services/platform/medication_alarm_platform.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakePlatform implements MedicationAlarmPlatform {
  String? stored;
  String? ringingSlot;
  bool failSave = false;
  AlarmHealth health = const AlarmHealth();

  @override
  Future<({String? plan, String? ringingSlot})> load() async =>
      (plan: stored, ringingSlot: ringingSlot);
  @override
  Future<AlarmHealth> save(String planJson) async {
    if (failSave) throw StateError('disk dolu');
    stored = planJson;
    return health;
  }

  @override
  Future<void> silence() async {}
  @override
  Future<void> defer() async {}
  @override
  Stream<bool> get ringing => const Stream<bool>.empty();
  @override
  Future<void> dispose() async {}
}

const _inMode = ReminderVoiceContext(modeActive: true);

/// Cümleyi yönlendiriciden geçirip kısa bir metne çevirir.
String _read(String text, {ReminderVoiceContext reminder = _inMode}) {
  final cmd = VoiceCommandRouter.parse(text, reminder: reminder);
  if (cmd.type != VoiceCommandType.medication) {
    return cmd.type == VoiceCommandType.switchMode
        ? 'mod:${cmd.targetMode!.name}'
        : cmd.type.name;
  }
  String slots(Iterable<DaySlot> s) => s.map((e) => e.name).join('+');
  return switch (cmd.medication!) {
    SetMedication(
      :final slots,
      :final names,
      :final window,
      :final invalidWindow,
      :final edit,
    ) =>
      '${edit ? 'değiştir' : 'ekle'}|${slots.map((e) => e.name).join('+')}|${names.join('+')}|'
          '${invalidWindow ? 'geçersiz' : window ?? ''}',
    MarkTaken(:final slot, :final names) =>
      'içti|${slot?.name ?? ''}|${names.join('+')}',
    UndoTaken(:final slot) => 'içmedi|${slot?.name ?? ''}',
    ListMedications(slots: final s, :final browse, :final everything) =>
      '${browse ? 'listele' : 'oku'}|${everything ? 'hepsi' : slots(s)}',
    RemoveMedication(slots: final s, :final names, :final everything) =>
      'sil|${slots(s)}|${names.join('+')}|$everything',
    CancelEntry() => 'vazgeç',
  };
}

void main() {
  group('Söylenen ilaç cümlesi', () {
    const inMode = <String, String>{
      // İlaç + vakit
      'sabah aspirin': 'ekle|morning|aspirin|',
      'Sabah aspirin içeceğim': 'ekle|morning|aspirin|',
      'sabahları aspirin ve parol içiyorum': 'ekle|morning|aspirin+parol|',
      'akşam tansiyon ilacı': 'ekle|evening|tansiyon ilacı|',
      'akşam tansiyon ilacımı içeceğim': 'ekle|evening|tansiyon ilacı|',
      'öğlen demir hapı': 'ekle|noon|demir hapı|',
      'öğle vakti D vitamini ekle': 'ekle|noon|d vitamini|',
      'sabah öğle akşam antibiyotik': 'ekle|morning+noon+evening|antibiyotik|',
      'sabah ilacım Coraspin': 'ekle|morning|coraspin|',
      // Saat aralığı
      'sabah 8 ile 10 arası aspirin': 'ekle|morning|aspirin|8 ile 10 arası',
      'sabah 8-10 arası aspirin': 'ekle|morning|aspirin|8 ile 10 arası',
      "sabah 8'den 9'a kadar aspirin": 'ekle|morning|aspirin|8 ile 9 arası',
      'sabah sekiz ile dokuz arası aspirin': 'ekle|morning|aspirin|8 ile 9 arası',
      'sabah sekizden dokuza kadar aspirin': 'ekle|morning|aspirin|8 ile 9 arası',
      'akşam 8 ile 9 arası': 'ekle|evening||20 ile 21 arası',
      'akşam 19.30 ile 20.30 arasında parol': 'ekle|evening|parol|19:30 ile 20:30 arası',
      'akşam yedi buçuk ile dokuz arası parol': 'ekle|evening|parol|19:30 ile 21 arası',
      'akşam 7 buçuk 9 arası parol': 'ekle|evening|parol|19:30 ile 21 arası',
      'öğle 12 ile 2 arası vitamin': 'ekle|noon|vitamin|12 ile 14 arası',
      'öğle on iki ile bir arası vitamin': 'ekle|noon|vitamin|12 ile 13 arası',
      'sabah saatini 7 9 arası yap': 'değiştir|morning||7 ile 9 arası',
      "sabah saat 8'de aspirin": 'ekle|morning|aspirin|8 ile 9 arası',
      'akşam 11 ile 1 arası parol': 'ekle|evening|parol|geçersiz',
      // Eksik bilgi
      'sabah': 'ekle|morning||',
      'aspirin': 'ekle||aspirin|',
      'tansiyon ilacı': 'ekle||tansiyon ilacı|',
      // İçildi / içilmedi
      'içtim': 'içti||',
      'ilacımı içtim': 'içti||',
      'ilaçlarımı aldım': 'içti||',
      'sabah ilacımı içtim': 'içti|morning|',
      'bu sabah ilacımı içtim': 'içti|morning|',
      'aspirini içtim': 'içti||aspirini',
      'içmedim': 'içmedi|',
      'sabah ilacımı içmeyi unuttum': 'içmedi|morning',
      // Soru, asla "içildi" sayılmaz
      'içtim mi': 'oku|',
      'sabah ilacımı içtim mi': 'oku|morning',
      'ilaçlarım neler': 'oku|',
      'ilaçlarımı oku': 'oku|',
      'ilaçlarım': 'oku|',
      'akşam hangi ilacı içeceğim': 'oku|evening',
      // Listeleme
      'ilaçlarımı listele': 'listele|',
      'ilaçları listele': 'listele|',
      'ilaç listem': 'listele|',
      'listele': 'listele|',
      'sabah ilaçlarımı listele': 'listele|morning',
      // Listeden değiştirme
      'demir ilacı 8 ile 10 arası': 'ekle||demir ilacı|8 ile 10 arası',
      'demir ilacını 8 ile 10 arası yap': 'değiştir||demir ilacı|8 ile 10 arası',
      'demir ilacının saatini değiştir': 'değiştir||demir ilacı|',
      'demir ilacının zamanını değiştir': 'değiştir||demir ilacı|',
      'saatini değiştir': 'değiştir|||',
      'demir ilacını akşama al': 'değiştir|evening|demir ilacı|',
      'demir ilacını akşama taşı': 'değiştir|evening|demir ilacı|',
      'akşam aspirin al': 'ekle|evening|aspirin|',
      'ikincinin saatini 8 ile 10 yap': 'değiştir||#2|8 ile 10 arası',
      'birinciyi sil': 'sil||#1|false',
      '2. ilacı sil': 'sil||#2|false',
      '1.yi sil': 'sil||#1|false',
      '3 numarayı sil': 'sil||#3|false',
      'sil': 'sil|||false',
      // Silme
      'sabah aspirini sil': 'sil|morning|aspirini|false',
      'aspirin sil': 'sil||aspirin|false',
      'akşam ilaçlarını sil': 'sil|evening||false',
      'bütün ilaçları sil': 'sil|||true',
      // Hatırlatıcı modundayken de diğer komutlar çalışır
      'market modu': 'mod:market',
      'para sayma': 'mod:money',
      'önceki mod': 'previousMode',
      'neredeyim': 'readLocation',
      'feneri aç': 'torchOn',
      'çantamı bul': 'findLostItem',
      'beni en yakın eczaneye götür': 'navigateToDestination',
      'hangi moddayım': 'whichMode',
    };
    inMode.forEach((text, expected) {
      test('hatırlatıcı modunda "$text"', () => expect(_read(text), expected));
    });

    const elsewhere = <String, String>{
      'hatırlatıcı': 'mod:reminder',
      'hatırlatıcı modu': 'mod:reminder',
      'ilaç hatırlatıcıya geç': 'mod:reminder',
      'hatırlatma modu': 'mod:reminder',
      'ilaç modu': 'mod:market',
      'sabah 8 ile 10 arası aspirin ilacı': 'ekle|morning|aspirin ilacı|8 ile 10 arası',
      'sabah ilacımı içtim': 'içti|morning|',
      'içtim': 'içti||',
      'ilaçlarım neler': 'oku|',
      'ilaçlarımı listele': 'listele|',
      'listele': 'askSceneAssistant',
      // İlaçla ilgisi olmayan cümleler ilaç kaydı açmaz
      'çay içtim': 'askSceneAssistant',
      'çantamı aldım': 'askSceneAssistant',
      'akşam': 'askSceneAssistant',
      'aspirin': 'askSceneAssistant',
      'ilacım nerede': 'findLostItem',
      'ilaç kutumu kaybettim': 'findLostItem',
      'ilacın son kullanma tarihi ne': 'askSceneAssistant',
      'bu ilaç ne': 'askSceneAssistant',
      'akşam eczaneye götür': 'navigateToDestination',
    };
    elsewhere.forEach((text, expected) {
      test('başka modda "$text"', () {
        expect(_read(text, reminder: const ReminderVoiceContext()), expected);
      });
    });

    test('soru sorulduğunda "tansiyon ilacı" eşya araması değil cevaptır', () {
      const waiting = ReminderVoiceContext(
        awaitingAnswer: true,
        awaitedSlot: DaySlot.evening,
      );
      expect(_read('tansiyon ilacı', reminder: waiting), 'ekle||tansiyon ilacı|');
      expect(_read('8 ile 9 arası', reminder: waiting), 'ekle|||20 ile 21 arası');
      expect(_read('vazgeç', reminder: waiting), 'vazgeç');
    });

    test('komut listesinde diğer tahminlerden ilaç kaydı açılmaz', () {
      expect(
        VoiceCommandRouter.chooseBest('bu ne', <String>['sabah ilacımı içtim']),
        'bu ne',
      );
    });

    test('benzer adlı ilaçlar karışmaz', () {
      bool same(String a, String b) => MedicationCommandParser.sameMedicine(a, b);
      expect(same('aspirini', 'aspirin'), isTrue);
      expect(same('tansiyon hapı', 'tansiyon ilacı'), isTrue);
      expect(same('aspirin', '2 tane aspirin'), isTrue);
      expect(same('vitamin d', 'vitamin c'), isFalse);
      expect(same('parol', 'aspirin'), isFalse);
    });
  });

  group('Hatırlatıcı kuralları', () {
    late _FakePlatform platform;
    late DateTime now;
    late MedicationReminderController reminder;

    setUp(() {
      platform = _FakePlatform();
      now = DateTime(2026, 12, 25, 7);
      reminder = MedicationReminderController(
        platform: platform,
        clock: () => now,
      );
    });

    var inReminderMode = true;
    setUp(() => inReminderMode = true);

    Future<String> say(String text) async {
      final cmd = VoiceCommandRouter.parse(
        text,
        reminder: ReminderVoiceContext(
          modeActive: inReminderMode || reminder.hasSelection,
          awaitingAnswer: reminder.isAwaitingAnswer,
          awaitedSlot: reminder.awaitedSlot,
        ),
      );
      expect(cmd.type, VoiceCommandType.medication, reason: text);
      return reminder.handle(cmd.medication!);
    }

    MedicationPlan saved() => MedicationPlan.fromJson(platform.stored);
    List<String> meds(DaySlot s) =>
        saved()[s].medicines.map((m) => m.name).toList();

    test('ilaç ve aralık kaydedilir, geri okunur', () async {
      final reply = await say('sabah 8 ile 10 arası aspirin ve parol');
      expect(reply, contains('Sabah: aspirin ve parol'));
      expect(reply, contains('8 ile 10 arası'));
      expect(reply, isNot(contains('yarın')));
      expect(meds(DaySlot.morning), <String>['aspirin', 'parol']);
      expect(saved()[DaySlot.morning].window, const TimeWindow(480, 600));
      expect(meds(DaySlot.evening), isEmpty);
    });

    test('adım adım: vakit, sonra ilaç', () async {
      expect(await say('akşam'), contains('hangi ilacı'));
      expect(platform.stored, isNull);
      await say('tansiyon ilacı');
      expect(meds(DaySlot.evening), <String>['tansiyon ilacı']);
      expect(reminder.isAwaitingAnswer, isFalse);
    });

    test('adım adım: ilaç, sonra vakit; saat akşama göre çevrilir', () async {
      expect(await say('8 ile 9 arası aspirin'), contains('hangi vakit'));
      await say('akşam');
      expect(meds(DaySlot.evening), <String>['aspirin']);
      expect(saved()[DaySlot.evening].window, const TimeWindow(20 * 60, 21 * 60));
    });

    test('yarım kalan kayıt 2 dakika sonra unutulur; vazgeçilebilir', () async {
      await say('akşam');
      now = now.add(const Duration(minutes: 3));
      expect(reminder.isAwaitingAnswer, isFalse);
      await say('akşam');
      expect(await say('vazgeç'), contains('Tamam'));
      expect(reminder.isAwaitingAnswer, isFalse);
    });

    test('aynı ilaç iki kez eklenmez, saat sonradan değişir', () async {
      await say('sabah aspirin');
      await say('sabah aspirin');
      await say('sabah 7 ile 9 arası');
      expect(meds(DaySlot.morning), <String>['aspirin']);
      expect(saved()[DaySlot.morning].window, const TimeWindow(420, 540));
    });

    test('birden çok vakit için tek aralık kabul edilmez', () async {
      final reply = await say('sabah akşam 8 ile 9 arası aspirin');
      expect(reply, contains('ayrı söyle'));
      expect(platform.stored, isNull);
    });

    test('vakit geçtiyse ilk alarmın yarın olduğu söylenir', () async {
      now = DateTime(2026, 12, 25, 12);
      expect(await say('sabah aspirin'), contains('İlk alarm yarın'));
    });

    test('"içtim" başlamış vaktin ilaçlarını işaretler', () async {
      await say('sabah aspirin');
      await say('öğle parol');
      now = DateTime(2026, 12, 25, 9);
      expect(await say('içtim'), contains('Sabah'));
      expect(saved()[DaySlot.morning].pendingOn(now), isEmpty);
      expect(saved()[DaySlot.noon].pendingOn(now), <String>['parol']);
      // Ertesi gün yeniden sorulur.
      expect(
        saved()[DaySlot.morning].pendingOn(DateTime(2026, 12, 26)),
        <String>['aspirin'],
      );
    });

    test('çalan alarmın vakti önceliklidir', () async {
      await say('sabah aspirin');
      await say('öğle parol');
      now = DateTime(2026, 12, 25, 12, 5);
      platform.ringingSlot = 'morning';
      expect(await say('içtim'), contains('aspirin'));
      expect(saved()[DaySlot.noon].pendingOn(now), <String>['parol']);
    });

    test('gündüz erken saatte hangi vakit olduğu belirsizse sorulur', () async {
      now = DateTime(2026, 12, 25, 11);
      await say('akşam parol');
      expect(await say('içtim'), contains('Hangi vaktin'));
      expect(saved()[DaySlot.evening].taken, isEmpty);
    });

    test('adı söylenen ilaç işaretlenir, kalan söylenir', () async {
      await say('sabah aspirin ve parol');
      now = DateTime(2026, 12, 25, 9);
      expect(await say('aspirini içtim'), contains('Kalan: parol'));
      expect(saved()[DaySlot.morning].pendingOn(now), <String>['parol']);
      expect(await say('vitamini içtim'), contains('bulamadım'));
      expect(saved()[DaySlot.morning].pendingOn(now), <String>['parol']);
    });

    test('benzer iki ilaçtan hangisi olduğu sorulur', () async {
      await say('sabah c vitamini ve d vitamini');
      now = DateTime(2026, 12, 25, 9);
      expect(await say('vitamini içtim'), contains('Birden çok ilaç'));
      expect(saved()[DaySlot.morning].taken, isEmpty);
    });

    test('"içtim mi" işaretlemez; "içmedim" geri alır', () async {
      await say('sabah aspirin');
      now = DateTime(2026, 12, 25, 9);
      expect(await say('sabah ilacımı içtim mi'), contains('henüz içilmedi'));
      expect(saved()[DaySlot.morning].taken, isEmpty);
      await say('içtim');
      expect(await say('sabah ilacımı içtim mi'), contains('aspirin içildi'));
      await say('içmedim');
      expect(saved()[DaySlot.morning].pendingOn(now), <String>['aspirin']);
    });

    test('silme yalnızca söyleneni siler', () async {
      await say('sabah aspirin ve parol');
      await say('akşam aspirin');
      await say('sabah aspirini sil');
      expect(meds(DaySlot.morning), <String>['parol']);
      expect(meds(DaySlot.evening), <String>['aspirin']);
      expect(await say('vitamin sil'), contains('bulamadım'));
      await say('bütün ilaçları sil');
      expect(saved().isEmpty, isTrue);
    });

    test('kayıt yazılamazsa "kaydettim" denmez', () async {
      platform.failSave = true;
      final reply = await say('sabah aspirin');
      expect(reply, contains('kaydedilemedi'));
      expect(reminder.plan.isEmpty, isTrue);
    });

    test('bozuk kayıt üzerine yazılmaz', () async {
      platform.stored = '{bozuk';
      expect(await say('sabah aspirin'), contains('okunamadı'));
      expect(platform.stored, '{bozuk');
    });

    test('alarm sesi kapalıysa uyarılır', () async {
      platform.health = const AlarmHealth(volumePercent: 0);
      expect(await say('sabah aspirin'), contains('alarm sesi kapalı'));
    });

    test('alarm ekranından yapılan işaretleme görülür', () async {
      await say('sabah aspirin');
      final p = saved();
      platform.stored = p
          .withSlot(
            DaySlot.morning,
            p[DaySlot.morning].copyWith(
              takenDate: '2026-12-25',
              taken: <String>['aspirin'],
            ),
          )
          .toJson();
      await reminder.refresh();
      expect(reminder.summary(), contains('aspirin içildi'));
    });

    group('Listele, seç, değiştir, sil', () {
      setUp(() async {
        await say('sabah 7 ile 9 arası demir ilacı');
        await say('sabah parol');
        await say('akşam parol');
      });

      TimeWindow windowOf(DaySlot slot, String name) {
        final p = saved()[slot];
        return p.windowOf(p.medicines.firstWhere((m) => m.name == name));
      }

      test('üç vakti sorar, seçilen vaktin ilaçlarını numarayla okur', () async {
        final question = await say('ilaçlarımı listele');
        expect(question, contains('Sabah: 2 ilaç. Öğle: boş. Akşam: 1 ilaç.'));
        expect(question, contains('sabah, öğle veya akşam'));
        final list = await say('sabah');
        expect(list, contains('1: demir ilacı, 7 ile 9 arası'));
        expect(list, contains('2: parol'));
        // Liste açıkken başka vakit söylenince o listelenir, kayıt açılmaz.
        expect(await say('akşam'), contains('1: parol'));
        expect(reminder.isAwaitingAnswer, isFalse);
      });

      test('boş vakit seçilince yeniden sorulur; "hepsi" hepsini okur', () async {
        await say('ilaçlarımı listele');
        expect(await say('öğle'), contains('kayıtlı ilacın yok'));
        final all = await say('hepsi');
        expect(all, allOf(contains('Sabah'), contains('Akşam')));
      });

      test('yalnızca seçilen ilacın saati değişir', () async {
        await say('ilaçlarımı listele');
        await say('sabah');
        final reply = await say('parol 9 ile 10 arası');
        expect(reply, startsWith('Değiştirdim.'));
        expect(reply, isNot(contains('demir')));
        expect(windowOf(DaySlot.morning, 'parol'), const TimeWindow(540, 600));
        expect(windowOf(DaySlot.morning, 'demir ilacı'), const TimeWindow(420, 540));
        expect(windowOf(DaySlot.evening, 'parol'), const TimeWindow(1140, 1260));
        expect(meds(DaySlot.morning), <String>['demir ilacı', 'parol']);
      });

      test('akşam listesinde söylenen saat akşama göre anlaşılır', () async {
        await say('akşam ilaçlarımı listele');
        await say('parol 8 ile 10 arası');
        expect(windowOf(DaySlot.evening, 'parol'), const TimeWindow(1200, 1320));
        expect(windowOf(DaySlot.morning, 'parol'), const TimeWindow(420, 540));
      });

      test('numarayla: "ikincinin saatini değiştir", sonra saat', () async {
        await say('sabah ilaçlarımı listele');
        expect(await say('ikincinin saatini değiştir'), contains('parol şu an 7 ile 9'));
        await say('10 ile 11 arası');
        expect(windowOf(DaySlot.morning, 'parol'), const TimeWindow(600, 660));
        expect(windowOf(DaySlot.morning, 'demir ilacı'), const TimeWindow(420, 540));
      });

      test('adını söyleyip seçme, sonra yalnızca saat veya "sil"', () async {
        await say('sabah ilaçlarımı listele');
        expect(await say('demir ilacı'), contains('7 ile 9 arası'));
        await say('8 ile 10 arası');
        expect(windowOf(DaySlot.morning, 'demir ilacı'), const TimeWindow(480, 600));
        expect(windowOf(DaySlot.morning, 'parol'), const TimeWindow(420, 540));
        await say('sil');
        expect(meds(DaySlot.morning), <String>['parol']);
      });

      test('yalnızca saat söylenir ve birden çok ilaç varsa sorulur', () async {
        await say('sabah ilaçlarımı listele');
        final before = platform.stored;
        expect(await say('9 ile 10 arası'), contains('Hangi ilacın saati'));
        expect(platform.stored, before);
        await say('parol');
        expect(windowOf(DaySlot.morning, 'parol'), const TimeWindow(540, 600));
        expect(windowOf(DaySlot.morning, 'demir ilacı'), const TimeWindow(420, 540));
      });

      test('listelenen vakitten siler, diğer vakitteki aynı ilaca dokunmaz', () async {
        await say('ilaçlarımı listele');
        await say('sabah');
        await say('parolü sil');
        expect(meds(DaySlot.morning), <String>['demir ilacı']);
        expect(meds(DaySlot.evening), <String>['parol']);
      });

      test('bir silmeden sonra numaralar okunan listeye göre kalır', () async {
        await say('sabah vitamin');
        await say('sabah ilaçlarımı listele');
        await say('birinciyi sil');
        await say('ikinciyi sil');
        expect(meds(DaySlot.morning), <String>['vitamin']);
        expect(await say('dokuzuncu ilacı sil'), contains('bulamadım'));
        expect(await say('7 numarayı sil'), contains('numarada bir ilaç yok'));
        expect(meds(DaySlot.morning), <String>['vitamin']);
      });

      test('liste yokken numara kabul edilmez', () async {
        now = now.add(const Duration(minutes: 5));
        expect(await say('birinciyi sil'), contains('Önce ilaçlarımı listele'));
        expect(meds(DaySlot.morning), hasLength(2));
      });

      test('başka modda da liste açıkken kısa cümleler çalışır', () async {
        inReminderMode = false;
        await say('ilaçlarımı listele');
        await say('sabah');
        await say('ikinciyi sil');
        expect(meds(DaySlot.morning), <String>['demir ilacı']);
      });

      test('başka vakte taşınır; bugün içildiyse yeniden hatırlatılmaz', () async {
        now = DateTime(2026, 12, 25, 8);
        await say('demir ilacını içtim');
        await say('sabah ilaçlarımı listele');
        final reply = await say('demir ilacını akşama al');
        expect(reply, startsWith('Taşıdım.'));
        expect(meds(DaySlot.morning), <String>['parol']);
        expect(meds(DaySlot.evening), <String>['parol', 'demir ilacı']);
        expect(saved()[DaySlot.evening].pendingOn(now), <String>['parol']);
      });

      test('"içtim" aynı vaktin daha geç saatli ilacını işaretlemez', () async {
        await say('sabah parol 10 ile 11 arası yap');
        now = DateTime(2026, 12, 25, 8);
        expect(await say('içtim'), contains('Kalan: parol'));
        expect(saved()[DaySlot.morning].pendingOn(now), <String>['parol']);
      });

      test('vaktin tamamının saati birlikte değişir', () async {
        await say('sabah parol 10 ile 11 arası yap');
        await say('sabah 8 ile 9 arası');
        expect(windowOf(DaySlot.morning, 'parol'), const TimeWindow(480, 540));
        expect(windowOf(DaySlot.morning, 'demir ilacı'), const TimeWindow(480, 540));
      });
    });

    test('eski biçimdeki kayıt (ilaca özel saat yok) okunur', () {
      final p = MedicationPlan.fromJson(
        '{"v":1,"slots":{"morning":{"label":"Sabah","start":420,"end":540,"windowSetAt":1,"meds":[{"name":"deneme","addedAt":1}],"takenDate":"","taken":[]}}}',
      )[DaySlot.morning];
      expect(p.windowOf(p.medicines.single), const TimeWindow(420, 540));
    });

    test('ilaç yokken özet nasıl ekleneceğini söyler', () {
      expect(reminder.summary(), MedicationReminderController.emptyMessage);
    });
  });

  test('hatırlatıcı beşinci moddur', () {
    expect(AppMode.values.last, AppMode.reminder);
  });
}
