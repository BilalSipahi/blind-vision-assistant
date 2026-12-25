import 'package:blindvision/app/service_providers.dart';
import 'package:blindvision/core/engines/decision_engine.dart';
import 'package:blindvision/core/engines/local_assistant_engine.dart';
import 'package:blindvision/core/engines/voice_command_router.dart';
import 'package:blindvision/core/models/app_mode.dart';
import 'package:blindvision/features/lost_item/domain/item_detector.dart';
import 'package:blindvision/features/market/domain/market_command.dart';
import 'package:blindvision/features/money/domain/money_privacy.dart';
import 'package:blindvision/core/models/obstacle_alert.dart';
import 'package:blindvision/features/home/home_ui_state.dart';
import 'package:blindvision/features/reminder/domain/medication_command.dart';
import 'package:blindvision/features/voice/voice_command_handler.dart';
import 'package:blindvision/services/audio/audio_coordinator.dart';
import 'package:blindvision/services/audio/haptic_service.dart';
import 'package:blindvision/services/audio/spatial_audio_service.dart';
import 'package:blindvision/services/location/location_navigation_service.dart';
import 'package:blindvision/services/permissions/permission_service.dart';
import 'package:blindvision/services/sensor/sensor_connection_manager.dart';
import 'package:blindvision/services/vision/vision_pipeline_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeActions implements VoiceCommandActions {
  @override
  ReminderVoiceContext reminderContext = const ReminderVoiceContext();
  @override
  Future<String> handleMedication(MedicationCommand command) async {
    calls.add('medication:${command.runtimeType}');
    return 'ilaç cevabı';
  }

  @override
  bool awaitingTorchConsent = false;
  final List<String> calls = <String>[];
  final List<String> statuses = <String>[];

  @override
  void clearTorchConsent() => calls.add('clearTorchConsent');
  @override
  void showStatus(String text) => statuses.add(text);
  @override
  Future<void> setTorch(bool enable, {required String spoken}) async =>
      calls.add('setTorch:$enable:$spoken');
  @override
  Future<void> setMuted(bool muted) async => calls.add('setMuted:$muted');
  @override
  Future<void> runAudioTest() async => calls.add('runAudioTest');
  @override
  Future<void> speakCurrentLocation() async =>
      calls.add('speakCurrentLocation');
  @override
  Future<void> switchToMode(AppMode mode) async =>
      calls.add('switchToMode:${mode.name}');
  @override
  Future<void> startLostItemSearch(ItemQuery query) async =>
      calls.add('lostItem:${query.spokenName}');
  @override
  Future<void> resumeLostItemSearch() async => calls.add('resumeSearch');
  @override
  Future<void> repeatLastAnnouncement() async => calls.add('repeat');
  @override
  void openLostItemTestPanel() => calls.add('testPanel');
  @override
  void openMoneyEvalPanel() => calls.add('moneyEval');
  @override
  Future<String> runMoneyCommand(VoiceCommandType command) async {
    calls.add('money:${command.name}');
    return 'para komutu';
  }
  @override
  Future<String> setAmountVoice(AmountVoice voice) async {
    calls.add('amountVoice:${voice.name}');
    return 'gizli mod';
  }
  @override
  Future<void> practiceMoneyCodes() async => calls.add('practiceMoneyCodes');
  @override
  Future<String> setCoinsEnabled(bool enabled) async {
    calls.add('coins:$enabled');
    return 'madeni';
  }
  @override
  String answerChange(String question) {
    calls.add('change');
    return 'para üstü';
  }
  @override
  Future<String> openReceiptReader() async {
    calls.add('receipt');
    return 'fiş';
  }
  @override
  Future<String> disallowOnlineSpeech() async {
    calls.add('disallowOnlineSpeech');
    return 'kapandı';
  }
  @override
  void openStudyPanel() => calls.add('openStudyPanel');
  @override
  Future<void> stopActive() async => calls.add('stopActive');
  String? marketAnswer;
  @override
  Future<String?> handleMarket(MarketCommand command) async {
    calls.add('market:$command');
    return marketAnswer;
  }
  @override
  String markTrialFalseAlarm() => 'yanlış';
  @override
  String markTrialCorrect() => 'doğru';
  @override
  String describeTrialSummary() => 'özet';
  @override
  Future<void> stopLostItemSearch() async => calls.add('stopSearch');
  @override
  AppMode currentMode = AppMode.freeWalk;
  @override
  AppMode? lastOpenMode;
  @override
  String describeSearchCapabilities() => 'yetenekler';
  @override
  String describeScene() => 'Önün açık.';
  @override
  void openDeveloperPanel() => calls.add('openDeveloperPanel');
  @override
  void openMapPanel() => calls.add('openMapPanel');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Ses oynatıcı eklentisi test ortamında yok; kanalları sessizce yanıtla.
  setUpAll(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final name in <String>[
      'xyz.luan/audioplayers',
      'xyz.luan/audioplayers.global',
    ]) {
      messenger.setMockMethodCallHandler(
        MethodChannel(name),
        (_) async => null,
      );
    }
  });

  group('HomeUiState', () {
    test('copyWith verilmeyen alanları korur, açık null ile temizler', () {
      const alert = ObstacleAlert(
        objectLabel: 'sandalye',
        distanceCm: 80,
        azimuth: 0,
        directionText: 'Tam önünde',
        urgency: AlertUrgency.critical,
        shouldSpeak: true,
        shouldVibrate: true,
        shouldPlaySonar: false,
        isUltrasonicFused: false,
        isTransparentObstacleWarning: false,
      );
      final s = const HomeUiState().copyWith(
        activeAlert: alert,
        cameraError: 'yok',
      );
      expect(s.isCritical, isTrue);
      expect(s.copyWith(fps: 12).activeAlert, same(alert));
      expect(s.copyWith(fps: 12).cameraError, 'yok');
      final cleared = s.copyWith(activeAlert: null, cameraError: null);
      expect(cleared.activeAlert, isNull);
      expect(cleared.cameraError, isNull);
      expect(cleared.isCritical, isFalse);
      expect(const HomeUiState(isDropBeaconActive: true).isCritical, isTrue);
    });

    test('dinlerken durum kartı söylenen komutu gösterir', () {
      const s = HomeUiState(statusBanner: 'Hazır', lastTranscript: 'para modu');
      expect(s.bannerText, 'Hazır');
      expect(s.copyWith(isListening: true).bannerText, 'Komut: "para modu"');
      expect(
        s.copyWith(isListening: true, lastTranscript: '').bannerText,
        'Hazır',
      );
    });

    test('platform servisleri kapalıyken hazır yazısıyla başlar', () {
      final container = ProviderContainer(
        overrides: [platformServicesEnabledProvider.overrideWithValue(false)],
      );
      addTearDown(container.dispose);
      expect(
        container.read(homeUiProvider).statusBanner,
        HomeUiState.readyBanner,
      );

      final live = ProviderContainer();
      addTearDown(live.dispose);
      expect(
        live.read(homeUiProvider).statusBanner,
        'BlindVision başlatılıyor...',
      );
    });
  });

  group('VoiceCommandHandler', () {
    late _FakeActions actions;
    late List<String> spoken;
    late VoiceCommandHandler handler;

    setUp(() {
      actions = _FakeActions();
      spoken = <String>[];
      final audio = AudioCoordinator(
        onSpeak: (text, {required bool force}) async {
          spoken.add(text);
          return SpeakOutcome.started;
        },
        onStopSpeech: () async {},
        isSpeechActive: () => false,
        onPlaySonar: (_) async {},
        onStopSonar: () async {},
      );
      final decision = DecisionEngine();
      handler = VoiceCommandHandler(
        actions: actions,
        audio: audio,
        haptics: HapticService(),
        spatialAudio: SpatialAudioService(),
        sensorManager: SensorConnectionManager(enablePlatformChannels: false),
        locationService: LocationNavigationService(),
        permissions: PermissionService(),
        visionPipeline: VisionPipelineService(),
        assistant: LocalAssistantEngine(decisionEngine: decision),
      );
    });

    test('boş cümlede tekrar sorar', () async {
      await handler.handle('   ');
      expect(spoken, <String>['Seni duyamadım, tekrar sorar mısın?']);
      expect(actions.calls, isEmpty);
    });

    test('fener komutları onay penceresini kapatır', () async {
      await handler.handle('Feneri kapat');
      expect(actions.calls, <String>[
        'clearTorchConsent',
        'setTorch:false:Fener kapatıldı.',
      ]);

      actions.calls.clear();
      actions.awaitingTorchConsent = true;
      await handler.handle('Hayır');
      expect(actions.calls, <String>['clearTorchConsent']);
      expect(actions.statuses.last, 'Tamam, fener kapalı kalacak.');
      expect(spoken.last, 'Tamam, fener kapalı kalacak.');
    });

    test('yardım metnini ekrana yazar ve söyler', () async {
      await handler.handle('Yardım');
      expect(actions.statuses.single, VoiceCommandRouter.helpAnnouncement);
      expect(spoken.single, VoiceCommandRouter.helpAnnouncement);
    });

    test('mod, sustur ve kayıp eşya komutları ekran eylemine gider', () async {
      await handler.handle('Para tanıma modu');
      await handler.handle('Sus');
      await handler.handle('Devam et');
      await handler.handle('Çantamı bul');
      await handler.handle('Aramayı durdur');
      await handler.handle('Mavi kupa nerede?');
      await handler.handle('Aramaya devam et');
      await handler.handle('Tekrar et');
      await handler.handle('Ses testi yap');
      expect(actions.calls, <String>[
        'switchToMode:money',
        'setMuted:true',
        'setMuted:false',
        'lostItem:çanta',
        'stopSearch',
        'lostItem:mavi bardak',
        'resumeSearch',
        'repeat',
        'runAudioTest',
      ]);
    });

    test('gündelik mod cümleleri ile "sonraki / önceki mod" ekran eylemine gider', () async {
      await handler.handle('Para sayma');
      await handler.handle('Yürüyüş modu');
      actions.currentMode = AppMode.market;
      await handler.handle('Sonraki mod');
      // Sıradaki önceki mod Market olurdu; en son açık olan Para'ya dönülür.
      actions.currentMode = AppMode.freeWalk;
      actions.lastOpenMode = AppMode.money;
      await handler.handle('Önceki moda geç');
      expect(actions.calls, <String>[
        'switchToMode:money',
        'switchToMode:freeWalk',
        'switchToMode:reminder',
        'switchToMode:money',
      ]);
    });

    test('ilaç komutu hatırlatıcıya gider ve cevabı söylenir', () async {
      await handler.handle('Sabah ilacımı içtim');
      expect(actions.calls, <String>['medication:MarkTaken']);
      expect(spoken.single, 'ilaç cevabı');
    });

    test('"önceki mod": daha önce mod açılmadıysa mod değişmez, söylenir', () async {
      await handler.handle('Önceki mod');
      expect(actions.calls, isEmpty);
      expect(spoken.single, 'Daha önce başka bir mod açmadın.');
    });

    test('"ne arayabiliyorum" yetenekleri söyler', () async {
      await handler.handle('Ne arayabiliyorum?');
      expect(spoken.single, 'yetenekler');
    });

    test('"hangi moddayım" açık modu söyler', () async {
      actions.currentMode = AppMode.money;
      await handler.handle('Hangi moddayım?');
      expect(spoken.single, 'Şu an Para ve Ödeme modundasın.');
      expect(actions.statuses.single, 'Şu an Para ve Ödeme modundasın.');
    });

    test('"konuşmaya devam et" susturmaz', () async {
      await handler.handle('Konuşmaya devam et');
      await handler.handle('Konuşma');
      await handler.handle('Konuşmayı kes');
      expect(actions.calls, <String>[
        'setMuted:false',
        'setMuted:true',
        'setMuted:true',
      ]);
    });

    test('"bu kaç lira" para motoruna gider, markette etikete bakar', () async {
      await handler.handle('Bu kaç lira?');
      expect(actions.calls, <String>['money:moneyTotal']);
      expect(spoken.single, 'para komutu');

      actions.calls.clear();
      actions.currentMode = AppMode.market;
      actions.marketAnswer = 'Fiyatı 24 lira 90 kuruş.';
      await handler.handle('Bu kaç lira?');
      expect(actions.calls, <String>['market:readPrice']);
      expect(spoken.last, 'Fiyatı 24 lira 90 kuruş.');
    });

    test('para modundayken "paraları say" saymayı başlatır, başka modda moda geçer', () async {
      await handler.handle('Paraları say');
      actions.currentMode = AppMode.money;
      await handler.handle('Paraları say');
      await handler.handle('Para modu');
      await handler.handle('Hepsi ne kadar?');
      expect(actions.calls, <String>[
        'switchToMode:money',
        'money:moneyStartCounting',
        'switchToMode:money',
        'money:moneyTotal',
      ]);
    });

    test('"dur" süren işi durdurur; içinde geçen cümleler durdurmaz', () async {
      for (final s in <String>['Dur', 'Durdur', 'İptal et', 'Vazgeç']) {
        await handler.handle(s);
      }
      expect(actions.calls, List<String>.filled(4, 'stopActive'));
      actions.calls.clear();
      await handler.handle('Aramayı durdur');
      expect(actions.calls, <String>['stopSearch']);
    });

    test('para sözleri başka komutlarla karışmaz', () {
      VoiceCommandType type(String s) => VoiceCommandRouter.parse(s).type;
      expect(type('Bozuk para say'), VoiceCommandType.switchMode);
      expect(type('Fiş nerede'), isNot(VoiceCommandType.moneyReceipt));
      expect(type('İlacımı verdim'), isNot(VoiceCommandType.moneyChange));
      expect(type('Sesli komut'), isNot(VoiceCommandType.moneyPrivacyOff));
    });

    test('gizli mod, internetli konuşma ve test modu komutları', () async {
      for (final s in <String>[
        'Gizli modu aç', 'Gizli modu kapat', 'Mahremiyet modu', 'Tutarı gizle', 'Tutarı göster', //
        'Fısılda', 'Tutarı sesli söyle', 'Titreşim kodlarını öğret', //
        'Madeni paraları aç', 'Madeni paraları kapat', //
        '100 verdim, tutar 65, para üstü kaç?', 'Para üstü doğru mu?', 'Fişi oku', 'POS ekranını oku', //
        'İnternetli konuşmayı kapat', 'Test modu', 'Kullanıcı testi',
      ]) {
        await handler.handle(s);
      }
      expect(actions.calls, <String>[
        'amountVoice:private', 'amountVoice:aloud', 'amountVoice:private', 'amountVoice:private', 'amountVoice:aloud', //
        'amountVoice:whisper', 'amountVoice:aloud', 'practiceMoneyCodes', //
        'coins:true', 'coins:false', 'change', 'change', 'receipt', 'receipt', //
        'disallowOnlineSpeech', 'openStudyPanel', 'openStudyPanel',
      ]);
    });

    test('market modunda kalıp dışı soru önce ürüne, sonra genel asistana gider', () async {
      actions.currentMode = AppMode.market;
      actions.marketAnswer = 'Çilek aromalı.';
      await handler.handle('Aroması ne?');
      expect(actions.calls, <String>['market:question']);
      expect(spoken, <String>['Çilek aromalı.']);

      // Cevap uyarı olarak zaten söylendiyse ikinci kez konuşulmaz.
      actions.marketAnswer = '';
      await handler.handle('İçinde süt var mı?');
      expect(spoken, hasLength(1));

      actions.marketAnswer = null;
      await handler.handle('Önümde ne var?');
      expect(spoken, hasLength(2));
    });

    test('detaylı anlat Serbest Yürüyüş tarifini okur', () async {
      await handler.handle('Detaylı anlat');
      expect(actions.statuses.single, 'Önün açık.');
      expect(spoken.single, 'Önün açık.');
    });
  });
}
