import 'dart:async';

import '../../core/engines/local_assistant_engine.dart';
import '../../core/engines/voice_command_router.dart';
import '../../core/models/app_mode.dart';
import '../../core/text/turkish_text.dart';
import '../lost_item/domain/item_detector.dart';
import '../market/domain/market_command.dart';
import '../money/domain/money_privacy.dart';
import '../reminder/domain/medication_command.dart';
import '../../services/audio/audio_coordinator.dart';
import '../../services/audio/haptic_service.dart';
import '../../services/audio/spatial_audio_service.dart';
import '../../services/location/location_navigation_service.dart';
import '../../services/permissions/permission_service.dart';
import '../../services/sensor/sensor_connection_manager.dart';
import '../../services/vision/vision_pipeline_service.dart';

/// Sesli komutların ekranda veya başka bir özellikte karşılığı olan eylemleri.
///
/// Ana ekran uygular; testlerde sahte bir uygulama kullanılır.
abstract interface class VoiceCommandActions {
  /// Karanlık ortam veya üçlü dokunma sonrası fener onayı bekleniyor mu?
  bool get awaitingTorchConsent;
  void clearTorchConsent();

  void showStatus(String text);
  Future<void> setTorch(bool enable, {required String spoken});
  Future<void> setMuted(bool muted);
  Future<void> runAudioTest();
  Future<void> speakCurrentLocation();
  Future<void> switchToMode(AppMode mode);
  Future<void> startLostItemSearch(ItemQuery query);

  /// "Aramaya devam et": son aramayı yeniden başlatır.
  Future<void> resumeLostItemSearch();

  /// "Tekrar et": arama sürüyorsa güncel durumu, yoksa son cümleyi söyler.
  Future<void> repeatLastAnnouncement();

  /// Kayıp eşya test ve ayar sayfası.
  void openLostItemTestPanel();

  /// Para modeli ölçüm sayfası.
  void openMoneyEvalPanel();

  /// Para modunda tek tek sayma komutu; söylenecek cümleyi döndürür.
  /// Para modunda değilse önce para moduna geçer.
  Future<String> runMoneyCommand(VoiceCommandType command);

  /// "Yanlış alarm" / "deneme doğru" / "deneme sonuçları": söylenecek cümle.
  String markTrialFalseAlarm();
  String markTrialCorrect();
  String describeTrialSummary();

  /// Süren kayıp eşya aramasını durdurur ve sonucu söyler.
  Future<void> stopLostItemSearch();

  /// "Ne arayabiliyorum?" cevabı (o an kullanılabilen algılama katmanlarına göre).
  String describeSearchCapabilities();

  /// Açık olan mod ("Hangi moddayım?").
  AppMode get currentMode;

  /// Şu anki moddan önce açık olan mod (henüz mod değişmediyse `null`).
  AppMode? get lastOpenMode;

  /// Hatırlatıcı modu açık mı, uygulama bir cevap bekliyor mu?
  ReminderVoiceContext get reminderContext;

  /// İlaç komutunu uygular; söylenecek cevabı döndürür.
  Future<String> handleMedication(MedicationCommand command);

  /// "Dur": süren konuşmayı, aramayı ya da saymayı durdurur ve bildirir.
  Future<void> stopActive();

  /// Para tutarının nasıl bildirileceği; söylenecek cümleyi döndürür.
  Future<String> setAmountVoice(AmountVoice voice);

  /// Banknotların titreşim kodlarını sırayla öğretir.
  Future<void> practiceMoneyCodes();

  /// Madeni para saymayı açar ya da kapatır; söylenecek cümleyi döndürür.
  Future<String> setCoinsEnabled(bool enabled);

  /// Para üstü sorusunun cevabı.
  String answerChange(String question);

  /// Para modunda fiş / POS okumaya geçer; söylenecek cümleyi döndürür.
  Future<String> openReceiptReader();

  /// İnternetli konuşma iznini geri alır; söylenecek cümleyi döndürür.
  Future<String> disallowOnlineSpeech();

  /// Kullanıcı testi sayfasını açar.
  void openStudyPanel();

  /// Market komutunu uygular; söylenecek cevabı döndürür. Soru ürünle ilgili
  /// değilse `null`, cevap zaten söylendiyse boş metin.
  Future<String?> handleMarket(MarketCommand command);

  /// Serbest Yürüyüş'ün detaylı çevre tarifi.
  String describeScene();

  void openDeveloperPanel();
  void openMapPanel();
}

/// Bas-Konuş ile söylenen cümleyi [VoiceCommandRouter] ile çözer ve uygular.
///
/// Komut değilse soru sayılır: o anki kare yakalanır ve çevrimdışı sahne
/// asistanı ([LocalAssistantEngine]) yanıtlar.
class VoiceCommandHandler {
  VoiceCommandHandler({
    required this.actions,
    required this.audio,
    required this.haptics,
    required this.spatialAudio,
    required this.sensorManager,
    required this.locationService,
    required this.permissions,
    required this.visionPipeline,
    required this.assistant,
  });

  final VoiceCommandActions actions;
  final AudioCoordinator audio;
  final HapticService haptics;
  final SpatialAudioService spatialAudio;
  final SensorConnectionManager sensorManager;
  final LocationNavigationService locationService;
  final PermissionService permissions;
  final VisionPipelineService visionPipeline;
  final LocalAssistantEngine assistant;

  /// Ekrana yazar ve kullanıcıya söyler.
  Future<void> _announce(String text) async {
    actions.showStatus(text);
    await audio.speak(text, priority: AudioPriority.userInteraction);
  }

  Future<bool> _answerMarket(MarketCommand command) async {
    final answer = await actions.handleMarket(command);
    if (answer == null) return false;
    if (answer.isNotEmpty) await _announce(answer);
    return true;
  }

  static const String _mapsFailedMessage =
      'Google Haritalar açılamadı. Telefonda yüklü olduğundan emin ol.';

  Future<void> _announceMapsFailure() async {
    unawaited(haptics.triggerError());
    await _announce(_mapsFailedMessage);
  }

  Future<void> handle(String question) async {
    if (question.trim().isEmpty) {
      await audio.speak(
        'Seni duyamadım, tekrar sorar mısın?',
        priority: AudioPriority.userInteraction,
      );
      return;
    }

    final cmd = VoiceCommandRouter.parse(
      question,
      awaitingTorchConsent: actions.awaitingTorchConsent,
      reminder: actions.reminderContext,
      marketActive: actions.currentMode == AppMode.market,
    );

    switch (cmd.type) {
      case VoiceCommandType.torchOn:
        actions.clearTorchConsent();
        await actions.setTorch(true, spoken: 'Fener açıldı.');
        return;

      case VoiceCommandType.torchOff:
        actions.clearTorchConsent();
        await actions.setTorch(false, spoken: 'Fener kapatıldı.');
        return;

      case VoiceCommandType.torchDecline:
        actions.clearTorchConsent();
        await _announce('Tamam, fener kapalı kalacak.');
        return;

      case VoiceCommandType.readHelp:
        await _announce(VoiceCommandRouter.helpAnnouncement);
        return;

      case VoiceCommandType.pauseAssistant:
        await actions.setMuted(true);
        return;

      case VoiceCommandType.resumeAssistant:
        await actions.setMuted(false);
        return;

      case VoiceCommandType.runAudioTest:
        await actions.runAudioTest();
        return;

      case VoiceCommandType.toggleSonarOff:
        spatialAudio.setSonarEnabled(false);
        await _announce(
          'Üç boyutlu sonar kapatıldı, yalnızca sesli uyarılar aktif.',
        );
        return;

      case VoiceCommandType.toggleSonarOn:
        spatialAudio.setSonarEnabled(true);
        await _announce('Üç boyutlu sonar açıldı.');
        return;

      case VoiceCommandType.connectSensorAuto:
        await _announce(
          await sensorManager.autoConnectIfAvailable(silentIfNone: false),
        );
        return;

      case VoiceCommandType.connectUsb:
        await sensorManager.setUsbEnabled(true);
        await _announce('USB kablolu sensör bağlantısı açıldı.');
        return;

      case VoiceCommandType.disconnectUsb:
        await sensorManager.setUsbEnabled(false);
        await _announce('USB sensör bağlantısı kapatıldı.');
        return;

      case VoiceCommandType.connectBluetooth:
        await sensorManager.setBluetoothEnabled(true);
        await _announce('Bluetooth sensör bağlantısı aranıyor.');
        return;

      case VoiceCommandType.disconnectBluetooth:
        await sensorManager.setBluetoothEnabled(false);
        await _announce('Bluetooth sensör bağlantısı kapatıldı.');
        return;

      case VoiceCommandType.disconnectSensors:
        await sensorManager.setUsbEnabled(false);
        await sensorManager.setBluetoothEnabled(false);
        sensorManager.setSimulationEnabled(false);
        await _announce(
          'Tüm harici sensör bağlantıları kapatıldı. Yalnızca kamera aktif.',
        );
        return;

      case VoiceCommandType.reportConnectionStatus:
        await _announce(
          sensorManager.buildSpokenStatusSummary(
            isHeadphoneConnected: spatialAudio.isHeadphoneConnected,
          ),
        );
        return;

      case VoiceCommandType.navigateToDestination:
        final dest = cmd.destination ?? question;
        await _announce(
          '$dest için Google Haritalar yürüme rotası başlatılıyor.',
        );
        if (!await locationService.openGoogleMapsWalkingTo(dest)) {
          await _announceMapsFailure();
        }
        return;

      case VoiceCommandType.openCurrentLocationMaps:
        await _announce('Google Haritalar konumunla açılıyor.');
        if (!await locationService.openCurrentLocationInGoogleMaps()) {
          await _announceMapsFailure();
        }
        return;

      case VoiceCommandType.readLocation:
        await actions.speakCurrentLocation();
        return;

      case VoiceCommandType.switchMode:
        final target = cmd.targetMode;
        if (target == null) return;
        // Para modundayken "paraları say" modu değil, saymayı ister.
        if (target == AppMode.money &&
            actions.currentMode == AppMode.money &&
            RegExp(r'\bsay(\b|ar)').hasMatch(normalizeTurkish(question))) {
          await _announce(await actions.runMoneyCommand(VoiceCommandType.moneyStartCounting));
          return;
        }
        await actions.switchToMode(target);
        return;

      case VoiceCommandType.nextMode:
        await actions.switchToMode(actions.currentMode.next);
        return;

      case VoiceCommandType.previousMode:
        // Sıradaki değil, gerçekten en son açık olan moda dönülür.
        final last = actions.lastOpenMode;
        if (last == null) {
          await _announce('Daha önce başka bir mod açmadın.');
        } else {
          await actions.switchToMode(last);
        }
        return;

      case VoiceCommandType.describeScene:
        // Para modunda engel analizi çalışmaz; tarif son kareden çıkarılır.
        await visionPipeline.captureFreshSnapshotForQuestion(needsText: false);
        await _announce(actions.describeScene());
        return;

      case VoiceCommandType.findLostItem:
        final query = cmd.itemQuery;
        if (query != null) await actions.startLostItemSearch(query);
        return;

      case VoiceCommandType.resumeLostItemSearch:
        await actions.resumeLostItemSearch();
        return;

      case VoiceCommandType.openLostItemTestPanel:
        actions.openLostItemTestPanel();
        await _announce('Kayıp eşya test ayarları açıldı.');
        return;

      case VoiceCommandType.openMoneyEvalPanel:
        actions.openMoneyEvalPanel();
        await _announce('Para modeli ölçüm sayfası açıldı.');
        return;

      case VoiceCommandType.moneyStartCounting:
      case VoiceCommandType.moneyFinishCounting:
      case VoiceCommandType.moneyUndoLast:
      case VoiceCommandType.moneyTotal:
      case VoiceCommandType.moneyResetCounting:
        await _announce(await actions.runMoneyCommand(cmd.type));
        return;

      case VoiceCommandType.stopActive:
        await actions.stopActive();
        return;

      case VoiceCommandType.moneyPrivacyOn:
        await _announce(await actions.setAmountVoice(AmountVoice.private));
        return;

      case VoiceCommandType.moneyWhisper:
        await _announce(await actions.setAmountVoice(AmountVoice.whisper));
        return;

      case VoiceCommandType.moneyPrivacyOff:
        await _announce(await actions.setAmountVoice(AmountVoice.aloud));
        return;

      case VoiceCommandType.moneyCodePractice:
        await actions.practiceMoneyCodes();
        return;

      case VoiceCommandType.moneyCoinsOn:
      case VoiceCommandType.moneyCoinsOff:
        await _announce(await actions.setCoinsEnabled(cmd.type == VoiceCommandType.moneyCoinsOn));
        return;

      case VoiceCommandType.moneyChange:
        await _announce(actions.answerChange(question));
        return;

      case VoiceCommandType.moneyReceipt:
        await _announce(await actions.openReceiptReader());
        return;

      case VoiceCommandType.onlineSpeechOff:
        await _announce(await actions.disallowOnlineSpeech());
        return;

      case VoiceCommandType.openStudyPanel:
        actions.openStudyPanel();
        await _announce('Test modu açıldı.');
        return;

      case VoiceCommandType.markTrialFalseAlarm:
        await _announce(actions.markTrialFalseAlarm());
        return;

      case VoiceCommandType.markTrialCorrect:
        await _announce(actions.markTrialCorrect());
        return;

      case VoiceCommandType.readTrialSummary:
        await _announce(actions.describeTrialSummary());
        return;

      case VoiceCommandType.repeatLast:
        await actions.repeatLastAnnouncement();
        return;

      case VoiceCommandType.listSearchableItems:
        await _announce(actions.describeSearchCapabilities());
        return;

      case VoiceCommandType.whichMode:
        await _announce('Şu an ${actions.currentMode.title} modundasın.');
        return;

      case VoiceCommandType.stopLostItemSearch:
        await actions.stopLostItemSearch();
        return;

      case VoiceCommandType.openAppSettings:
        await audio.speak(
          'Uygulama ayarlarını açıyorum. İzinler bölümünden gerekli izinleri aç, sonra BlindVision\'a geri dön.',
          priority: AudioPriority.userInteraction,
        );
        if (!await permissions.openSettings()) {
          unawaited(haptics.triggerError());
          await audio.speak(
            'Ayarlar açılamadı. Telefon ayarlarından uygulamalar, BlindVision, izinler yolunu izle.',
            priority: AudioPriority.userInteraction,
          );
        }
        return;

      case VoiceCommandType.openDeveloperPanel:
        actions.openDeveloperPanel();
        return;

      case VoiceCommandType.openMapPanel:
        actions.openMapPanel();
        return;

      case VoiceCommandType.medication:
        final medication = cmd.medication;
        if (medication != null) {
          await _announce(await actions.handleMedication(medication));
        }
        return;

      case VoiceCommandType.market:
        final market = cmd.market;
        if (market != null) await _answerMarket(market);
        return;

      case VoiceCommandType.askSceneAssistant:
        break;
    }

    // Market modunda kalıba uymayan soru önce eldeki ürüne sorulur.
    if (actions.currentMode == AppMode.market &&
        await _answerMarket(MarketCommand(MarketCommandType.question, text: question))) {
      return;
    }

    // "Bu kaç lira?" para motoruna gider: tutar yalnızca doğrulanınca söylenir.
    // (Markette bu soru fiyat etiketiyle ilgilidir.)
    if (actions.currentMode != AppMode.market &&
        LocalAssistantEngine.isMoneyQuestion(question)) {
      await _announce(await actions.runMoneyCommand(VoiceCommandType.moneyTotal));
      return;
    }

    // Çevrimdışı sahne / OCR / SKT / TL Para / Nesne sorusu (PC'siz, %100 yerel)
    await visionPipeline.captureFreshSnapshotForQuestion(
      needsText: LocalAssistantEngine.needsText(question),
    );
    final snapshot = SceneSnapshot(
      detections: visionPipeline.latestDetections,
      ocrRawText: visionPipeline.latestOcrRawText,
      sensorReading: sensorManager.latestReading,
      depthSummary: visionPipeline.latestDepthSummary,
      currentAddress: locationService.snapshot.isAddressCurrent
          ? locationService.snapshot.address
          : null,
      sceneAvailable: visionPipeline.hasFreshScene,
    );
    await _announce(assistant.answerQuestion(question, snapshot));
  }
}
