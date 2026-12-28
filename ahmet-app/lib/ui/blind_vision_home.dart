import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:para_tanima/para_tanima.dart' show MoneyResult;

import '../app/service_providers.dart';
import '../core/coordination/input_arbitration.dart';
import '../core/engines/currency_parser.dart';
import '../core/engines/decision_engine.dart';
import '../core/engines/voice_command_router.dart';
import '../core/engines/local_assistant_engine.dart';
import '../core/engines/lost_item_catalog.dart';
import '../core/engines/object_finder_engine.dart';
import '../core/models/app_mode.dart';
import '../core/models/depth_zone_summary.dart';
import '../core/models/detection_result.dart';
import '../core/models/obstacle_alert.dart';
import '../core/models/sensor_reading.dart';
import '../features/lost_item/application/lost_item_controller.dart';
import '../features/lost_item/domain/item_detector.dart';
import '../features/lost_item/domain/lost_item_guidance.dart';
import '../features/lost_item/evaluation/trial_log_controller.dart';
import '../features/lost_item/presentation/lost_item_test_sheet.dart';
import '../features/market/application/market_controller.dart';
import '../features/market/domain/barcode.dart';
import '../features/market/domain/market_command.dart';
import '../features/market/domain/packaging_text.dart';
import '../features/market/presentation/market_settings_sheet.dart';
import '../features/market/presentation/market_status_card.dart';
import '../features/market/presentation/market_test_sheet.dart';
import '../features/market/data/market_database.dart';
import '../features/money/domain/denomination.dart' show MoneyFeatureFlags;
import '../features/money/domain/money_privacy.dart';
import '../features/money/presentation/money_eval_sheet.dart';
import '../features/money/presentation/money_panel.dart';
import '../features/reminder/application/medication_reminder_controller.dart';
import '../features/reminder/domain/medication_command.dart';
import '../services/audio/audio_coordinator.dart';
import '../services/audio/audio_interruption_service.dart';
import '../services/audio/binaural_synthesizer.dart' show Earcon;
import '../services/audio/haptic_service.dart';
import '../services/audio/on_device_speech.dart';
import '../services/audio/online_speech_offer.dart';
import '../services/audio/spatial_audio_service.dart';
import '../services/audio/voice_assistant_service.dart';
import '../services/hardware/device_sensors_service.dart';
import '../services/hardware/hardware_trigger_source.dart';
import '../services/location/location_navigation_service.dart';
import '../services/logging/app_logger.dart';
import '../services/permissions/permission_service.dart';
import '../services/platform/guidance_foreground_service.dart';
import '../services/platform/medication_alarm_platform.dart';
import '../services/sensor/sensor_connection_manager.dart';
import '../services/vision/ocr_vision_service.dart';
import '../services/vision/vision_pipeline_service.dart';
import '../services/vision/yolo_service.dart';
import '../features/camera/camera_health_monitor.dart';
import '../features/camera/vision_watchdog.dart';
import '../features/home/eyes_free_actions.dart';
import '../features/home/home_ui_state.dart';
import '../features/modes/app_mode_provider.dart';
import '../features/modes/mode_controller.dart';
import '../features/modes/mode_registry.dart';
import '../features/user_study/application/study_controller.dart';
import '../features/user_study/presentation/study_sheet.dart';
import '../features/voice/voice_command_handler.dart';
import 'sheets/hardware_sheet.dart';
import 'sheets/map_sheet.dart';
import 'widgets/bottom_panel.dart';
import 'widgets/camera_viewport.dart';
import 'widgets/top_hud.dart';

part 'home/home_lifecycle.dart';
part 'home/home_safety.dart';
part 'home/home_gestures.dart';
part 'home/home_listening.dart';
part 'home/home_speech.dart';
part 'home/home_sheets.dart';

const String _tag = 'AnaEkran';

/// Tek Tam Ekran "Sıfır Karmaşa" Görme Engelli Erişilebilir Ana Ekranı.
///
/// Etkileşim Kuralları (Eyes-Free / TalkBack Uyumlu):
/// - Açılır açılmaz HD arka kamera + Letterbox YOLOv8n + Tek Ses Hakemi + GPS aktif olur.
/// - Kamera ekranına TEK DOKUNMA: Sıradaki moda geçer ve modun adını söyler.
/// - İKİ KEZ DOKUNMA: Aktif modun özetini okur. ÜÇ KEZ DOKUNMA: Fener.
/// - Ekrana UZUN BASMA veya SES KISMA / KULAKLIK TUŞU: Bas-Konuş Türkçe asistanı açar.
/// - Üst çubuktan Harita (GPS + Google Maps yürüme rotası) ve Bağlantı (3B Ses/USB/BT) açılır.
class BlindVisionHome extends ConsumerStatefulWidget {
  const BlindVisionHome({super.key, this.autoStartPlatformServices = true});

  /// Widget testlerinde kamera/GPS donanımını başlatmadan arayüzü doğrulamak için.
  final bool autoStartPlatformServices;

  @override
  ConsumerState<BlindVisionHome> createState() => _BlindVisionHomeState();
}

class _BlindVisionHomeState extends ConsumerState<BlindVisionHome>
    with WidgetsBindingObserver
    implements ModeHost, VoiceCommandActions {
  // Servisler uygulama genelindeki sağlayıcılardan gelir ve orada kapatılır
  // (bkz. `app/service_providers.dart`). Ekran yalnızca abone olur.
  late final DecisionEngine _decisionEngine = ref.read(decisionEngineProvider);
  late final CurrencyVisionEngine _currencyVisionEngine = ref.read(
    currencyVisionEngineProvider,
  );
  late final LocalAssistantEngine _assistantEngine = ref.read(
    localAssistantEngineProvider,
  );
  late final ObjectFinderEngine _objectFinder = ref.read(
    objectFinderEngineProvider,
  );

  late final SpatialAudioService _spatialAudio = ref.read(
    spatialAudioServiceProvider,
  );
  late final VoiceAssistantService _voiceAssistant = ref.read(
    voiceAssistantServiceProvider,
  );
  late final HapticService _haptics = ref.read(hapticServiceProvider);
  late final AudioCoordinator _audioCoordinator = ref.read(
    audioCoordinatorProvider,
  );
  late final VolumeKeyTriggerSource _volumeKeys = ref.read(
    volumeKeyTriggerSourceProvider,
  );
  late final SimulatedTriggerSource _simulatedTriggers = ref.read(
    simulatedTriggerSourceProvider,
  );
  late final HardwareTriggerHub _hardwareTriggers = ref.read(
    hardwareTriggerHubProvider,
  );
  late final DeviceSensorsService _deviceSensors = ref.read(
    deviceSensorsServiceProvider,
  );
  late final LocationNavigationService _locationService = ref.read(
    locationNavigationServiceProvider,
  );
  late final SensorConnectionManager _sensorManager = ref.read(
    sensorConnectionManagerProvider,
  );
  late final VisionPipelineService _visionPipeline = ref.read(
    visionPipelineServiceProvider,
  );
  late final PermissionService _permissions = ref.read(
    permissionServiceProvider,
  );
  late final MedicationReminderController _medication;
  late final MedicationAlarmPlatform _medicationAlarm;

  /// İlaç alarmı şu an çalıyor (Android tarafında).
  bool _medicationRinging = false;
  late final AudioInterruptionService _audioInterruptions = ref.read(
    audioInterruptionServiceProvider,
  );
  late final GuidanceForegroundService _foreground;

  /// Test Modu; kapalıyken olayları saymaz.
  late final StudyController _study;

  /// Gizli mod ve internetli konuşma izninin saklandığı yer.
  late final MarketDatabase _settings;
  AmountVoice _amountVoice = AmountVoice.aloud;

  /// Tutarın titreşimle bildirileceği bu açılışta söylendi mi?
  bool _amountVoiceExplained = false;

  /// Titreşim alıştırmasının numarası; değişince süren alıştırma durur.
  int _practiceRun = 0;

  /// Telefon internetsiz anlayamıyorsa bir kez sorulan izin.
  final OnlineSpeechOffer _onlineSpeechOffer = OnlineSpeechOffer(
    noticeDuration: VoiceAssistantService.estimateSpeechDuration(
      AudioCoordinator.onlineSpeechNotice,
    ),
  );

  /// Uygulama arka planda mı (ekran kilitli veya başka uygulamada)?
  bool _inBackground = false;

  /// Kullanıcı bildirimden durdurduysa bu oturumda yeniden başlatılmaz.
  bool _foregroundStoppedByUser = false;

  /// Moda özgü kare işleme ve özetler (`features/modes/`).
  late final ModeRegistry _modes;

  ModeRegistry _createModes() => ModeRegistry(
    ModeServices(
      decisionEngine: _decisionEngine,
      currencyEngine: _currencyVisionEngine,
      objectFinder: _objectFinder,
      audio: _audioCoordinator,
      haptics: _haptics,
      scene: _visionPipeline,
      latestSensorReading: () => _sensorManager.latestReading,
      currentAddress: () => _locationService.snapshot.isAddressCurrent
          ? _locationService.snapshot.address
          : null,
      latestFrame: () => _visionPipeline.latestFrame,
      vlmDetector: ref.read(vlmDetectorProvider),
      trialSink: ref.read(trialLogProvider.notifier),
      medicationSummary: () => _medication.summary(),
      market: ref.read(marketSessionProvider),
      selectItemModel: _visionPipeline.useItemModel,
      householdModelAvailable: () => _visionPipeline.householdModelAvailable,
      setMoneyScanning: (enabled) => _visionPipeline.moneyScanning = enabled,
    ),
    this,
  );
  final CameraHealthMonitor _cameraHealth = CameraHealthMonitor();

  /// Kamera veya model sessizce durursa fark eder; [_checkVision] saniyede bir sorar.
  final VisionWatchdog _visionWatchdog = VisionWatchdog();
  Timer? _visionTimer;
  bool _isRestartingCamera = false;

  /// Kamera arka planda bilerek bırakıldı.
  bool _cameraSuspended = false;

  /// Bas-Konuş cümlesini komuta çevirip uygular (`features/voice/`).
  late final VoiceCommandHandler _voiceCommands;

  VoiceCommandHandler _createVoiceCommands() => VoiceCommandHandler(
    actions: this,
    audio: _audioCoordinator,
    haptics: _haptics,
    spatialAudio: _spatialAudio,
    sensorManager: _sensorManager,
    locationService: _locationService,
    permissions: _permissions,
    visionPipeline: _visionPipeline,
    assistant: _assistantEngine,
  );

  /// Kamera izni yok veya kamera açılamadı; geri dönüşte yeniden denenir.
  bool _cameraUnavailable = false;
  bool _isRecoveringAfterResume = false;

  /// Aktif mod tek kaynaktan okunur ([appModeProvider]).
  AppMode get _mode => ref.read(appModeProvider);
  DateTime? _awaitingTorchConsentUntil;

  // 1 / 2 / 3 dokunma ayrıştırıcısı (tek = sıradaki mod, çift = özet, üçlü = fener onayı)
  int _pendingTapCount = 0;
  Timer? _tapDecisionTimer;

  // --- Ekran durumu: [homeUiProvider] içinde tutulur ------------------------
  //
  // Ana ekran bu durumun tek yazarıdır; [_uiState] yazılan son değerin
  // kopyasıdır, böylece okumak için `ref` gerekmez (ekran kapandıktan sonra da).
  late final HomeUiNotifier _uiNotifier;
  late HomeUiState _uiState;

  void _patchUi(HomeUiState Function(HomeUiState state) change) {
    if (!mounted) return;
    _uiState = change(_uiState);
    _uiNotifier.replace(_uiState);
  }

  List<DetectionResult> get _detections => _uiState.detections;
  set _detections(List<DetectionResult> value) =>
      _patchUi((s) => s.copyWith(detections: value));
  DepthZoneSummary? get _depthSummary => _uiState.depthSummary;
  set _depthSummary(DepthZoneSummary? value) =>
      _patchUi((s) => s.copyWith(depthSummary: value));
  set _activeAlert(ObstacleAlert? value) =>
      _patchUi((s) => s.copyWith(activeAlert: value));
  bool get _isTorchOn => _uiState.isTorchOn;
  set _isTorchOn(bool value) => _patchUi((s) => s.copyWith(isTorchOn: value));
  bool get _isDropBeaconActive => _uiState.isDropBeaconActive;
  set _isDropBeaconActive(bool value) =>
      _patchUi((s) => s.copyWith(isDropBeaconActive: value));
  bool get _isMuted => _uiState.isMuted;
  set _isMuted(bool value) => _patchUi((s) => s.copyWith(isMuted: value));
  String get _statusBanner => _uiState.statusBanner;
  set _statusBanner(String value) => _patchUi(
    (s) => s.copyWith(statusBanner: _hidesMoney ? MoneyPrivacy.screen(value) : value),
  );
  set _lastTranscript(String value) =>
      _patchUi((s) => s.copyWith(lastTranscript: value));
  bool get _isListening => _uiState.isListening;
  set _isListening(bool value) =>
      _patchUi((s) => s.copyWith(isListening: value));
  bool get _volumeTriggerEnabled => _uiState.volumeTriggerEnabled;
  set _volumeTriggerEnabled(bool value) =>
      _patchUi((s) => s.copyWith(volumeTriggerEnabled: value));
  set _fps(double value) => _patchUi((s) => s.copyWith(fps: value));
  set _cameraError(String? value) =>
      _patchUi((s) => s.copyWith(cameraError: value));

  final List<StreamSubscription<dynamic>> _subs =
      <StreamSubscription<dynamic>>[];

  @override
  void initState() {
    super.initState();
    _uiNotifier = ref.read(homeUiProvider.notifier);
    _uiState = ref.read(homeUiProvider);
    // Tüm servisler burada okunur: ekran kapandıktan sonra `ref` kullanılamaz.
    _medication = ref.read(medicationReminderProvider);
    _medicationAlarm = ref.read(medicationAlarmProvider);
    _study = ref.read(studyProvider.notifier);
    _settings = ref.read(marketDatabaseProvider);
    _modes = _createModes();
    _voiceCommands = _createVoiceCommands();
    _foreground = ref.read(guidanceForegroundServiceProvider);
    _audioCoordinator.screenReaderSink = _sayWithScreenReader;
    _audioCoordinator.speechFilter = _filterSpeech;
    _audioCoordinator.onSpeechStarted = _onSpeechStarted;
    _audioCoordinator.quietSpeech = _isWhispered;
    WidgetsBinding.instance.addObserver(this);
    _audioCoordinator.onListeningEnded = _onListeningSessionEnded;
    _wireStreams();
    // Ses tuşu, BLE iskeleti ve simülasyon her zaman dinlenir (testte de).
    unawaited(_hardwareTriggers.start());
    // Testteki hazır yazısı [HomeUiNotifier.build] içinde belirlenir.
    if (widget.autoStartPlatformServices) {
      _bootstrapAllSystems();
    }
  }

  void _wireStreams() {
    _subs.add(_visionPipeline.analysisStream.listen(_onFrameAnalysis));
    _subs.add(_medicationAlarm.ringing.listen(_onMedicationRinging));
    _subs.add(_visionPipeline.currencyStream.listen(_onCurrencyDetections));
    _subs.add(_visionPipeline.moneyStream.listen(_onMoneyResult));
    _subs.add(_visionPipeline.ocrStream.listen(_onOcrResult));
    _subs.add(_visionPipeline.barcodeStream.listen(_onBarcode));
    _subs.add(_visionPipeline.packagingStream.listen(_onPackagingText));
    _subs.add(
      _visionPipeline.lightStream.listen(
        (light) => _checkCameraHealthAndLighting(light, DateTime.now()),
      ),
    );
    _subs.add(
      _visionPipeline.fpsStream.listen((fps) {
        if (mounted) _fps = fps;
      }),
    );
    _subs.add(
      _visionPipeline.aiReadyStream.listen((ready) {
        if (!mounted) return;
        _statusBanner = ready
            ? 'Yapay zeka aktif — merdiven, engel ve derinlik taranıyor.'
            : 'Yapay zeka modeli yüklenemedi, engel uyarısı veremiyorum.';
      }),
    );
    _subs.add(_sensorManager.readingStream.listen(_onSensorReading));
    _subs.add(
      _sensorManager.spokenStatusStream.listen((msg) {
        if (!mounted || msg.isEmpty) return;
        _statusBanner = msg;
        unawaited(
          _audioCoordinator.speak(msg, priority: AudioPriority.userInteraction),
        );
      }),
    );
    _subs.add(_hardwareTriggers.triggers.listen(_onHardwareTrigger));
    _subs.add(_deviceSensors.events.listen(_onDeviceSensorEvent));
  }

  @override
  ReminderVoiceContext get reminderContext => ReminderVoiceContext(
    modeActive: _mode == AppMode.reminder || _medication.hasSelection,
    awaitingAnswer: _medication.isAwaitingAnswer,
    awaitedSlot: _medication.awaitedSlot,
  );

  @override
  Future<String> handleMedication(MedicationCommand command) =>
      _medication.handle(command);

  void _suspendForBackground() {
    _cameraSuspended = true;
    _audioCoordinator.silenceAll();
    _audioInterruptions.pausePolling();
    // Denetleyici eşzamanlı olarak bırakılır; önizleme hemen yeniden çizilsin.
    final suspended = _visionPipeline.suspendCamera();
    if (mounted) setState(() {});
    unawaited(suspended);
  }

  // --- ModeHost: mod denetleyicilerinin ekrana erişimi ----------------------

  @override
  bool get isMuted => _isMuted;

  @override
  bool get isDropBeaconActive => _isDropBeaconActive;

  @override
  bool get isListening => _isListening;

  @override
  void showStatus(String text) {
    if (mounted) _statusBanner = text;
  }

  @override
  void showDetections(
    List<DetectionResult> detections, {
    DepthZoneSummary? depth,
  }) {
    if (!mounted) return;
    // Gizli modda paranın kutusu ve değeri ekranda da görünmez.
    _detections = _hidesMoney ? const <DetectionResult>[] : detections;
    if (depth != null) _depthSummary = depth;
  }

  @override
  void showAlert(ObstacleAlert? alert) {
    if (mounted) _activeAlert = alert;
  }

  @override
  Future<void> dispatchAlert(ObstacleAlert alert) =>
      _dispatchAlertFeedback(alert);

  @override
  void reportLostItem(LostItemSnapshot snapshot) {
    if (mounted) ref.read(lostItemControllerProvider.notifier).report(snapshot);
  }

  @override
  void announceLostItem(String text, {bool important = false}) {
    if (mounted) ref.read(lostItemControllerProvider.notifier).announce(text, important: important);
  }

  @override
  void clearLostItem() {
    if (mounted) ref.read(lostItemControllerProvider.notifier).clear();
  }

  // --- Görüntü nöbetçisi ------------------------------------------------------

  Future<void> _recoverVision(VisionFault fault) async {
    if (fault != VisionFault.noFrames) {
      await _visionPipeline.loadAiModels(reload: true);
      return;
    }
    if (_isRestartingCamera) return;
    _isRestartingCamera = true;
    try {
      await _visionPipeline.restartCamera();
      // Bu sırada arka plana geçildiyse kamera açık kalmasın.
      if (_cameraSuspended) await _visionPipeline.suspendCamera();
    } finally {
      _isRestartingCamera = false;
      // Önizleme yeni kamera denetleyicisini çizsin.
      if (mounted) {
        _isTorchOn = _visionPipeline.isTorchOn;
        setState(() {});
      }
    }
  }

  // --- Kare akışları: aktif modun denetleyicisine dağıtılır ------------------

  void _onFrameAnalysis(FrameAnalysisResult analysis) {
    final now = DateTime.now();
    _checkCameraHealthAndLighting(analysis.depthSummary, now);
    _modes.of(_mode).onFrameAnalysis(analysis, now);
  }

  void _onCurrencyDetections(List<DetectionResult> detections) {
    _modes.of(_mode).onCurrencyDetections(detections, DateTime.now());
  }

  void _onMoneyResult(MoneyResult result) {
    _modes.of(_mode).onMoneyResult(result, DateTime.now());
  }

  void _onOcrResult(OcrScanResult result) {
    _modes.of(_mode).onOcrResult(result, DateTime.now());
  }

  void _onBarcode(ProductBarcode code) {
    _modes.of(_mode).onBarcode(code, DateTime.now());
  }

  void _onPackagingText(PackagingText text) {
    _modes.of(_mode).onPackagingText(text, DateTime.now());
  }

  bool get _hasSubFunctions => _modes.of(_mode).subFunctions.length > 1;

  /// Kullanıcının doğrudan isteğine verilen cevap: titreşim, ekran ve ses.
  Future<void> _sayNow(String text) async {
    showStatus(text);
    if (!widget.autoStartPlatformServices) return;
    unawaited(_haptics.triggerModeSwitch());
    await _audioCoordinator.speak(text, priority: AudioPriority.userInteraction);
  }

  @override
  Future<void> stopActive() async {
    if (_isListening) {
      await _voiceAssistant.cancelListening();
      return;
    }
    if (_isDropBeaconActive) return _stopDropBeacon(announce: true);
    if (_medicationRinging) return _silenceMedicationAlarm();
    _practiceRun++;
    await _audioCoordinator.silenceAll();
    await _sayNow(_modes.of(_mode).stopActive() ?? 'Durdum.');
  }

  /// Fiziksel prototip olmadan donanım düğmesini taklit eder (testler ve geliştirici paneli).
  @visibleForTesting
  void simulateHardwareTrigger(HardwareTrigger trigger) =>
      _simulatedTriggers.simulate(trigger);

  /// Tek dokunma veya sağa/sola kaydırma ile 5 mod arasında döngüsel geçer.
  Future<void> _cycleMode({bool reverse = false}) async {
    await _switchToMode(reverse ? _mode.previous : _mode.next);
  }

  /// Moda geçer; her geçişte o moda özgü titreşim + kısa ses + sesli onay verir.
  Future<void> _switchToMode(
    AppMode targetMode, {
    String? spokenOverride,
  }) async {
    final previous = _mode;
    _practiceRun++;
    if (targetMode != previous) {
      _modes.of(previous).onExit();
      _study.modeChanged();
    }
    _visionPipeline.setMode(targetMode);
    _decisionEngine.resetCooldowns();
    _currencyVisionEngine.reset();

    final announcement = spokenOverride ?? targetMode.spokenAnnouncement;
    ref.read(appModeProvider.notifier).select(targetMode);
    _detections = const <DetectionResult>[];
    _activeAlert = null;
    _statusBanner = announcement;

    if (widget.autoStartPlatformServices) {
      unawaited(_haptics.triggerModeEntered(targetMode));
      await _audioCoordinator.playCue(_modes.of(targetMode).earcon);
      final explain = targetMode == AppMode.money &&
          !_amountVoiceExplained &&
          _amountVoice == AmountVoice.private &&
          !_spatialAudio.isHeadphoneConnected;
      if (explain) _amountVoiceExplained = true;
      await _audioCoordinator.speak(
        explain ? '$announcement ${MoneyPrivacy.intro}' : announcement,
        priority: AudioPriority.userInteraction,
      );
    }
  }

  @override
  AppMode get currentMode => _mode;

  @override
  AppMode? get lastOpenMode => ref.read(appModeProvider.notifier).lastOpenMode;

  @override
  String describeSearchCapabilities() => LostItemCatalog.capabilities(
    household: _visionPipeline.householdModelAvailable,
  );

  /// "Aramayı durdur": süren kayıp eşya aramasını bitirir.
  @override
  Future<void> stopLostItemSearch() async {
    final msg = _modes.lostItem.cancelSearch()
        ? 'Arama durduruldu.'
        : 'Şu an aranan bir eşya yok.';
    if (mounted) _statusBanner = msg;
    if (widget.autoStartPlatformServices) {
      await _audioCoordinator.speak(
        msg,
        priority: AudioPriority.userInteraction,
      );
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // TalkBack açılıp kapanınca MediaQuery değişir ve burası yeniden çalışır.
    _audioCoordinator.screenReaderActive = screenReaderSpeaks(context);
  }

  /// Koordinatör bir dinleme oturumunu kapattığında (her neden için bir kez) çağrılır.
  void _onListeningSessionEnded(int session, ListeningEndReason reason) {
    // Söylenen metin kayda yazılmaz; yalnızca oturumun nasıl bittiği yazılır.
    log.info(_tag, 'Dinleme bitti: ${reason.name}');
    unawaited(_haptics.triggerListeningStop());
    if (reason == ListeningEndReason.timeout) {
      // Emniyet zamanlayıcısı kapattı; STT motoru hâlâ açıksa onu da durdur.
      unawaited(_voiceAssistant.cancelListening());
    }
    if (!mounted) return;
    _isListening = false;
    switch (reason) {
      case ListeningEndReason.noSpeech:
      case ListeningEndReason.timeout:
        _study.commandNotHeard();
        _statusBanner = 'Seni duyamadım. Tekrar denemek için uzun bas.';
      case ListeningEndReason.error:
        _study.commandNotHeard();
        _statusBanner = 'Konuşma tanıma cevap vermedi. Tekrar denemek için uzun bas.';
      case ListeningEndReason.networkUnavailable:
        _study.commandNotHeard();
        unawaited(_haptics.triggerError());
        _statusBanner = 'İnternet bağlantısı yok, sesli komut çalışmıyor.';
      case ListeningEndReason.microphoneDenied:
        unawaited(_haptics.triggerError());
        _statusBanner = 'Mikrofon izni yok.';
      case ListeningEndReason.startFailed:
        _statusBanner = 'Mikrofon veya Türkçe konuşma tanıma başlatılamadı.';
      case ListeningEndReason.onDeviceUnavailable:
        unawaited(_haptics.triggerError());
        _statusBanner = 'Sesin internetteki konuşma hizmetine gidecek. İzin vermek için yeniden uzun bas.';
      case ListeningEndReason.cancelled:
        _statusBanner = 'Dinleme kapatıldı.';
      case ListeningEndReason.result:
        break;
    }
  }

  // --- VoiceCommandActions: sesli komutların ekrandaki karşılıkları ---------

  @override
  bool get awaitingTorchConsent =>
      _awaitingTorchConsentUntil != null &&
      DateTime.now().isBefore(_awaitingTorchConsentUntil!);

  @override
  void clearTorchConsent() => _awaitingTorchConsentUntil = null;

  @override
  Future<void> setTorch(bool enable, {required String spoken}) =>
      _setTorch(enable, spoken: spoken);

  @override
  Future<void> setMuted(bool muted) => _toggleMute(forceMute: muted);

  @override
  Future<void> runAudioTest() => _runGuidedAudioTest();

  @override
  Future<void> speakCurrentLocation() => _speakCurrentLocation();

  @override
  Future<void> switchToMode(AppMode mode) => _switchToMode(mode);

  @override
  Future<void> startLostItemSearch(ItemQuery query) => _startLostItemSearch(query);

  @override
  Future<void> resumeLostItemSearch() async {
    final query = _modes.lostItem.lastQuery;
    if (query != null) return _startLostItemSearch(query);
    const msg = 'Devam edecek bir arama yok. Ne aradığını söyle.';
    if (mounted) _statusBanner = msg;
    if (widget.autoStartPlatformServices) {
      await _audioCoordinator.speak(msg, priority: AudioPriority.userInteraction);
    }
  }

  @override
  Future<void> repeatLastAnnouncement() => _repeatLastAnnouncement();

  @override
  String describeScene() => _modes.freeWalk.buildSummary();

  @override
  void openDeveloperPanel() => _openHardwareSheet();

  @override
  void openLostItemTestPanel() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.black,
      builder: (_) => LostItemTestSheet(
        onSpeak: (text) async {
          if (!widget.autoStartPlatformServices) return;
          await _audioCoordinator.speak(text, priority: AudioPriority.userInteraction);
        },
      ),
    );
  }

  // --- Gizlilik: para tutarı ve konuşma tanıma -------------------------------

  bool get _hidesMoney =>
      _amountVoice != AmountVoice.aloud && mounted && _mode == AppMode.money;

  @override
  Future<String> disallowOnlineSpeech() async {
    _voiceAssistant.allowOnlineSpeech = false;
    await _saveSetting(onlineSpeechKey, false);
    return 'İnternetli konuşma kapandı. Sesin telefondan çıkmayacak.'
        '${_voiceAssistant.needsOnlineConsent ? ' Bu telefonda sesli komutlar çalışmayacak.' : ''}';
  }

  @override
  Future<String> setAmountVoice(AmountVoice voice) async {
    _amountVoice = voice;
    _amountVoiceExplained = true;
    if (_hidesMoney) _detections = const <DetectionResult>[];
    await _saveText(amountVoiceKey, voice.name);
    return MoneyPrivacy.message(voice);
  }

  @override
  Future<String> setCoinsEnabled(bool enabled) async {
    _modes.money.flags = MoneyFeatureFlags(coinsEnabled: enabled);
    await _saveText(coinsEnabledKey, enabled ? null : coinsOff);
    return enabled
        ? 'Madeni paraları da sayıyorum.'
        : 'Madeni paraları saymıyorum, yalnızca banknotlar.';
  }

  @override
  String answerChange(String question) => _modes.money.answerChange(question);

  @override
  Future<String> openReceiptReader() async {
    if (_mode != AppMode.money) await _switchToMode(AppMode.money);
    return _modes.money.selectSubFunction(2);
  }

  @override
  Future<void> practiceMoneyCodes() async {
    final run = ++_practiceRun;
    bool stopped() => !mounted || run != _practiceRun;
    const intro = 'Titreşim kodları. Durdurmak için dur de ya da ses kısma tuşunu basılı tut.';
    showStatus(intro);
    if (!widget.autoStartPlatformServices) return;
    Future<void> say(String text) async {
      await _audioCoordinator.speak(text, priority: AudioPriority.userInteraction);
      final limit = DateTime.now().add(const Duration(seconds: 10));
      while (_audioCoordinator.isSpeechBusy && !stopped() && DateTime.now().isBefore(limit)) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }

    await say(intro);
    for (final MapEntry(key: lira, value: code) in MoneyPrivacy.codes.entries) {
      if (stopped()) return;
      await say('${MoneyPrivacy.names[lira]}, ${MoneyPrivacy.describeCode(lira)}.');
      if (stopped()) return;
      await _haptics.triggerCode(code);
      final length = HapticService.codePattern(code).fold<int>(0, (a, b) => a + b);
      await Future<void>.delayed(Duration(milliseconds: length + 700));
    }
    if (!stopped()) await say('Kodlar bitti. Tekrar dinlemek için titreşim kodlarını öğret de.');
  }

  @override
  void openStudyPanel() => unawaited(_openStudyPanel());

  @override
  Future<String?> handleMarket(MarketCommand command) async {
    switch (command.type) {
      case MarketCommandType.openSettings:
        _openMarketSheet((onSpeak) => MarketSettingsSheet(onSpeak: onSpeak));
        return 'Market ayarları açıldı.';
      case MarketCommandType.openTestPanel:
        _openMarketSheet((onSpeak) => MarketTestSheet(onSpeak: onSpeak));
        return 'Market deneme sayfası açıldı.';
      case MarketCommandType.readPrice when _mode != AppMode.market:
        await _switchToMode(AppMode.market);
      default:
        break;
    }
    return _modes.market.handle(command);
  }

  @override
  void openMoneyEvalPanel() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.black,
      builder: (_) => MoneyEvalSheet(
        onSpeak: (text) async {
          if (!widget.autoStartPlatformServices) return;
          await _audioCoordinator.speak(text, priority: AudioPriority.userInteraction);
        },
      ),
    );
  }

  @override
  Future<String> runMoneyCommand(VoiceCommandType command) async {
    if (_mode != AppMode.money) await _switchToMode(AppMode.money);
    final money = _modes.money;
    return switch (command) {
      VoiceCommandType.moneyStartCounting => money.startCounting(),
      VoiceCommandType.moneyFinishCounting => money.finishCounting(),
      VoiceCommandType.moneyUndoLast => money.undoLast(),
      VoiceCommandType.moneyResetCounting => money.resetCounting(),
      _ => money.describeTotal(),
    };
  }

  /// Para panelindeki düğmeler: sesli komutla aynı işi yapar ve söyler.
  Future<void> _pressMoney(VoiceCommandType command) async =>
      _sayNow(await runMoneyCommand(command));

  @override
  String markTrialFalseAlarm() => ref.read(trialLogProvider.notifier).markFalseAlarm();

  @override
  String markTrialCorrect() => ref.read(trialLogProvider.notifier).markLastCorrect();

  @override
  String describeTrialSummary() => ref.read(trialLogProvider).summary.spoken;

  @override
  void openMapPanel() => _openMapSheet();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!widget.autoStartPlatformServices) return;
    if (state == AppLifecycleState.paused) {
      _inBackground = true;
      unawaited(_enterBackground());
    } else if (state == AppLifecycleState.resumed) {
      _inBackground = false;
      unawaited(_refreshMedication());
      unawaited(_recoverAfterResume());
    }
  }

  @override
  void dispose() {
    _tapDecisionTimer?.cancel();
    _visionTimer?.cancel();
    _audioCoordinator
      ..screenReaderSink = null
      ..speechFilter = null
      ..onSpeechStarted = null
      ..quietSpeech = null;
    WidgetsBinding.instance.removeObserver(this);
    for (final sub in _subs) {
      sub.cancel();
    }
    // Servisleri sağlayıcılar kapatır; burada yalnızca ekranın abonelikleri bırakılır.
    if (_audioCoordinator.onListeningEnded == _onListeningSessionEnded) {
      _audioCoordinator.onListeningEnded = null;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Mod veya ekran durumu değişince yeniden çizilir.
    final mode = ref.watch(appModeProvider);
    final ui = ref.watch(homeUiProvider);
    ref.listen<LostItemUiState>(lostItemControllerProvider, _onLostItemState);
    ref.listen<MarketUiState>(marketControllerProvider, _onMarketState);
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(
          children: <Widget>[
            // 1. ÜST ÇUBUK: Aktif mod ikonu + başlık + sensör durumu + Tekrarla / Sustur
            TopHud(
              mode: mode,
              ui: ui,
              sensorManager: _sensorManager,
              onReplay: () => unawaited(_repeatLastAnnouncement()),
              onToggleMute: () => unawaited(_toggleMute()),
              onFinishStudyTask: ref.watch(studyProvider.select((s) => s.active != null))
                  ? () {
                      _study.stop();
                      openStudyPanel();
                    }
                  : null,
            ),

            // 2. ORTA CANLI KAMERA ALANI + KUTU ÇİZİMİ + TELEMETRİ + GÖZSÜZ HAREKETLER
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  CameraViewport(
                    mode: mode,
                    ui: ui,
                    cameraController: _visionPipeline.cameraController,
                    spatialAudio: _spatialAudio,
                    onTap: _handleScreenTap,
                    onLongPress: () => unawaited(_startPushToTalk()),
                    onHorizontalSwipe: _handleHorizontalSwipe,
                    onVerticalSwipe: _handleVerticalSwipe,
                    onModeSummary: () => unawaited(_speakActiveModeSummary()),
                    accessibilityActions: _accessibilityActions,
                  ),
                  // Dokunma alanından yer kapmaz: dokunuş karttan kameraya geçer.
                  if (mode == AppMode.market)
                    const Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: IgnorePointer(child: MarketStatusCard()),
                    ),
                  if (mode == AppMode.money)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: MoneyPanel(
                        tally: _modes.money.tally,
                        hidden: _hidesMoney,
                        onStart: () => unawaited(_pressMoney(VoiceCommandType.moneyStartCounting)),
                        onUndo: () => unawaited(_pressMoney(VoiceCommandType.moneyUndoLast)),
                        onFinish: () => unawaited(_pressMoney(VoiceCommandType.moneyFinishCounting)),
                      ),
                    ),
                ],
              ),
            ),

            // 3. ALT PANEL: Canlı Durum Kartı + 'Şimdi Oku' & 'Sesli Asistan' + 5 Mod Sekmesi
            BottomPanel(
              mode: mode,
              ui: ui,
              onReadNow: () => unawaited(_speakActiveModeSummary()),
              onVoiceAssistant: () => unawaited(_startPushToTalk()),
              onModeSelected: (m) => unawaited(_switchToMode(m)),
            ),
          ],
        ),
      ),
    );
  }
}
