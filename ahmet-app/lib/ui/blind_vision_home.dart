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
import '../features/reminder/application/medication_reminder_controller.dart';
import '../features/reminder/domain/medication_command.dart';
import '../services/audio/audio_coordinator.dart';
import '../services/audio/audio_interruption_service.dart';
import '../services/audio/binaural_synthesizer.dart' show Earcon;
import '../services/audio/haptic_service.dart';
import '../services/audio/on_device_speech.dart';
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
  AmountVoice _amountVoice = AmountVoice.private;

  /// Tutarın titreşimle bildirileceği bu açılışta söylendi mi?
  bool _amountVoiceExplained = false;

  /// Titreşim alıştırmasının numarası; değişince süren alıştırma durur.
  int _practiceRun = 0;

  /// Telefonun internetsiz anlayamadığı söylendi; onay için ikinci uzun basma bekleniyor.
  DateTime? _onlineSpeechOfferedAt;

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

  static const String _tag = 'AnaEkran';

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

  void _onMedicationRinging(bool ringing) {
    _medicationRinging = ringing;
    _audioCoordinator.externalAlarmActive = ringing;
    if (ringing) {
      showStatus('İLAÇ ALARMI. İçtiysen uzun bas ve içtim de. Susturmak için bir kez dokun.');
    } else {
      // Alarm ekranından "içtim" denmiş olabilir.
      unawaited(_medication.refresh());
    }
  }

  /// Uygulama alarm çalarken açıldıysa çalma olayı kaçmıştır; durumu okur.
  Future<void> _refreshMedication() async {
    await _medication.refresh();
    if (mounted && _medication.isRinging && !_medicationRinging) {
      _onMedicationRinging(true);
    }
  }

  Future<void> _silenceMedicationAlarm() async {
    await _medicationAlarm.silence();
    await _audioCoordinator.speak(
      'Alarm sustu. İçtim demezsen 10 dakika sonra tekrar hatırlatırım.',
      priority: AudioPriority.userInteraction,
    );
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

  Future<void> _bootstrapAllSystems() async {
    unawaited(_refreshMedication());
    await _loadPrivacySettings();
    final permissionIssues = await _permissions.requestAll();

    await _spatialAudio.initialize();
    await _voiceAssistant.initialize();
    _deviceSensors.start();
    _sensorManager.initialize();
    _wireAudioInterruptions();
    _subs.add(
      _foreground.stoppedByUser.listen(
        (_) => unawaited(_onForegroundStoppedByUser()),
      ),
    );
    unawaited(_audioInterruptions.start());

    // Sıfır ayarlı tak-çalıştır ESP32 otomatik bağlantısı (donanım yoksa sessizce kamera modunda kalır)
    unawaited(_sensorManager.autoConnectIfAvailable(silentIfNone: true));

    final locationDenied = permissionIssues.any(
      (i) => i.permission == AppPermission.location,
    );
    if (!locationDenied) {
      // GPS konum izni ile adres bilgisini arka planda hemen aç
      unawaited(_locationService.startTracking());
    }

    final cameraDenied = permissionIssues.any(
      (i) => i.permission == AppPermission.camera,
    );
    String? cameraFailure;
    if (!cameraDenied) {
      try {
        await _visionPipeline.initialize();
      } catch (e, st) {
        log.error(_tag, 'Kamera başlatılamadı', e, st);
        cameraFailure = 'Kamera açılamadı. Başka bir uygulama kamerayı kullanıyor olabilir; onu kapatıp BlindVision\'a geri dön.';
      }
    }
    _cameraUnavailable = cameraDenied || cameraFailure != null;

    if (mounted) {
      _cameraError = _cameraUnavailable
          ? (cameraFailure ?? 'Kamera izni verilmedi.')
          : null;
      _statusBanner = _cameraUnavailable
          ? (cameraFailure ?? 'Kamera izni gerekli.')
          : (_visionPipeline.isYoloReady
                ? 'Yapay zeka aktif — çevre taranıyor.'
                : 'Kamera hazır. Yapay zeka motoru başlatılıyor...');
    }

    final permissionText = PermissionService.spokenSummary(permissionIssues);
    final greeting = StringBuffer('BlindVision hazır. ');
    if (!_cameraUnavailable) {
      greeting.write(
        '${_mode.spokenAnnouncement} Mod değiştirmek için ekrana bir kez dokun veya yana kaydır. '
        'Konuşmak için ekrana uzun bas veya ses kısma tuşuna bas. Yardım için yardım de.',
      );
    } else if (cameraFailure != null) {
      greeting.write(cameraFailure);
    }
    if (permissionText != null) greeting.write(' $permissionText');
    await _audioCoordinator.speak(
      greeting.toString(),
      priority: AudioPriority.userInteraction,
    );
    if (permissionIssues.any((i) => i.permission.critical)) {
      unawaited(_haptics.triggerError());
    }
    if (!mounted) return;
    _visionTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _checkVision(),
    );

    // Ekran kilitlenince de engel uyarıları sürsün (Android ön plan servisi).
    await _startBackgroundGuidance(permissionIssues);

    // Kamera veya mikrofon kalıcı olarak reddedildiyse ayarları bir kez aç.
    await _permissions.openSettingsForCriticalIfNeeded(permissionIssues);
  }

  /// Android ön plan servisini yalnızca izni verilmiş türlerle başlatır.
  /// Uygulama görünürken çağrılmalı (Android 14+ kuralı).
  Future<void> _startBackgroundGuidance(List<PermissionIssue> issues) async {
    if (!widget.autoStartPlatformServices ||
        !_foreground.isSupported ||
        _foregroundStoppedByUser ||
        _inBackground) {
      return;
    }
    await _foreground.start(
      camera: !issues.any((i) => i.permission == AppPermission.camera),
      microphone: !issues.any((i) => i.permission == AppPermission.microphone),
    );
  }

  /// Bildirimdeki "Durdur": arka plandaysak kamerayı ve sesleri hemen bırak.
  Future<void> _onForegroundStoppedByUser() async {
    _foregroundStoppedByUser = true;
    if (!_inBackground) return;
    await _audioCoordinator.speak(
      'Arka plan rehberliği durduruldu. Devam etmek için BlindVision\'ı aç.',
      priority: AudioPriority.userInteraction,
    );
    if (_inBackground) _suspendForBackground();
  }

  /// Arka plana geçiş. Ön plan servisi çalışıyorsa kamera, engel uyarıları ve
  /// çağrı algılama sürer; çalışmıyorsa Android kamerayı geri alacağı için
  /// kamera bırakılır ve sesler susturulur.
  Future<void> _enterBackground() async {
    // Ekran kapalıyken dinleme açık kalmasın; mikrofon kilidi asılı kalmasın.
    await _voiceAssistant.cancelListening();
    if (await _foreground.refreshRunning()) {
      log.info(_tag, 'Arka planda rehberlik sürüyor (ön plan servisi)');
      return;
    }
    if (_inBackground) _suspendForBackground();
  }

  void _suspendForBackground() {
    _cameraSuspended = true;
    _audioCoordinator.silenceAll();
    _audioInterruptions.pausePolling();
    // Denetleyici eşzamanlı olarak bırakılır; önizleme hemen yeniden çizilsin.
    final suspended = _visionPipeline.suspendCamera();
    if (mounted) setState(() {});
    unawaited(suspended);
  }

  /// Çağrı / sistem kesintisi: ses hattını askıya al, bitince devam et.
  void _wireAudioInterruptions() {
    _subs.add(
      _audioInterruptions.changes.listen((change) {
        unawaited(_onAudioInterruption(change));
      }),
    );
    _subs.add(
      _audioInterruptions.becameNoisy.listen((_) {
        unawaited(
          _audioCoordinator.speak(
            'Kulaklık çıkarıldı, sesler hoparlörden gelecek.',
            priority: AudioPriority.userInteraction,
          ),
        );
      }),
    );
  }

  Future<void> _onAudioInterruption(AudioInterruptionChange change) async {
    if (change.suspended) {
      await _voiceAssistant.cancelListening();
      await _audioCoordinator.suspendOutput();
      if (mounted) {
        _statusBanner = change.reason == AudioSuspendReason.phoneCall
            ? 'Telefon görüşmesi sürüyor — sesli rehberlik duraklatıldı.'
            : 'Ses başka bir uygulama tarafından kesildi — rehberlik duraklatıldı.';
      }
      return;
    }
    _audioCoordinator.resumeOutput();
    const msg = 'Sesli rehberlik devam ediyor.';
    if (mounted) _statusBanner = msg;
    await _audioCoordinator.speak(msg, priority: AudioPriority.userInteraction);
  }

  /// Uygulama ön plana dönünce izinleri ve kamerayı yeniden denetler;
  /// izin ayarlardan sonradan verildiyse kamerayı sıfırdan kurar.
  Future<void> _recoverAfterResume() async {
    if (_isRecoveringAfterResume) return;
    _isRecoveringAfterResume = true;
    try {
      _audioInterruptions.resumePolling();
      final issues = await _permissions.checkAll();
      final cameraDenied = issues.any(
        (i) => i.permission == AppPermission.camera,
      );

      if (cameraDenied) {
        _cameraUnavailable = true;
        final issue = issues.firstWhere(
          (i) => i.permission == AppPermission.camera,
        );
        if (mounted) {
          _cameraError = 'Kamera izni verilmedi.';
          _statusBanner = issue.spokenProblem;
        }
        await _audioCoordinator.speak(
          issue.spokenMessage,
          priority: AudioPriority.userInteraction,
        );
        return;
      }

      final wasUnavailable = _cameraUnavailable;
      final ok = await _visionPipeline.resumeCamera();
      _cameraSuspended = false;
      _cameraUnavailable = !ok;
      if (!mounted) return;
      _isTorchOn = _visionPipeline.isTorchOn;
      _cameraError = ok ? null : 'Kamera yeniden açılamadı.';
      if (!ok) {
        _statusBanner = 'Kamera yeniden açılamadı.';
      } else if (wasUnavailable) {
        _statusBanner = 'Kamera açıldı.';
      }
      if (!ok) {
        unawaited(_haptics.triggerError());
        await _audioCoordinator.speak(
          'Kamera yeniden açılamadı. Uygulamayı kapatıp tekrar açmayı dene.',
          priority: AudioPriority.userInteraction,
        );
      } else if (wasUnavailable) {
        await _audioCoordinator.speak(
          'Kamera açıldı. ${_mode.spokenAnnouncement}',
          priority: AudioPriority.userInteraction,
        );
      }
      if (!issues.any((i) => i.permission == AppPermission.location)) {
        unawaited(_locationService.startTracking());
      }
      if (ok) await _startBackgroundGuidance(issues);
    } finally {
      _isRecoveringAfterResume = false;
    }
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

  /// Kayıp eşya durumunun tek seferlik yan etkileri (`ref.listen`):
  /// duyurular konuşulur, "bulundu" belirgin titreşim, VLM'e geçiş hafif
  /// titreşim. Sürekli bip/titreşim burada değil, arama servisindedir.
  void _onLostItemState(LostItemUiState? prev, LostItemUiState next) {
    if (!widget.autoStartPlatformServices) return;
    final suppressed = _isMuted || _isDropBeaconActive;
    final a = next.announcement;
    if (a != null && a.id != prev?.announcement?.id && !suppressed) {
      unawaited(_audioCoordinator.speak(
        a.text,
        priority: next.bulunduDurumu == SearchStatus.found
            ? AudioPriority.criticalResult
            : a.important
            ? AudioPriority.userInteraction
            : AudioPriority.normalAnnouncement,
      ));
    }
    if (next.bulunduDurumu == SearchStatus.found && prev?.bulunduDurumu != SearchStatus.found) {
      unawaited(_haptics.triggerFound());
    }
    if (next.aktifAlgilamaKatmani == DetectorLayer.localVlm &&
        prev?.aktifAlgilamaKatmani != DetectorLayer.localVlm &&
        next.isSearching &&
        !suppressed) {
      unawaited(_haptics.triggerModeSwitch());
    }
  }

  /// Market durumunun tek seferlik yan etkileri (`ref.listen`): cümle, kısa
  /// ses ve titreşim.
  void _onMarketState(MarketUiState? prev, MarketUiState next) {
    if (next.taramaDurumu == ScanStatus.lookingUp && prev?.taramaDurumu != ScanStatus.lookingUp) {
      // Barkod okundu: paketi çevirmeyi bırakabilir.
      if (widget.autoStartPlatformServices && !_isMuted) unawaited(_haptics.triggerModeSwitch());
    }
    final a = next.announcement;
    if (a == null || a.id == prev?.announcement?.id) return;
    showStatus(a.text);
    if (widget.autoStartPlatformServices) unawaited(_announceMarket(a));
  }

  Future<void> _announceMarket(MarketAnnouncement a) async {
    // Alerjen titreşimi sessizdeyken de verilir.
    switch (a.cue) {
      case MarketCue.allergen:
        unawaited(_haptics.triggerAllergenWarning());
      case MarketCue.error:
        if (!_isMuted) unawaited(_haptics.triggerError());
      case MarketCue.found || MarketCue.none:
        break;
    }
    // Mikrofon açıkken ya da ilaç alarmı çalarken konuşulamaz; önemli cümle
    // kaybolmasın diye birkaç kez denenir.
    for (var attempt = 0; attempt < 6; attempt++) {
      if (!mounted || _isMuted || _isDropBeaconActive) return;
      final latest = ref.read(marketControllerProvider).announcement;
      if (attempt > 0 && latest?.id != a.id && a.cue != MarketCue.allergen) return;
      if (attempt == 0 && a.cue == MarketCue.allergen) await _audioCoordinator.playCue(Earcon.allergen);
      final spoken = await _audioCoordinator.speak(
        a.text,
        priority: a.cue == MarketCue.allergen
            ? AudioPriority.criticalResult
            : a.important
            ? AudioPriority.userInteraction
            : AudioPriority.normalAnnouncement,
      );
      if (spoken || !a.important) return;
      await Future<void>.delayed(const Duration(milliseconds: 1500));
    }
  }

  // --- Görüntü nöbetçisi ------------------------------------------------------

  void _checkVision() {
    if (!mounted) return;
    if (_cameraUnavailable ||
        _cameraSuspended ||
        _isRecoveringAfterResume ||
        _isRestartingCamera ||
        _visionPipeline.isCapturingPhoto ||
        _mode == AppMode.reminder) { // hatırlatıcı kamera kullanmaz
      _visionWatchdog.pause();
      return;
    }
    final report = _visionWatchdog.check(
      DateTime.now(),
      analysisExpected: _mode.usesObstacleDetection,
      aiReady: _visionPipeline.isYoloReady,
      aiFailed: _visionPipeline.aiLoadFailed,
      lastFrameAt: _visionPipeline.lastFrameAt,
      lastAnalysisAt: _visionPipeline.lastAnalysisAt,
    );
    if (report != null) unawaited(_announceVisionReport(report));
  }

  /// Görüntü durduğunda: eski kutular silinir, kullanıcıya söylenir ve
  /// kamera / model yeniden başlatılır.
  Future<void> _announceVisionReport(VisionReport report) async {
    final recovered = report.kind == VisionReportKind.recovered;
    if (!recovered) {
      _detections = const <DetectionResult>[];
      _depthSummary = null;
      _activeAlert = null;
    }
    if (!_isListening) _statusBanner = report.message;
    if (report.kind != VisionReportKind.retry) {
      log.warning(_tag, 'Görüntü nöbetçisi: ${report.fault.name} (${report.kind.name})');
      unawaited(recovered ? _haptics.triggerModeSwitch() : _haptics.triggerError());
      if (!recovered) unawaited(_recoverVision(report.fault));
    }
    // Sessiz modda titreşim ve ekran yazısı yeter; susturma ayarı bozulmaz.
    if (_isMuted) return;
    // İlaç alarmı çalarken anlaşılmaz; alarm susunca söylenir.
    if (_medicationRinging) {
      if (!recovered) _visionWatchdog.postpone();
      return;
    }
    final spoken = await _audioCoordinator.speak(
      report.message,
      priority: recovered
          ? AudioPriority.userInteraction
          : AudioPriority.criticalObstacle,
    );
    if (!spoken && !recovered) _visionWatchdog.postpone();
  }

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

  /// Ses tuşu, BLE düğme veya simülasyondan gelen donanım komutu.
  void _onHardwareTrigger(HardwareTrigger trigger) => _onGesture(switch (trigger) {
    HardwareTrigger.pushToTalk => InputGesture.keyShort,
    HardwareTrigger.stopActive => InputGesture.keyLong,
    HardwareTrigger.describeScene => InputGesture.keySecondary,
    HardwareTrigger.nextMode => InputGesture.swipeLeft,
    HardwareTrigger.previousMode => InputGesture.swipeRight,
  });

  bool get _hasSubFunctions => _modes.of(_mode).subFunctions.length > 1;

  /// Dokunma, kaydırma ve tuşların tek giriş noktası ([InputArbitration]).
  void _onGesture(InputGesture gesture) => unawaited(
    switch (InputArbitration.resolve(gesture, hasSubFunctions: _hasSubFunctions)) {
      InputAction.nextMode => _cycleMode(),
      InputAction.previousMode => _cycleMode(reverse: true),
      InputAction.modeSummary => _speakActiveModeSummary(),
      InputAction.torch => _handleTripleTapTorch(),
      InputAction.pushToTalk => _startPushToTalk(),
      InputAction.nextSubFunction => _cycleSubFunction(),
      InputAction.previousSubFunction => _cycleSubFunction(reverse: true),
      InputAction.whereAmI => _speakCurrentLocation(),
      InputAction.toggleMute => _toggleMute(),
      InputAction.stopActive => stopActive(),
    },
  );

  /// Para ve Market'te dikey kaydırma: sıradaki alt işlev.
  Future<void> _cycleSubFunction({bool reverse = false}) async {
    final controller = _modes.of(_mode);
    final count = controller.subFunctions.length;
    if (count < 2) return;
    final next = (controller.subFunctionIndex + (reverse ? -1 : 1) + count) % count;
    await _sayNow(await controller.selectSubFunction(next));
  }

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

  /// Kamera kapalı/örtülü uyarısı (#7) ve sesli onaylı düşük ışık fener önerisi (#3).
  void _checkCameraHealthAndLighting(DepthZoneSummary depth, DateTime now) {
    if (_isDropBeaconActive || _isListening) return;
    final prompt = _cameraHealth.evaluate(
      depth,
      now,
      torchOn: _isTorchOn,
      speechBusy: _audioCoordinator.isSpeechBusy,
    );
    if (prompt == null) return;
    if (prompt.issue == CameraHealthIssue.darkEnvironment) {
      // Kullanıcı "feneri aç" der veya üç kez dokunursa onay sayılır.
      _awaitingTorchConsentUntil = now.add(const Duration(seconds: 25));
    }
    showStatus(prompt.message);
    unawaited(
      _audioCoordinator.speak(
        prompt.message,
        priority: AudioPriority.normalAnnouncement,
      ),
    );
  }

  /// Dahili ivmeölçerden gelen düşme / yerden alma olayları (#6).
  Future<void> _onDeviceSensorEvent(DeviceSensorEvent event) async {
    if (event.type == DeviceSensorEventType.dropDetected) {
      if (_isDropBeaconActive) return;
      if (mounted) {
        _isDropBeaconActive = true;
        _statusBanner =
            'TELEFON DÜŞTÜ! Bulmak için sesi takip et (Durdurmak için dokun)';
      }
      unawaited(_haptics.triggerCriticalObstacle());
      await _audioCoordinator.speak(
        'Telefon düştü! Beni bulmak için sesi takip et. Durdurmak için ekrana dokun veya beni eline al.',
        priority: AudioPriority.userInteraction,
      );
      // Bulucu sinyal cümle bitince başlar; üst üste binerse ikisi de anlaşılmaz.
      final giveUpAt = DateTime.now().add(const Duration(seconds: 12));
      while (mounted &&
          _isDropBeaconActive &&
          _audioCoordinator.isSpeechBusy &&
          DateTime.now().isBefore(giveUpAt)) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      if (mounted && _isDropBeaconActive) {
        await _spatialAudio.startDropBeacon();
      }
    } else if (event.type == DeviceSensorEventType.pickedUp) {
      await _stopDropBeacon(announce: true);
    }
  }

  Future<void> _stopDropBeacon({bool announce = true}) async {
    if (!_isDropBeaconActive) return;
    await _spatialAudio.stopDropBeacon();
    await _deviceSensors.acknowledgePickup();
    if (mounted) {
      _isDropBeaconActive = false;
      _statusBanner = 'Telefon alındı, bulucu ses durduruldu.';
    }
    if (announce) {
      await _audioCoordinator.speak(
        'Telefon alındı, bulucu ses durduruldu.',
        priority: AudioPriority.userInteraction,
      );
    }
  }

  /// 1 / 2 / 3 dokunma ayrıştırıcısı:
  /// Mikrofon açıkken dokunma, dinlemeyi bitirir (mod değişmez).
  /// - 1 dokunma: Düşme bulucu aktifse yalnızca onu durdurur; değilse sıradaki
  ///   moda geçer ve yeni modu sesli söyler.
  /// - 2 dokunma: Aktif modun kısa özetini okur (Yürüyüşte detaylı çevre tarifi).
  /// - 3 dokunma: Fener onayı sorar veya feneri açar/kapatır (#3).
  void _handleScreenTap() {
    if (_isDropBeaconActive) {
      _pendingTapCount = 0;
      _tapDecisionTimer?.cancel();
      unawaited(_stopDropBeacon(announce: true));
      return;
    }

    if (_medicationRinging) {
      _pendingTapCount = 0;
      _tapDecisionTimer?.cancel();
      unawaited(_silenceMedicationAlarm());
      return;
    }

    // Dinlerken mod değiştirmek anonsu mikrofona karıştırır: dokunma "bitti" sayılır.
    if (_isListening) {
      _pendingTapCount = 0;
      _tapDecisionTimer?.cancel();
      unawaited(_startPushToTalk());
      return;
    }

    _pendingTapCount++;
    _tapDecisionTimer?.cancel();

    if (_pendingTapCount >= 3) {
      _pendingTapCount = 0;
      _onGesture(InputGesture.tripleTap);
      return;
    }

    _tapDecisionTimer = Timer(const Duration(milliseconds: 280), () {
      final taps = _pendingTapCount;
      _pendingTapCount = 0;
      if (!mounted) return;
      if (taps == 1) {
        _onGesture(InputGesture.tap);
      } else if (taps == 2) {
        _onGesture(InputGesture.doubleTap);
      }
    });
  }

  /// 3 kez dokunma -> Fener kapalıysa önce sorar (veya karanlık onayı bekleniyorsa açar),
  /// açıksa kapatır.
  Future<void> _handleTripleTapTorch() async {
    final now = DateTime.now();
    if (_isTorchOn) {
      await _setTorch(false, spoken: 'Fener kapatıldı.');
      return;
    }

    final hasPendingConsent =
        _awaitingTorchConsentUntil != null &&
        now.isBefore(_awaitingTorchConsentUntil!);

    if (hasPendingConsent) {
      _awaitingTorchConsentUntil = null;
      await _setTorch(true, spoken: 'Fener açıldı.');
      return;
    }

    // İlk üçlü dokunuşta önce kullanıcıya sor ve 15 sn onay penceresi aç
    _awaitingTorchConsentUntil = now.add(const Duration(seconds: 15));
    const askMsg =
        'Feneri açayım mı? Onaylamak için tekrar üç kez dokun veya feneri aç de.';
    if (mounted) _statusBanner = askMsg;
    if (widget.autoStartPlatformServices) {
      unawaited(_haptics.triggerModeSwitch());
      await _audioCoordinator.speak(
        askMsg,
        priority: AudioPriority.userInteraction,
      );
    }
  }

  Future<void> _setTorch(bool enable, {required String spoken}) async {
    if (widget.autoStartPlatformServices) {
      final ok = await _visionPipeline.setTorchEnabled(enable);
      if (mounted) {
        _isTorchOn = ok ? enable : _isTorchOn;
        _statusBanner = ok ? spoken : 'Bu cihazda kamera feneri açılamadı.';
      }
      await _audioCoordinator.speak(
        ok ? spoken : 'Bu cihazda kamera feneri açılamadı.',
        priority: AudioPriority.userInteraction,
      );
    } else if (mounted) {
      _isTorchOn = enable;
      _statusBanner = spoken;
    }
  }

  void _onSensorReading(SensorReading reading) {
    // Kamera nesne göremese bile (cam kapı / ayna / karanlık) ultrasonik < 120 cm
    // geldiği anda derhal şeffaf engel güvenlik değerlendirmesini tetikle.
    if (!_mode.usesObstacleDetection) return;
    final alert = _decisionEngine.evaluate(
      detections: _detections,
      sensorReading: reading,
      depthSummary: _depthSummary,
      speechChannelBusy: _audioCoordinator.isSpeechBusy,
      criticalSpeechChannelBusy: _audioCoordinator.isCriticalSpeechBusy,
      isNewFrame: false, // kutular son kamera karesinden, yalnızca mesafe yeni
    );
    if (alert == null) return;
    if (!alert.isTransparentObstacleWarning) {
      // Kameranın gördüğü engeli bir sonraki kare söyler; burada konuşulmayan
      // uyarının tekrar hakkı ve bekleme süresi yakılmasın.
      _decisionEngine.rollbackSpoken(alert);
      return;
    }
    if (mounted) {
      _activeAlert = alert;
      if (alert.spokenMessage != null) {
        _statusBanner = alert.spokenMessage!;
      }
    }
    _dispatchAlertFeedback(alert);
  }

  Future<void> _dispatchAlertFeedback(ObstacleAlert alert) async {
    if (_isMuted) {
      // Sessiz modda acil engel titreşimle bildirilir. Konuşmayla aynı kural
      // geçerli: aynı yerde duran engel en fazla üç kez titreşir.
      if (alert.shouldVibrate && alert.shouldSpeak) {
        unawaited(_haptics.triggerCriticalObstacle());
      }
      return;
    }
    if (alert.shouldVibrate) {
      unawaited(_haptics.triggerCriticalObstacle());
    }
    // Yakın engel ilaç alarmından önce gelir; alarm 1 dakika sonra yine çalar.
    if (_medicationRinging &&
        alert.urgency == AlertUrgency.critical &&
        alert.shouldSpeak) {
      await _medicationAlarm.defer();
    }
    // Kesin Tek Ses Hakemi: Konuşma ve 3B sonar asla aynı anda çakışmaz.
    // Eğer konuşma meşguliyetten elendiyse cooldown'ı geri al ki kanal açılınca hemen konuşsun.
    final spoke = await _audioCoordinator.handleObstacleAlert(alert);
    if (alert.shouldSpeak && !spoke) {
      _decisionEngine.rollbackSpoken(alert);
    }
  }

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

  /// "Çantamı bul" / "Mavi kupa nerede?": aranabiliyorsa Kayıp Eşya moduna
  /// geçip aramayı başlatır; aranamıyorsa (model yok, çevrimdışı) bunu
  /// açıkça söyler.
  Future<void> _startLostItemSearch(ItemQuery query) async {
    final unavailable = _modes.lostItem.unavailableMessage(query);
    if (unavailable != null) {
      final msg = unavailable;
      if (mounted) _statusBanner = msg;
      if (widget.autoStartPlatformServices) {
        unawaited(_haptics.triggerError());
        await _audioCoordinator.playCue(Earcon.error);
        await _audioCoordinator.speak(
          msg,
          priority: AudioPriority.userInteraction,
        );
      }
      return;
    }
    final capitalized = _modes.lostItem.beginSearch(query);
    if (_mode == AppMode.lostItem) {
      if (mounted) _statusBanner = capitalized;
      if (widget.autoStartPlatformServices) {
        await _audioCoordinator.speak(
          capitalized,
          priority: AudioPriority.userInteraction,
        );
      }
    } else {
      // Hedef mod lostItem olduğu için _switchToMode aramayı temizlemez.
      await _switchToMode(AppMode.lostItem, spokenOverride: capitalized);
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

  /// Yukarı kaydırma veya sesli "Neredeyim?" -> Canlı GPS adresini doğrudan sesli okur.
  Future<void> _speakCurrentLocation() async {
    final loc = _locationService.snapshot;
    final msg = loc.spokenLocation;
    // Konum yoksa veya takip durduysa "tekrar dene" gerçekten işe yarasın.
    if (widget.autoStartPlatformServices &&
        (!loc.isTracking || !loc.isAddressCurrent)) {
      unawaited(_locationService.startTracking());
    }
    if (mounted) _statusBanner = msg;
    if (widget.autoStartPlatformServices) {
      await _audioCoordinator.speak(
        msg,
        priority: AudioPriority.userInteraction,
      );
    }
  }

  /// Aşağı kaydırma veya "Sus" / "Devam et" -> Arka plan uyarılarını susturur / açar.
  Future<void> _toggleMute({bool? forceMute}) async {
    if (_isDropBeaconActive) {
      await _stopDropBeacon(announce: true);
      return;
    }
    final nextMuted = forceMute ?? !_isMuted;
    _isMuted = nextMuted;
    _statusBanner = nextMuted
        ? 'Sessiz moda alındı. Acil engelde yalnızca titreşim veririm. Devam için aşağı kaydır veya devam et de.'
        : 'Sesli rehberlik devam ediyor.';
    if (nextMuted) {
      await _audioCoordinator.silenceAll();
    }
    // Sessizdeyken titreşimle geçen engeller ses açılınca yeniden söylensin.
    _decisionEngine.resetCooldowns();
    if (widget.autoStartPlatformServices) {
      unawaited(_haptics.triggerModeSwitch());
      await _audioCoordinator.speak(
        nextMuted
            ? 'Sessiz moda alındı. Acil engelde yalnızca titreşim veririm. Devam etmek için aşağı kaydır veya devam et de.'
            : 'Sesli rehberlik devam ediyor.',
        priority: AudioPriority.userInteraction,
      );
    }
  }

  /// Tek dokunuşla son anonsu veya aktif modun özetini tekrarlar (Bilal Flutter üst HUD butonu).
  Future<void> _repeatLastAnnouncement() async {
    // Arama sürüyorsa son cümle değil, aramanın güncel durumu söylenir.
    final searchStatus = _mode == AppMode.lostItem ? _modes.lostItem.repeat(DateTime.now()) : null;
    if (searchStatus != null && mounted) _statusBanner = searchStatus;
    final text = searchStatus ??
        // Ekranda tutar gizlidir; kulaklık varsa tekrar yine söylenebilmeli.
        (_hidesMoney ? _modes.money.buildSummary() : null) ??
        (_statusBanner.trim().isNotEmpty ? _statusBanner : _mode.spokenAnnouncement);
    if (widget.autoStartPlatformServices) {
      unawaited(_haptics.triggerModeSwitch());
      await _audioCoordinator.speak(
        text,
        priority: AudioPriority.userInteraction,
      );
    }
  }

  /// Çift dokunma, "Şimdi Oku" ve Ses Açma tuşu -> Aktif modun kısa özetini
  /// bekleme süresi olmadan okur. Serbest Yürüyüşte bu, detaylı çevre tarifidir.
  Future<void> _speakActiveModeSummary() async {
    final summary = _modes.of(_mode).buildSummary();
    if (mounted) _statusBanner = summary;
    if (widget.autoStartPlatformServices) {
      unawaited(_haptics.triggerModeSwitch());
      await _audioCoordinator.speak(
        summary,
        priority: AudioPriority.userInteraction,
      );
    }
  }

  /// Sesli "Ses testi yap" komutu -> Ekrana bakmadan Sol / Orta / Sağ 3B kulaklık testi.
  Future<void> _runGuidedAudioTest() async {
    await _audioCoordinator.silenceAll();
    if (!widget.autoStartPlatformServices) {
      if (mounted) _statusBanner = '3B ses testi tamamlandı.';
      return;
    }

    const steps = <({String label, double azimuth})>[
      (label: 'Sol', azimuth: -0.95),
      (label: 'Orta', azimuth: 0.0),
      (label: 'Sağ', azimuth: 0.95),
    ];

    if (mounted) _statusBanner = '3B kulaklık yön testi yapılıyor...';
    for (final step in steps) {
      await _audioCoordinator.speak(
        step.label,
        priority: AudioPriority.userInteraction,
      );
      await Future<void>.delayed(const Duration(milliseconds: 650));
      await _spatialAudio.playTestCue(azimuth: step.azimuth);
      await Future<void>.delayed(const Duration(milliseconds: 550));
    }
    const done = 'Üç boyutlu ses testi tamamlandı.';
    if (mounted) _statusBanner = done;
    await _audioCoordinator.speak(
      done,
      priority: AudioPriority.userInteraction,
    );
  }

  /// Ekran okuyucu (TalkBack / VoiceOver) eylemleri: kaydırma jestlerinin karşılığı.
  Map<EyesFreeAction, VoidCallback> get _accessibilityActions =>
      <EyesFreeAction, VoidCallback>{
        EyesFreeAction.nextMode: () => unawaited(_cycleMode()),
        EyesFreeAction.previousMode: () => unawaited(_cycleMode(reverse: true)),
        EyesFreeAction.modeSummary: () => unawaited(_speakActiveModeSummary()),
        EyesFreeAction.voiceCommand: () => unawaited(_startPushToTalk()),
        if (_hasSubFunctions) ...<EyesFreeAction, VoidCallback>{
          EyesFreeAction.nextSubFunction: () => unawaited(_cycleSubFunction()),
          EyesFreeAction.previousSubFunction: () =>
              unawaited(_cycleSubFunction(reverse: true)),
        },
        EyesFreeAction.whereAmI: () => unawaited(_speakCurrentLocation()),
        EyesFreeAction.toggleMute: () => unawaited(_toggleMute()),
        EyesFreeAction.toggleTorch: () => unawaited(_handleTripleTapTorch()),
        EyesFreeAction.stopActive: () => unawaited(stopActive()),
      };

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // TalkBack açılıp kapanınca MediaQuery değişir ve burası yeniden çalışır.
    _audioCoordinator.screenReaderActive = screenReaderSpeaks(context);
  }

  /// TalkBack açıkken konuşma: cümle canlı bölgeye yazılır, TalkBack okur.
  /// Aynı cümle art arda gelirse sona boşluk eklenip çıkarılır; canlı bölge
  /// yalnızca metin değişince okunduğu için tekrar da duyulur.
  void _sayWithScreenReader(String text, AudioPriority priority) {
    final current = _uiState.screenReaderText;
    final next = current.trimRight() == text
        ? (current.endsWith(' ') ? text : '$text ')
        : text;
    _patchUi((s) => s.copyWith(screenReaderText: next));
  }

  /// Yatay kaydırma -> Modlar arası ileri/geri geçiş.
  void _handleHorizontalSwipe(DragEndDetails details) {
    final v = details.primaryVelocity ?? 0;
    if (v.abs() < 350) return;
    _onGesture(v > 0 ? InputGesture.swipeRight : InputGesture.swipeLeft);
  }

  /// Dikey kaydırma -> Yukarı = "Neredeyim?" konum oku; Aşağı = Sustur / Devam et.
  void _handleVerticalSwipe(DragEndDetails details) {
    final v = details.primaryVelocity ?? 0;
    if (v.abs() < 350) return;
    _onGesture(v < 0 ? InputGesture.swipeUp : InputGesture.swipeDown);
  }

  /// Açık Bas-Konuş oturumunun numarası (yoksa `null`).
  int? _listeningSession;

  Future<void> _startPushToTalk() async {
    if (_isListening) {
      // İkinci basış = "bitti": söylenen varsa işlenir. Oturumun kapanışı ve
      // mikrofon kilidinin açılması yalnızca STT bitiş olayından (veya emniyet
      // zamanlayıcısından) gelir; burada kilide dokunulmaz.
      final session = _listeningSession;
      final hadSttSession = await _voiceAssistant.stopListening();
      if (!hadSttSession) {
        // STT henüz başlamadıysa (açılış sesi çalarken basıldı) oturumu doğrudan kapat.
        if (session != null) {
          await _audioCoordinator.endListening(
            session,
            ListeningEndReason.cancelled,
          );
        } else if (mounted) {
          _isListening = false;
        }
      }
      return;
    }

    _isListening = true;
    _lastTranscript = '';
    _statusBanner = 'Dinliyorum... Sorunu söyle.';

    if (!widget.autoStartPlatformServices) return;

    if (_acceptsOnlineSpeech()) {
      _isListening = false;
      _voiceAssistant.allowOnlineSpeech = true;
      await _saveSetting(onlineSpeechKey, true);
      const msg = 'İnternetli konuşma açıldı. Kapatmak için internetli konuşmayı kapat de. Şimdi uzun basıp konuşabilirsin.';
      showStatus(msg);
      await _audioCoordinator.speak(msg, priority: AudioPriority.userInteraction);
      return;
    }

    if (_audioCoordinator.isOutputSuspended) {
      // Görüşme sürerken mikrofon açılmaz; titreşimle bildir.
      unawaited(_haptics.triggerError());
      if (mounted) {
        _isListening = false;
        _statusBanner = 'Görüşme sürerken sesli komut kullanılamaz.';
      }
      return;
    }

    // Alarm sesi mikrofona karışmasın; içilmediyse 10 dakika sonra yine çalar.
    if (_medicationRinging) await _medicationAlarm.silence();

    final session = await _audioCoordinator.beginListening();
    _listeningSession = session;
    unawaited(_haptics.triggerListeningStart());
    // Açılış sesi çalarken kullanıcı vazgeçtiyse STT'yi hiç başlatma.
    if (!_audioCoordinator.isListeningSession(session)) return;

    final started = await _voiceAssistant.startListening(
      onPartialResult: (partial) {
        if (mounted) _lastTranscript = partial;
      },
      onEnded: (reason, words, alternatives) =>
          unawaited(_onSttEnded(session, reason, words, alternatives)),
    );

    if (!started) {
      await _audioCoordinator.endListening(
        session,
        _voiceAssistant.needsOnlineConsent
            ? ListeningEndReason.onDeviceUnavailable
            : ListeningEndReason.startFailed,
      );
    }
  }

  /// STT oturumu bitti: kilidi koordinatör üzerinden (tek noktadan) aç,
  /// anlamlı bir metin geldiyse komutu işle.
  Future<void> _onSttEnded(
    int session,
    ListeningEndReason reason,
    String heard,
    List<String> alternatives,
  ) async {
    final accepted = await _audioCoordinator.endListening(session, reason);
    // Söylenen metin kayda yazılmaz; yalnızca oturumun nasıl bittiği yazılır.
    log.info(
      _tag,
      'Dinleme bitti: ${reason.name}, ${alternatives.length} başka tahmin',
    );
    if (!accepted || reason != ListeningEndReason.result) return;
    final words = VoiceCommandRouter.chooseBest(
      heard,
      alternatives,
      awaitingTorchConsent: awaitingTorchConsent,
      reminder: reminderContext,
      marketActive: _mode == AppMode.market,
    );
    if (mounted) {
      _lastTranscript = words;
      _statusBanner = 'Analiz ediliyor: "$words"';
    }
    _countCommand(words);
    await _voiceCommands.handle(words);
  }

  /// Test Modu'nun gördüğü komut türü; söylenen cümle verilmez.
  void _countCommand(String words) {
    final cmd = VoiceCommandRouter.parse(
      words,
      awaitingTorchConsent: awaitingTorchConsent,
      reminder: reminderContext,
      marketActive: _mode == AppMode.market,
    );
    _study.commandHeard(
      <String?>[cmd.type.name, cmd.market?.type.name, cmd.targetMode?.name, cmd.lostItem].nonNulls.join(':'),
    );
  }

  /// Koordinatör bir dinleme oturumunu kapattığında (her neden için bir kez) çağrılır.
  void _onListeningSessionEnded(int session, ListeningEndReason reason) {
    if (_listeningSession == session) _listeningSession = null;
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
      case ListeningEndReason.error:
        _study.commandNotHeard();
        _statusBanner = 'Seni duyamadım. Tekrar denemek için uzun bas.';
      case ListeningEndReason.startFailed:
        _statusBanner = 'Mikrofon veya Türkçe konuşma tanıma başlatılamadı.';
      case ListeningEndReason.onDeviceUnavailable:
        _onlineSpeechOfferedAt = DateTime.now();
        unawaited(_haptics.triggerError());
        _statusBanner = 'Telefon konuşmayı internetsiz anlayamıyor. İzin için bir kez daha uzun bas.';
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

  /// Tutar hoparlörden söylenmeyecek mi? Kullanıcının kendi söylediği
  /// tutarların hesabı ("para üstü 35 lira") gizlenmez.
  bool _keepsPrivate(String text) =>
      _hidesMoney &&
      _amountVoice == AmountVoice.private &&
      !_spatialAudio.isHeadphoneConnected &&
      text != _modes.money.publicAnswer;

  bool _isWhispered(String text) =>
      _hidesMoney &&
      _amountVoice == AmountVoice.whisper &&
      !_spatialAudio.isHeadphoneConnected &&
      MoneyPrivacy.mentionsAmount(text);

  String _filterSpeech(String text) =>
      _keepsPrivate(text) ? MoneyPrivacy.speech(text) : text;

  void _onSpeechStarted(String text) {
    _study.responseStarted();
    if (!_keepsPrivate(text)) return;
    final code = MoneyPrivacy.codes[MoneyPrivacy.singleNote(text)];
    if (code != null) unawaited(_haptics.triggerCode(code, leadMs: 1800));
  }

  Future<void> _loadPrivacySettings() async {
    // Takılan bir veritabanı uygulamanın açılışını bekletmesin.
    const limit = Duration(seconds: 2);
    try {
      _amountVoice = AmountVoice.fromName(
        await _settings.setting(amountVoiceKey).timeout(limit),
      );
      _modes.money.flags = MoneyFeatureFlags(
        coinsEnabled:
            await _settings.setting(coinsEnabledKey).timeout(limit) != null,
      );
      _voiceAssistant.allowOnlineSpeech =
          await _settings.setting(onlineSpeechKey).timeout(limit) != null;
    } catch (e, st) {
      log.warning(_tag, 'Gizlilik ayarları okunamadı', e, st);
    }
  }

  Future<void> _saveSetting(String key, bool enabled) =>
      _saveText(key, enabled ? '1' : null);

  Future<void> _saveText(String key, String? value) async {
    if (!widget.autoStartPlatformServices) return;
    try {
      await _settings.setSetting(key, value);
    } catch (e, st) {
      log.warning(_tag, 'Gizlilik ayarı yazılamadı', e, st);
    }
  }

  /// Uyarı cümlesi bittikten sonraki uzun basma izin sayılır. Cümle sürerken
  /// basan kullanıcı neye izin verdiğini duymamış olabilir.
  bool _acceptsOnlineSpeech() {
    final offeredAt = _onlineSpeechOfferedAt;
    if (offeredAt == null || _audioCoordinator.isSpeechBusy) return false;
    _onlineSpeechOfferedAt = null;
    return _voiceAssistant.needsOnlineConsent &&
        DateTime.now().difference(offeredAt) < const Duration(minutes: 1);
  }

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
    await _saveSetting(coinsEnabledKey, enabled);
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

  Future<void> _openStudyPanel() async {
    if (widget.autoStartPlatformServices) {
      await _voiceAssistant.refreshOnDeviceSpeech();
    }
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.black,
      builder: (_) => StudySheet(
        checks: <String, bool>{
          'Konuşma telefonun içinde tanınıyor':
              _voiceAssistant.onDeviceSpeech == OnDeviceSpeech.ready,
          'Kulaklık bağlı': _spatialAudio.isHeadphoneConnected,
        },
      ),
    );
  }

  void _openMarketSheet(Widget Function(Future<void> Function(String) onSpeak) build) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.black,
      builder: (_) => build((text) async {
        if (!widget.autoStartPlatformServices) return;
        await _audioCoordinator.speak(text, priority: AudioPriority.userInteraction);
      }),
    );
  }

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

  @override
  String markTrialFalseAlarm() => ref.read(trialLogProvider.notifier).markFalseAlarm();

  @override
  String markTrialCorrect() => ref.read(trialLogProvider.notifier).markLastCorrect();

  @override
  String describeTrialSummary() => ref.read(trialLogProvider).summary.spoken;

  @override
  void openMapPanel() => _openMapSheet();

  void _openMapSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.black,
      builder: (_) => MapNavigationSheet(
        locationService: _locationService,
        enableMapTiles: widget.autoStartPlatformServices,
        onSpeak: (text) async {
          await _audioCoordinator.speak(
            text,
            priority: AudioPriority.userInteraction,
          );
        },
        onRequestVoiceDestination: _startPushToTalk,
      ),
    );
  }

  void _openHardwareSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.black,
      builder: (_) => HardwareSettingsSheet(
        sensorManager: _sensorManager,
        spatialAudio: _spatialAudio,
        volumeTriggerEnabled: _volumeTriggerEnabled,
        onBeforeTestCue: _audioCoordinator.silenceAll,
        onVolumeTriggerChanged: (enabled) {
          _volumeTriggerEnabled = enabled;
          _volumeKeys.keyService.setVolumeKeyTriggerEnabled(enabled);
        },
      ),
    );
  }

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
