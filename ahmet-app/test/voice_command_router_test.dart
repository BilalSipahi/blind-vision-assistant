import 'package:blindvision/core/engines/voice_command_router.dart';
import 'package:blindvision/core/models/app_mode.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('"sonuncuyu sil" ilaç listesinde para sayımını bozmaz', () {
    expect(
      VoiceCommandRouter.parse('Sonuncuyu sil').type,
      VoiceCommandType.moneyUndoLast,
    );
    const reminder = ReminderVoiceContext(modeActive: true);
    expect(
      VoiceCommandRouter.parse('Sonuncuyu sil', reminder: reminder).type,
      VoiceCommandType.medication,
    );
    expect(
      VoiceCommandRouter.parse('Son parayı sil', reminder: reminder).type,
      VoiceCommandType.moneyUndoLast,
    );
  });

  group('VoiceCommandRouter (%100 Gözsüz Merkezi Türkçe Sesli Komut Motoru)', () {
    test('navigasyon ve konum komutlarını harita ekranına gerek kalmadan ayrıştırır', () {
      final pharmacy = VoiceCommandRouter.parse('En yakın eczaneye götür');
      expect(pharmacy.type, VoiceCommandType.navigateToDestination);
      expect(pharmacy.destination, 'en yakın eczane');

      final taksim = VoiceCommandRouter.parse("Beni Taksim'e götür");
      expect(taksim.type, VoiceCommandType.navigateToDestination);
      expect(taksim.destination, 'Taksim');

      final where = VoiceCommandRouter.parse('Şu an neredeyim?');
      expect(where.type, VoiceCommandType.readLocation);
    });

    test('ESP32 USB, Bluetooth ve bağlantı durumu komutlarını ayar menüsü olmadan ayrıştırır', () {
      expect(
        VoiceCommandRouter.parse('Sensöre bağlan').type,
        VoiceCommandType.connectSensorAuto,
      );
      expect(
        VoiceCommandRouter.parse('USB bağla').type,
        VoiceCommandType.connectUsb,
      );
      expect(
        VoiceCommandRouter.parse('USB kapat').type,
        VoiceCommandType.disconnectUsb,
      );
      expect(
        VoiceCommandRouter.parse('Bluetooth bağla').type,
        VoiceCommandType.connectBluetooth,
      );
      expect(
        VoiceCommandRouter.parse('Bluetooth kapat').type,
        VoiceCommandType.disconnectBluetooth,
      );
      expect(
        VoiceCommandRouter.parse('Sensörü kapat').type,
        VoiceCommandType.disconnectSensors,
      );
      expect(
        VoiceCommandRouter.parse('Bağlantı durumu').type,
        VoiceCommandType.reportConnectionStatus,
      );
    });

    test('3B ses testi, sonar, susturma, mod seçimi ve yardım komutlarını tanır', () {
      expect(
        VoiceCommandRouter.parse('Ses testi yap').type,
        VoiceCommandType.runAudioTest,
      );
      expect(
        VoiceCommandRouter.parse('Sonarı kapat').type,
        VoiceCommandType.toggleSonarOff,
      );
      expect(
        VoiceCommandRouter.parse('Sonarı aç').type,
        VoiceCommandType.toggleSonarOn,
      );
      expect(
        VoiceCommandRouter.parse('Sus').type,
        VoiceCommandType.pauseAssistant,
      );
      expect(
        VoiceCommandRouter.parse('Devam et').type,
        VoiceCommandType.resumeAssistant,
      );
      expect(
        VoiceCommandRouter.parse('Yardım').type,
        VoiceCommandType.readHelp,
      );

      // Eski mod adları yeni modlara yönlenir
      final detailed = VoiceCommandRouter.parse('Detaylı moda geç');
      expect(detailed.type, VoiceCommandType.switchMode);
      expect(detailed.targetMode, AppMode.freeWalk);

      final ocr = VoiceCommandRouter.parse('İlaç modu');
      expect(ocr.type, VoiceCommandType.switchMode);
      expect(ocr.targetMode, AppMode.market);

      final money = VoiceCommandRouter.parse('Para tanıma modu');
      expect(money.type, VoiceCommandType.switchMode);
      expect(money.targetMode, AppMode.money);
    });

    test('4 yeni modun sesli komutları ve eski adların yönlendirmesi', () {
      final cases = <String, AppMode>{
        'Yürüyüş modu': AppMode.freeWalk,
        'Serbest yürüyüşe geç': AppMode.freeWalk,
        'Nesne modu': AppMode.freeWalk,
        'Kayıp eşya moduna geç': AppMode.lostItem,
        'Para modu': AppMode.money,
        'Ödeme moduna geç': AppMode.money,
        'Market modu': AppMode.market,
        'Market moduna geç': AppMode.market,
        'Metin modu': AppMode.market,
        'İlaç moduna geç': AppMode.market,
      };
      cases.forEach((spoken, mode) {
        final cmd = VoiceCommandRouter.parse(spoken);
        expect(cmd.type, VoiceCommandType.switchMode, reason: spoken);
        expect(cmd.targetMode, mode, reason: spoken);
      });
    });

    test('"en yakın market" mod değil navigasyon komutu olarak kalır', () {
      final cmd = VoiceCommandRouter.parse('Beni en yakın markete götür');
      expect(cmd.type, VoiceCommandType.navigateToDestination);
      expect(cmd.destination, 'en yakın market');
      expect(cmd.targetMode, isNull);
    });

    test('"markete git" de yol tarifi sayılır; "markete geç" mod değiştirir', () {
      expect(VoiceCommandRouter.parse('Markete git').targetMode, isNull);
      expect(VoiceCommandRouter.parse('Markete geç').targetMode, AppMode.market);
    });

    test('detaylı anlat ve kayıp eşya araması (desteklenen / desteklenmeyen)', () {
      expect(
        VoiceCommandRouter.parse('Detaylı anlat').type,
        VoiceCommandType.describeScene,
      );

      final bag = VoiceCommandRouter.parse('Çantamı bul');
      expect(bag.type, VoiceCommandType.findLostItem);
      expect(bag.lostItem, 'çanta');
      expect(bag.itemQuery?.inModelVocabulary, isTrue);

      final cup = VoiceCommandRouter.parse('Bardağımı bulur musun?');
      expect(cup.lostItem, 'bardak');
      expect(cup.itemQuery?.cocoClasses, [41]);

      for (final spoken in <String>[
        'Anahtarımı bul',
        'Cüzdanımı bul',
        'Telefonumu bul',
        'Gözlüğümü bul',
      ]) {
        final cmd = VoiceCommandRouter.parse(spoken);
        expect(cmd.type, VoiceCommandType.findLostItem, reason: spoken);
        expect(cmd.itemQuery, isNotNull, reason: spoken);
      }
      // Telefon COCO'da var; anahtar, cüzdan, gözlük VLM'e gider.
      expect(VoiceCommandRouter.parse('Telefonumu bul').itemQuery!.inModelVocabulary, isTrue);
      expect(VoiceCommandRouter.parse('Anahtarımı bul').itemQuery!.inModelVocabulary, isFalse);

      expect(VoiceCommandRouter.parse('Tekrar et').type, VoiceCommandType.repeatLast);
      expect(VoiceCommandRouter.parse('Bir daha söyle').type, VoiceCommandType.repeatLast);
      expect(VoiceCommandRouter.parse('Aramaya devam et').type, VoiceCommandType.resumeLostItemSearch);
      expect(VoiceCommandRouter.parse('Devam et').type, VoiceCommandType.resumeAssistant);

      // Aramayı durdurma; "konuşmayı durdur" gibi başka komutlara karışmaz.
      for (final spoken in <String>[
        'Aramayı durdur',
        'aramayı bitir',
        'Aramayı iptal et',
        'Aramayı bırak',
      ]) {
        expect(
          VoiceCommandRouter.parse(spoken).type,
          VoiceCommandType.stopLostItemSearch,
          reason: spoken,
        );
      }

      // Sözlükteki her eşya aranabilir; sözlükte olmayan yer/sahne soruları
      // ("Kapı nerede?") yerel asistana gider.
      final chair = VoiceCommandRouter.parse('Sandalye nerede?');
      expect(chair.type, VoiceCommandType.findLostItem);
      expect(chair.itemQuery?.cocoClasses, [56]);
      expect(
        VoiceCommandRouter.parse('Kapı nerede?').type,
        VoiceCommandType.askSceneAssistant,
      );
      expect(
        VoiceCommandRouter.parse('Ne arayabiliyorum?').type,
        VoiceCommandType.listSearchableItems,
      );
      expect(
        VoiceCommandRouter.parse('Etrafımda neler var?').type,
        VoiceCommandType.describeScene,
      );
      final blueCup = VoiceCommandRouter.parse('Mavi kupa nerede?');
      expect(blueCup.lostItem, 'bardak');
      expect(blueCup.itemQuery?.color?.turkish, 'mavi');
    });

    test('fener sesli onayını ve serbest çevre sorularını doğru yönlendirir', () {
      expect(
        VoiceCommandRouter.parse('Evet', awaitingTorchConsent: true).type,
        VoiceCommandType.torchOn,
      );
      expect(
        VoiceCommandRouter.parse('Hayır', awaitingTorchConsent: true).type,
        VoiceCommandType.torchDecline,
      );
      expect(
        VoiceCommandRouter.parse('Feneri kapat').type,
        VoiceCommandType.torchOff,
      );
      expect(
        VoiceCommandRouter.parse('Önümde ne var?').type,
        VoiceCommandType.askSceneAssistant,
      );
      expect(
        VoiceCommandRouter.parse('Elimdeki ilacın son kullanma tarihi ne?').type,
        VoiceCommandType.askSceneAssistant,
      );
    });
  });

  group('Komut düzeltmeleri (yoldas dalından)', () {
    test('mod eş anlamlıları ve tek kelimelik mod adları', () {
      const cases = <String, AppMode>{
        'Markete geç': AppMode.market,
        'alışveriş': AppMode.market,
        'PARA': AppMode.money,
        'parayı say': AppMode.money,
        'ÖDEME': AppMode.money,
        'ödeme modunu aç': AppMode.money,
        'İLAÇ MODU': AppMode.market,
        'İlaç moduna geç': AppMode.market,
        'eşyamı kaybettim': AppMode.lostItem,
      };
      cases.forEach((spoken, mode) {
        final cmd = VoiceCommandRouter.parse(spoken);
        expect(cmd.type, VoiceCommandType.switchMode, reason: spoken);
        expect(cmd.targetMode, mode, reason: spoken);
      });
    });

    test('"nerede", "kaybettim" ve yalnızca eşya adı kayıp eşya aramasını açar', () {
      const cases = <String, (String, bool)>{
        'anahtarım nerede': ('anahtar', false),
        'gözlüğüm nerde': ('gözlük', false),
        'cüzdanımı kaybettim': ('cüzdan', false),
        'telefonumu bulur musun': ('telefon', true),
        'çantam nerede': ('çanta', true),
        'şişem kayboldu': ('şişe', true),
        'bardak': ('bardak', true),
        'ŞİŞEMİ BUL': ('şişe', true),
      };
      cases.forEach((spoken, expected) {
        final cmd = VoiceCommandRouter.parse(spoken);
        expect(cmd.type, VoiceCommandType.findLostItem, reason: spoken);
        expect(cmd.lostItem, expected.$1, reason: spoken);
        expect(cmd.itemQuery!.inModelVocabulary, expected.$2, reason: spoken);
      });
    });

    test('para ile başlayan başka kelimeler ve benzer sözler komut sanılmaz', () {
      for (final spoken in <String>[
        'paragraf',
        'paraşüt',
        'paralel park',
        'bulut',
        'Bulut var mı',
        'merhaba',
        'kapı nerede',
      ]) {
        expect(
          VoiceCommandRouter.parse(spoken).type,
          VoiceCommandType.askSceneAssistant,
          reason: spoken,
        );
      }
      expect(VoiceCommandRouter.parse('neredeyim').type, VoiceCommandType.readLocation);
    });

    test('"hangi moddayım" açık modu sorar', () {
      for (final spoken in <String>['Hangi moddayım?', 'hangi mod açık', 'modum ne']) {
        expect(
          VoiceCommandRouter.parse(spoken).type,
          VoiceCommandType.whichMode,
          reason: spoken,
        );
      }
    });
  });

  group('Sesle mod değiştirme: gündelik ifadeler', () {
    const byMode = <AppMode, List<String>>{
      AppMode.freeWalk: <String>[
        'Yürüyüş modu', 'yürüyüş', 'yürüyüşe geç', 'yürüyüşe başla', 'yürümek istiyorum',
        'yürüyüş yapmak istiyorum', 'yürüme modu', 'yürüyüş moduna geçer misin', 'yürüyüş modunu aç',
        'modu yürüyüş yap', 'engel tanıma',
      ],
      AppMode.lostItem: <String>[
        'kayıp eşya', 'eşya', 'eşya bul', 'eşya arama', 'eşya bulma modu', 'eşya aramak istiyorum',
        'arama modu', 'eşya moduna geç',
      ],
      AppMode.money: <String>[
        'para sayma', 'Para sayma modu', 'para sayma moduna geç', 'para saymak istiyorum', 'para say',
        'paramı say', 'paralarımı say', 'bozuk para say', 'banknot say', 'banknot', 'para tanıma',
        'para tanı', 'paraya geç', 'para modunu aç', 'modu para yap',
      ],
      AppMode.market: <String>[
        'market', 'alışveriş modu', 'metin okuma', 'metin oku', 'yazı oku', 'yazı okuma modu',
        'etiket oku', 'ilaç oku', 'market modunu aç',
      ],
    };

    for (final entry in byMode.entries) {
      for (final spoken in entry.value) {
        test('"$spoken" → ${entry.key.title}', () {
          final cmd = VoiceCommandRouter.parse(spoken);
          expect(cmd.type, VoiceCommandType.switchMode);
          expect(cmd.targetMode, entry.key);
        });
      }
    }

    test('soru, yol tarifi ve eşya araması mod komutu sanılmaz', () {
      const others = <String, VoiceCommandType>{
        'bu kaç para': VoiceCommandType.askSceneAssistant,
        'elimdeki para kaç lira': VoiceCommandType.askSceneAssistant,
        'paragraf oku': VoiceCommandType.askSceneAssistant,
        'ilacın son kullanma tarihi ne': VoiceCommandType.askSceneAssistant,
        'beni yürüyerek eczaneye götür': VoiceCommandType.navigateToDestination,
        'para çantamı bul': VoiceCommandType.findLostItem,
        'hangi moddayım': VoiceCommandType.whichMode,
        'para testi': VoiceCommandType.openMoneyEvalPanel,
        'yürüyüş yapmak için parka götür': VoiceCommandType.navigateToDestination,
        'sonraki mod': VoiceCommandType.nextMode,
        'sıradaki moda geç': VoiceCommandType.nextMode,
        'modu değiştir': VoiceCommandType.nextMode,
        'mod değiştir': VoiceCommandType.nextMode,
        'önceki moda dön': VoiceCommandType.previousMode,
      };
      others.forEach((spoken, type) {
        expect(VoiceCommandRouter.parse(spoken).type, type, reason: spoken);
      });
    });
  });
}
