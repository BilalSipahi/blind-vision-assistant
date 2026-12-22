import 'dart:async';

import 'package:camera/camera.dart';
import 'package:material_ui/material_ui.dart';

import '../core/engines/currency_parser.dart';
import '../core/engines/decision_engine.dart';
import '../core/engines/local_assistant_engine.dart';
import '../core/engines/lost_item_catalog.dart';
import '../core/engines/object_finder_engine.dart';
import '../core/engines/voice_command_router.dart';
import '../core/models/app_mode.dart';
import '../core/models/depth_zone_summary.dart';
import '../core/models/detection_result.dart';
import '../core/models/obstacle_alert.dart';
import '../core/models/sensor_reading.dart';
import '../services/audio/audio_coordinator.dart';
import '../services/audio/audio_interruption_service.dart';
import '../services/audio/binaural_synthesizer.dart' show Earcon;
import '../services/audio/haptic_service.dart';
import '../services/audio/spatial_audio_service.dart';
import '../services/audio/voice_assistant_service.dart';
import '../services/hardware/device_sensors_service.dart';
import '../services/hardware/hardware_trigger_source.dart';
import '../services/location/location_navigation_service.dart';
import '../services/logging/app_logger.dart';
import '../services/permissions/permission_service.dart';
import '../services/sensor/sensor_connection_manager.dart';
import '../services/sensor/sensor_connection_state.dart';
import '../services/vision/ocr_vision_service.dart';
import '../services/vision/vision_pipeline_service.dart';
import '../services/vision/yolo_service.dart';
import 'sheets/hardware_sheet.dart';
import 'sheets/map_sheet.dart';
import 'widgets/detection_overlay_painter.dart';

/// Tek Tam Ekran "Sıfır Karmaşa" Görme Engelli Erişilebilir Ana Ekranı.
///
/// Etkileşim Kuralları (Eyes-Free / TalkBack Uyumlu):
/// - Açılır açılmaz HD arka kamera + Letterbox YOLOv8n + Tek Ses Hakemi + GPS aktif olur.
/// - Ekrana İKİ KEZ DOKUNMA (Çift Dokunma): Mod değiştirir (Nesne -> Metin/İlaç OCR -> TL Para).
///   Tek dokunma yanlışlıkla mod değiştirmez.
/// - Ekrana UZUN BASMA veya SES KISMA / KULAKLIK TUŞU: Bas-Konuş Türkçe asistanı açar.
/// - Üst çubuktan Harita (GPS + Google Maps yürüme rotası) ve Bağlantı (3B Ses/USB/BT) açılır.
class BlindVisionHome extends StatefulWidget {
  const BlindVisionHome({
    super.key,
    this.autoStartPlatformServices = true,
  });

  /// Widget testlerinde kamera/GPS donanımını başlatmadan arayüzü doğrulamak için.
  final bool autoStartPlatformServices;

  @override
  State<BlindVisionHome> createState() => _BlindVisionHomeState();
}

class _BlindVisionHomeState extends State<BlindVisionHome>
    with WidgetsBindingObserver {
  final DecisionEngine _decisionEngine = DecisionEngine();
  final CurrencyVisionEngine _currencyVisionEngine = CurrencyVisionEngine();
  late final LocalAssistantEngine _assistantEngine =
      LocalAssistantEngine(decisionEngine: _decisionEngine);
  late final ObjectFinderEngine _objectFinder =
      ObjectFinderEngine(decisionEngine: _decisionEngine);

  final SpatialAudioService _spatialAudio = SpatialAudioService();
  final VoiceAssistantService _voiceAssistant = VoiceAssistantService();
  final HapticService _haptics = HapticService();
  late final AudioCoordinator _audioCoordinator = AudioCoordinator.fromServices(
    voice: _voiceAssistant,
    spatial: _spatialAudio,
    haptics: _haptics,
  )..onListeningEnded = _onListeningSessionEnded;
  final VolumeKeyTriggerSource _volumeKeys = VolumeKeyTriggerSource();
  final SimulatedTriggerSource _simulatedTriggers = SimulatedTriggerSource();
  late final HardwareTriggerHub _hardwareTriggers = HardwareTriggerHub(
    sources: <HardwareTriggerSource>[_volumeKeys, _simulatedTriggers, BleTriggerSource()],
  );
  final DeviceSensorsService _deviceSensors = DeviceSensorsService();
  final LocationNavigationService _locationService = LocationNavigationService();
  late final SensorConnectionManager _sensorManager = SensorConnectionManager(
    enablePlatformChannels: widget.autoStartPlatformServices,
  );
  final VisionPipelineService _visionPipeline = VisionPipelineService();
  final PermissionService _permissions = PermissionService();
  final AudioInterruptionService _audioInterruptions = AudioInterruptionService();

  static const String _tag = 'AnaEkran';

  /// Kamera izni yok veya kamera açılamadı; geri dönüşte yeniden denenir.
  bool _cameraUnavailable = false;
  bool _isRecoveringAfterResume = false;

  AppMode _mode = AppMode.freeWalk;
  List<DetectionResult> _detections = const <DetectionResult>[];
  DepthZoneSummary? _depthSummary;
  ObstacleAlert? _activeAlert;
  DateTime _lastAlertAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastCurrencyVisionHitAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime? _darkSince;
  DateTime _lastDarkPromptAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime? _awaitingTorchConsentUntil;
  DateTime? _blockedLensSince;
  DateTime _lastBlockedLensAlertAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _isTorchOn = false;
  bool _isDropBeaconActive = false;
  bool _isMuted = false;

  // 1 / 2 / 3 dokunma ayrıştırıcısı (çift dokunma = mod, üçlü dokunma = fener onayı)
  int _pendingTapCount = 0;
  Timer? _tapDecisionTimer;

  String _statusBanner = 'BlindVision başlatılıyor...';
  String _lastTranscript = '';
  bool _isListening = false;
  bool _volumeTriggerEnabled = true;
  double _fps = 0.0;
  String? _cameraError;

  final List<StreamSubscription<dynamic>> _subs = <StreamSubscription<dynamic>>[];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _wireStreams();
    // Ses tuşu, BLE iskeleti ve simülasyon her zaman dinlenir (testte de).
    unawaited(_hardwareTriggers.start());
    if (widget.autoStartPlatformServices) {
      _bootstrapAllSystems();
    } else {
      _statusBanner =
          'Serbest Yürüyüş hazır. Mod için sağa veya sola kaydır, soru için uzun bas.';
    }
  }

  void _wireStreams() {
    _subs.add(
      _visionPipeline.analysisStream.listen(_onFrameAnalysis),
    );
    _subs.add(
      _visionPipeline.currencyStream.listen(_onCurrencyDetections),
    );
    _subs.add(
      _visionPipeline.ocrStream.listen(_onOcrResult),
    );
    _subs.add(
      _visionPipeline.fpsStream.listen((fps) {
        if (mounted) setState(() => _fps = fps);
      }),
    );
    _subs.add(
      _visionPipeline.aiReadyStream.listen((ready) {
        if (!mounted) return;
        setState(() {
          _statusBanner = ready
              ? 'Yapay zeka aktif — merdiven, engel ve derinlik taranıyor.'
              : 'Yapay zeka modeli yüklenemedi.';
        });
      }),
    );
    _subs.add(
      _sensorManager.readingStream.listen(_onSensorReading),
    );
    _subs.add(
      _sensorManager.spokenStatusStream.listen((msg) {
        if (!mounted || msg.isEmpty) return;
        setState(() => _statusBanner = msg);
        unawaited(
          _audioCoordinator.speak(
            msg,
            priority: AudioPriority.userInteraction,
          ),
        );
      }),
    );
    _subs.add(
      _hardwareTriggers.triggers.listen(_onHardwareTrigger),
    );
    _subs.add(
      _deviceSensors.events.listen(_onDeviceSensorEvent),
    );
  }

  Future<void> _bootstrapAllSystems() async {
    final permissionIssues = await _permissions.requestAll();

    await _spatialAudio.initialize();
    await _voiceAssistant.initialize();
    _deviceSensors.start();
    _sensorManager.initialize();
    _wireAudioInterruptions();
    unawaited(_audioInterruptions.start());

    // Sıfır ayarlı tak-çalıştır ESP32 otomatik bağlantısı (donanım yoksa sessizce kamera modunda kalır)
    unawaited(_sensorManager.autoConnectIfAvailable(silentIfNone: true));

    final locationDenied =
        permissionIssues.any((i) => i.permission == AppPermission.location);
    if (!locationDenied) {
      // GPS konum izni ile adres bilgisini arka planda hemen aç
      unawaited(_locationService.startTracking());
    }

    final cameraDenied =
        permissionIssues.any((i) => i.permission == AppPermission.camera);
    String? cameraFailure;
    if (!cameraDenied) {
      try {
        await _visionPipeline.initialize();
      } catch (e, st) {
        log.error(_tag, 'Kamera başlatılamadı', e, st);
        cameraFailure =
            'Kamera açılamadı. Başka bir uygulama kamerayı kullanıyor olabilir; onu kapatıp BlindVision\'a geri dön.';
      }
    }
    _cameraUnavailable = cameraDenied || cameraFailure != null;

    if (mounted) {
      setState(() {
        _cameraError = _cameraUnavailable
            ? (cameraFailure ?? 'Kamera izni verilmedi.')
            : null;
        _statusBanner = _cameraUnavailable
            ? (cameraFailure ?? 'Kamera izni gerekli.')
            : (_visionPipeline.isYoloReady
                ? 'Yapay zeka aktif — çevre taranıyor.'
                : 'Kamera hazır. Yapay zeka motoru başlatılıyor...');
      });
    }

    final permissionText = PermissionService.spokenSummary(permissionIssues);
    final greeting = StringBuffer('BlindVision hazır. ');
    if (!_cameraUnavailable) {
      greeting.write(
        '${_mode.spokenAnnouncement} Mod değiştirmek için sağa veya sola kaydır. '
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

    // Kamera veya mikrofon kalıcı olarak reddedildiyse ayarları bir kez aç.
    await _permissions.openSettingsForCriticalIfNeeded(permissionIssues);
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
        setState(() => _statusBanner = change.reason == AudioSuspendReason.phoneCall
            ? 'Telefon görüşmesi sürüyor — sesli rehberlik duraklatıldı.'
            : 'Ses başka bir uygulama tarafından kesildi — rehberlik duraklatıldı.');
      }
      return;
    }
    _audioCoordinator.resumeOutput();
    const msg = 'Sesli rehberlik devam ediyor.';
    if (mounted) setState(() => _statusBanner = msg);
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
      final cameraDenied =
          issues.any((i) => i.permission == AppPermission.camera);

      if (cameraDenied) {
        _cameraUnavailable = true;
        final issue = issues.firstWhere((i) => i.permission == AppPermission.camera);
        if (mounted) {
          setState(() {
            _cameraError = 'Kamera izni verilmedi.';
            _statusBanner = issue.spokenProblem;
          });
        }
        await _audioCoordinator.speak(
          issue.spokenMessage,
          priority: AudioPriority.userInteraction,
        );
        return;
      }

      final wasUnavailable = _cameraUnavailable;
      final ok = await _visionPipeline.resumeCamera();
      _cameraUnavailable = !ok;
      if (!mounted) return;
      setState(() {
        _isTorchOn = _visionPipeline.isTorchOn;
        _cameraError = ok ? null : 'Kamera yeniden açılamadı.';
        if (!ok) {
          _statusBanner = 'Kamera yeniden açılamadı.';
        } else if (wasUnavailable) {
          _statusBanner = 'Kamera açıldı.';
        }
      });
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
    } finally {
      _isRecoveringAfterResume = false;
    }
  }

  void _onFrameAnalysis(FrameAnalysisResult analysis) {
    final now = DateTime.now();
    final depth = analysis.depthSummary;

    // 1. Kamera kapalı/örtülü (#7 — habire uyarmaz, sadece gerçekten kapalıysa)
    //    ve karanlık ortam -> sesli onaylı fener önerisi (#3)
    _checkCameraHealthAndLighting(depth, now);

    // 2. Market modundayken ek mod açmadan trafik ışığı rengi ve yaya geçidi kontrolü (#5)
    if (_mode == AppMode.market) {
      final trafficOrCrosswalk = analysis.detections.where((d) {
        final mapped = _decisionEngine.getDisplayLabel(d.label);
        return mapped == 'kırmızı yaya ışığı' ||
            mapped == 'yeşil yaya ışığı' ||
            (mapped == 'trafik ışığı' && d.trafficLightColor != null);
      }).toList();
      final hasCrosswalk =
          depth.crosswalkConfidence >= _decisionEngine.crosswalkConfidenceThreshold;
      if (trafficOrCrosswalk.isNotEmpty || hasCrosswalk) {
        final alert = _decisionEngine.evaluate(
          detections: trafficOrCrosswalk,
          depthSummary: DepthZoneSummary(
            leftProximity: 0,
            centerProximity: 0,
            rightProximity: 0,
            hasCloseLeft: false,
            hasCloseCenter: false,
            hasCloseRight: false,
            crosswalkConfidence: depth.crosswalkConfidence,
          ),
          now: now,
          speechChannelBusy: _audioCoordinator.isSpeechBusy,
          criticalSpeechChannelBusy: _audioCoordinator.isCriticalSpeechBusy,
        );
        if (alert != null && alert.shouldSpeak) {
          if (mounted) {
            setState(() {
              _activeAlert = alert;
              _statusBanner = alert.spokenMessage ?? _statusBanner;
            });
          }
          _dispatchAlertFeedback(alert);
        }
      }
      return;
    }

    // 3. Serbest Yürüyüş / Kayıp Eşya: engel değerlendirmesi
    final alert = _decisionEngine.evaluate(
      detections: analysis.detections,
      sensorReading: _sensorManager.latestReading,
      depthSummary: depth,
      now: now,
      speechChannelBusy: _audioCoordinator.isSpeechBusy,
      criticalSpeechChannelBusy: _audioCoordinator.isCriticalSpeechBusy,
    );

    if (_mode == AppMode.lostItem) {
      _onLostItemFrame(analysis, alert, now);
      return;
    }

    // Detaylı çevre tarifi artık kendiliğinden okunmaz; çift dokunma veya
    // "detaylı anlat" ile istenir (bkz. [_speakActiveModeSummary]).
    if (mounted) {
      setState(() {
        _detections = analysis.detections;
        _depthSummary = depth;
        _activeAlert = alert;
        if (alert != null) {
          _lastAlertAt = now;
          if (alert.spokenMessage != null) {
            _statusBanner = alert.spokenMessage!;
          } else {
            final dist = DecisionEngine.formatTurkishDistance(alert.distanceCm);
            _statusBanner = '${alert.directionText} ${alert.objectLabel}, $dist';
          }
        } else if (!_isListening &&
            !_isDropBeaconActive &&
            now.difference(_lastAlertAt) >= const Duration(milliseconds: 2200)) {
          _statusBanner = 'Önün açık — çevre taranıyor.';
        }
      });
    }

    if (alert != null && !_isDropBeaconActive) {
      _dispatchAlertFeedback(alert);
    }
  }

  /// Ses tuşu, BLE düğme veya simülasyondan gelen donanım komutu.
  void _onHardwareTrigger(HardwareTrigger trigger) {
    switch (trigger) {
      case HardwareTrigger.pushToTalk:
        unawaited(_startPushToTalk());
      case HardwareTrigger.describeScene:
        unawaited(_speakActiveModeSummary());
      case HardwareTrigger.nextMode:
        unawaited(_cycleMode());
      case HardwareTrigger.previousMode:
        unawaited(_cycleMode(reverse: true));
    }
  }

  /// Fiziksel prototip olmadan donanım düğmesini taklit eder (testler ve geliştirici paneli).
  @visibleForTesting
  void simulateHardwareTrigger(HardwareTrigger trigger) =>
      _simulatedTriggers.simulate(trigger);

  /// Kayıp Eşya karesi: güvenlik için yalnızca ACİL engeller konuşulur;
  /// aranan eşya kadraja girerse yön ve mesafe söylenir (iskelet).
  void _onLostItemFrame(
    FrameAnalysisResult analysis,
    ObstacleAlert? alert,
    DateTime now,
  ) {
    final criticalAlert =
        alert != null && alert.urgency == AlertUrgency.critical ? alert : null;
    final feedback = _objectFinder.evaluate(
      detections: analysis.detections,
      sensorReading: _sensorManager.latestReading,
      now: now,
    );

    if (mounted) {
      setState(() {
        _detections = analysis.detections;
        _depthSummary = analysis.depthSummary;
        _activeAlert = criticalAlert;
        if (criticalAlert?.spokenMessage != null) {
          _statusBanner = criticalAlert!.spokenMessage!;
        } else if (feedback?.spokenHint != null) {
          _statusBanner = feedback!.spokenHint!;
        }
      });
    }

    if (criticalAlert != null) {
      _dispatchAlertFeedback(criticalAlert);
      return;
    }
    // Acil olmayan uyarının konuşma hakkı yakılmasın; kanal boşalınca yine söylenebilsin.
    if (alert != null && alert.shouldSpeak) {
      _decisionEngine.rollbackSpoken(alert);
    }

    if (_isMuted || _isDropBeaconActive || feedback == null || !feedback.found) {
      return;
    }
    final hint = feedback.spokenHint;
    if (hint != null) {
      unawaited(
        _audioCoordinator.speak(hint, priority: AudioPriority.normalAnnouncement),
      );
    } else if (feedback.distanceCm != null) {
      // Konuşmalar arasında eşyanın yönünü 3B ses ipucuyla takip ettir.
      unawaited(
        _audioCoordinator.playDirectionalCueIfSilent(
          azimuthDeg: feedback.azimuth * 90.0,
          distanceM: feedback.distanceCm! / 100.0,
          urgency: feedback.sonarUrgency,
        ),
      );
    }
  }

  /// Kamera kapalı/örtülü uyarısı (#7) ve sesli onaylı düşük ışık fener önerisi (#3).
  void _checkCameraHealthAndLighting(DepthZoneSummary depth, DateTime now) {
    if (_isDropBeaconActive || _isListening) return;

    // 1. Kamera merceği tamamen kapalıysa (sadece 2.5 sn kesintisiz kapanmada, 20 sn bekleme)
    if (depth.isLensLikelyBlocked) {
      _blockedLensSince ??= now;
      _darkSince = null;
      if (now.difference(_blockedLensSince!) >= const Duration(milliseconds: 2500) &&
          now.difference(_lastBlockedLensAlertAt) >= const Duration(seconds: 20) &&
          !_audioCoordinator.isSpeechBusy) {
        _lastBlockedLensAlertAt = now;
        const msg = 'Kamera önü kapalı görünüyor, elini veya kılıfı kontrol et.';
        if (mounted) setState(() => _statusBanner = msg);
        unawaited(
          _audioCoordinator.speak(
            msg,
            priority: AudioPriority.normalAnnouncement,
          ),
        );
      }
      return;
    } else {
      _blockedLensSince = null;
    }

    // 2. Karanlık ortamda kullanıcıya önce durumu izah edip fener onayı iste (#3)
    if (!_isTorchOn && depth.isDarkEnvironment) {
      _darkSince ??= now;
      if (now.difference(_darkSince!) >= const Duration(milliseconds: 2500) &&
          now.difference(_lastDarkPromptAt) >= const Duration(seconds: 35) &&
          !_audioCoordinator.isSpeechBusy) {
        _lastDarkPromptAt = now;
        _awaitingTorchConsentUntil = now.add(const Duration(seconds: 25));
        const msg =
            'Ortam oldukça karanlık, çevreyi net göremiyorum. Feneri açmamı ister misin? Açmak için ekrana üç kez dokun veya feneri aç de.';
        if (mounted) setState(() => _statusBanner = msg);
        unawaited(
          _audioCoordinator.speak(
            msg,
            priority: AudioPriority.normalAnnouncement,
          ),
        );
      }
    } else {
      _darkSince = null;
    }
  }

  /// Dahili ivmeölçerden gelen düşme / yerden alma olayları (#6).
  Future<void> _onDeviceSensorEvent(DeviceSensorEvent event) async {
    if (event.type == DeviceSensorEventType.dropDetected) {
      if (_isDropBeaconActive) return;
      if (mounted) {
        setState(() {
          _isDropBeaconActive = true;
          _statusBanner =
              'TELEFON DÜŞTÜ! Bulmak için sesi takip et (Durdurmak için dokun)';
        });
      }
      unawaited(_haptics.triggerCriticalObstacle());
      await _audioCoordinator.speak(
        'Telefon düştü! Beni bulmak için sesi takip et. Durdurmak için ekrana dokun veya beni eline al.',
        priority: AudioPriority.userInteraction,
      );
      // Cümle okunduktan hemen sonra yüksek sesli bulucu sinyali başlat (çakışmasız)
      Future<void>.delayed(const Duration(milliseconds: 2800), () {
        if (mounted && _isDropBeaconActive) {
          unawaited(_spatialAudio.startDropBeacon());
        }
      });
    } else if (event.type == DeviceSensorEventType.pickedUp) {
      await _stopDropBeacon(announce: true);
    }
  }

  Future<void> _stopDropBeacon({bool announce = true}) async {
    if (!_isDropBeaconActive) return;
    await _spatialAudio.stopDropBeacon();
    await _deviceSensors.acknowledgePickup();
    if (mounted) {
      setState(() {
        _isDropBeaconActive = false;
        _statusBanner = 'Telefon alındı, bulucu ses durduruldu.';
      });
    }
    if (announce) {
      await _audioCoordinator.speak(
        'Telefon alındı, bulucu ses durduruldu.',
        priority: AudioPriority.userInteraction,
      );
    }
  }

  /// 1 / 2 / 3 dokunma ayrıştırıcısı:
  /// - 1 dokunma: Düşme bulucu aktifse durdurur; normalde yanlışlıkla mod DEĞİŞTİRMEZ.
  /// - 2 dokunma: Aktif modun kısa özetini okur (Yürüyüşte detaylı çevre tarifi).
  /// - 3 dokunma: Fener onayı sorar veya feneri açar/kapatır (#3).
  void _handleScreenTap() {
    if (_isDropBeaconActive) {
      _pendingTapCount = 0;
      _tapDecisionTimer?.cancel();
      unawaited(_stopDropBeacon(announce: true));
      return;
    }

    _pendingTapCount++;
    _tapDecisionTimer?.cancel();

    if (_pendingTapCount >= 3) {
      _pendingTapCount = 0;
      unawaited(_handleTripleTapTorch());
      return;
    }

    _tapDecisionTimer = Timer(const Duration(milliseconds: 280), () {
      final taps = _pendingTapCount;
      _pendingTapCount = 0;
      if (taps == 2) {
        unawaited(_speakActiveModeSummary());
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

    final hasPendingConsent = _awaitingTorchConsentUntil != null &&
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
    if (mounted) setState(() => _statusBanner = askMsg);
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
        setState(() {
          _isTorchOn = ok ? enable : _isTorchOn;
          _statusBanner = ok ? spoken : 'Bu cihazda kamera feneri açılamadı.';
        });
      }
      await _audioCoordinator.speak(
        ok ? spoken : 'Bu cihazda kamera feneri açılamadı.',
        priority: AudioPriority.userInteraction,
      );
    } else if (mounted) {
      setState(() {
        _isTorchOn = enable;
        _statusBanner = spoken;
      });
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
    );
    if (alert != null && alert.isTransparentObstacleWarning) {
      if (mounted) {
        setState(() {
          _activeAlert = alert;
          if (alert.spokenMessage != null) {
            _statusBanner = alert.spokenMessage!;
          }
        });
      }
      _dispatchAlertFeedback(alert);
    }
  }

  Future<void> _dispatchAlertFeedback(ObstacleAlert alert) async {
    if (_isMuted) return;
    if (alert.shouldVibrate) {
      unawaited(_haptics.triggerCriticalObstacle());
    }
    // Kesin Tek Ses Hakemi: Konuşma ve 3B sonar asla aynı anda çakışmaz.
    // Eğer konuşma meşguliyetten elendiyse cooldown'ı geri al ki kanal açılınca hemen konuşsun.
    final spoke = await _audioCoordinator.handleObstacleAlert(alert);
    if (alert.shouldSpeak && !spoke) {
      _decisionEngine.rollbackSpoken(alert);
    }
  }

  void _onCurrencyDetections(List<DetectionResult> detections) {
    if (_mode != AppMode.money) return;
    final now = DateTime.now();
    final eval = _currencyVisionEngine.evaluate(
      detections: detections,
      ocrRawText: _visionPipeline.latestOcrRawText,
      now: now,
      speechChannelBusy: _audioCoordinator.isSpeechBusy,
    );

    if (eval.items.isNotEmpty) {
      _lastCurrencyVisionHitAt = now;
    }

    if (mounted) {
      setState(() {
        _detections = eval.items.map((e) => e.detection).toList();
        _activeAlert = null;
        if (eval.items.isNotEmpty) {
          _statusBanner = eval.summaryText;
        } else if (!_isListening &&
            !_isDropBeaconActive &&
            now.difference(_lastCurrencyVisionHitAt) >=
                const Duration(milliseconds: 2200)) {
          _statusBanner = 'TL Madeni Para ve Banknot taranıyor...';
        }
      });
    }

    if (!_isMuted && !_isDropBeaconActive && eval.shouldSpeak) {
      unawaited(_haptics.triggerModeSwitch());
      unawaited(
        _audioCoordinator.speak(
          eval.summaryText,
          priority: AudioPriority.normalAnnouncement,
        ),
      );
    }
  }

  void _onOcrResult(OcrScanResult result) {
    if (_isMuted || _isDropBeaconActive) return;
    if (_mode == AppMode.money) {
      // Çift YOLO (madeni + banknot) son 2.5 sn içinde zaten para bulduysa OCR tekrar etmesin.
      if (DateTime.now().difference(_lastCurrencyVisionHitAt) <
          const Duration(milliseconds: 2500)) {
        return;
      }
      if (result.currencyText != null) {
        if (mounted) {
          setState(() => _statusBanner = 'Para: ${result.currencyText}');
        }
        unawaited(
          _audioCoordinator.speak(
            result.currencyText!,
            priority: AudioPriority.normalAnnouncement,
          ),
        );
      }
      return;
    }

    if (_mode == AppMode.market) {
      final spoken = result.expirationDate != null
          ? 'Son kullanma tarihi ${result.expirationDate}. ${result.centralCleanText ?? ''}'
          : result.centralCleanText;
      if (spoken != null && spoken.trim().isNotEmpty) {
        if (mounted) {
          setState(() => _statusBanner = 'Metin: $spoken');
        }
        unawaited(
          _audioCoordinator.speak(
            spoken,
            priority: AudioPriority.normalAnnouncement,
          ),
        );
      }
    }
  }

  /// SAĞA/SOLA KAYDIRMA ile 4 mod arasında döngüsel geçer.
  Future<void> _cycleMode({bool reverse = false}) async {
    await _switchToMode(reverse ? _mode.previous : _mode.next);
  }

  static Earcon _earconForMode(AppMode mode) {
    switch (mode) {
      case AppMode.freeWalk:
        return Earcon.modeFreeWalk;
      case AppMode.lostItem:
        return Earcon.modeLostItem;
      case AppMode.money:
        return Earcon.modeMoney;
      case AppMode.market:
        return Earcon.modeMarket;
    }
  }

  /// Moda geçer; her geçişte o moda özgü titreşim + kısa ses + sesli onay verir.
  Future<void> _switchToMode(AppMode targetMode, {String? spokenOverride}) async {
    if (targetMode != AppMode.lostItem) _objectFinder.clearTarget();
    _visionPipeline.setMode(targetMode);
    _decisionEngine.resetCooldowns();
    _currencyVisionEngine.reset();

    final announcement = spokenOverride ?? targetMode.spokenAnnouncement;
    setState(() {
      _mode = targetMode;
      _detections = const <DetectionResult>[];
      _activeAlert = null;
      _statusBanner = announcement;
    });

    if (widget.autoStartPlatformServices) {
      unawaited(_haptics.triggerModeEntered(targetMode));
      await _audioCoordinator.playCue(_earconForMode(targetMode));
      await _audioCoordinator.speak(
        announcement,
        priority: AudioPriority.userInteraction,
      );
    }
  }

  /// "Çantamı bul" / "Anahtarımı bul": desteklenen eşyada Kayıp Eşya moduna
  /// geçip aramayı başlatır; desteklenmeyende bunu açıkça söyler.
  Future<void> _startLostItemSearch(String item, {required bool supported}) async {
    if (!supported) {
      final msg = LostItemCatalog.unsupportedMessage(item);
      if (mounted) setState(() => _statusBanner = msg);
      if (widget.autoStartPlatformServices) {
        unawaited(_haptics.triggerError());
        await _audioCoordinator.playCue(Earcon.error);
        await _audioCoordinator.speak(msg, priority: AudioPriority.userInteraction);
      }
      return;
    }
    _objectFinder.setTarget(
      item,
      matchLabels: LostItemCatalog.supportedItems[item],
    );
    final msg = '$item arıyorum. Telefonu yavaşça sağa sola çevir.';
    final capitalized = msg[0].toUpperCase() + msg.substring(1);
    if (_mode == AppMode.lostItem) {
      if (mounted) setState(() => _statusBanner = capitalized);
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

  /// Yukarı kaydırma veya sesli "Neredeyim?" -> Canlı GPS adresini doğrudan sesli okur.
  Future<void> _speakCurrentLocation() async {
    final loc = _locationService.snapshot;
    final String msg;
    if (loc.address != null && loc.address!.trim().isNotEmpty) {
      msg = 'Şu an bulunduğun konum: ${loc.address}.';
    } else if (loc.errorMessage != null && loc.errorMessage!.isNotEmpty) {
      msg = '${loc.errorMessage} Telefon ayarlarından konumu açıp tekrar dene.';
    } else {
      msg = 'Konum bilgisi alınıyor, birkaç saniye sonra tekrar dene.';
      if (widget.autoStartPlatformServices) {
        unawaited(_locationService.startTracking());
      }
    }
    if (mounted) setState(() => _statusBanner = msg);
    if (widget.autoStartPlatformServices) {
      await _audioCoordinator.speak(msg, priority: AudioPriority.userInteraction);
    }
  }

  /// Aşağı kaydırma veya "Sus" / "Devam et" -> Arka plan uyarılarını susturur / açar.
  Future<void> _toggleMute({bool? forceMute}) async {
    if (_isDropBeaconActive) {
      await _stopDropBeacon(announce: true);
      return;
    }
    final nextMuted = forceMute ?? !_isMuted;
    setState(() {
      _isMuted = nextMuted;
      _statusBanner = nextMuted
          ? 'Sessiz moda alındı. Devam için aşağı kaydır veya devam et de.'
          : 'Sesli rehberlik devam ediyor.';
    });
    if (nextMuted) {
      await _audioCoordinator.silenceAll();
    }
    if (widget.autoStartPlatformServices) {
      unawaited(_haptics.triggerModeSwitch());
      await _audioCoordinator.speak(
        nextMuted
            ? 'Sessiz moda alındı. Devam etmek için aşağı kaydır veya devam et de.'
            : 'Sesli rehberlik devam ediyor.',
        priority: AudioPriority.userInteraction,
      );
    }
  }

  /// Tek dokunuşla son anonsu veya aktif modun özetini tekrarlar (Bilal Flutter üst HUD butonu).
  Future<void> _repeatLastAnnouncement() async {
    final text = _statusBanner.trim().isNotEmpty
        ? _statusBanner
        : _mode.spokenAnnouncement;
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
    final String summary;
    if (_mode == AppMode.money) {
      final eval = _currencyVisionEngine.evaluate(
        detections: _detections,
        ocrRawText: _visionPipeline.latestOcrRawText,
      );
      summary = eval.items.isNotEmpty
          ? eval.summaryText
          : 'Kamera önünde henüz Türk lirası algılanmadı. Paraları kameraya yaklaştır.';
    } else if (_mode == AppMode.lostItem) {
      summary = _buildLostItemSummary();
    } else if (_mode == AppMode.market) {
      final raw = _visionPipeline.latestOcrRawText.trim();
      summary = raw.isNotEmpty
          ? 'Okunan metin: $raw'
          : 'Henüz okunabilir metin algılanmadı.';
    } else {
      summary = _buildDetailedDescription();
    }
    if (mounted) setState(() => _statusBanner = summary);
    if (widget.autoStartPlatformServices) {
      unawaited(_haptics.triggerModeSwitch());
      await _audioCoordinator.speak(
        summary,
        priority: AudioPriority.userInteraction,
      );
    }
  }

  String _buildDetailedDescription() {
    return _decisionEngine.buildDetailedSceneDescription(
      detections: _visionPipeline.latestDetections,
      depthSummary: _visionPipeline.latestDepthSummary,
      sensorReading: _sensorManager.latestReading,
      ocrRawText: _visionPipeline.latestOcrRawText,
      currentAddress: _locationService.snapshot.address,
      includeAddress: false,
    );
  }

  /// Kayıp Eşya özeti: aranan eşya veya kadrajdaki tanınabilir eşyalar.
  String _buildLostItemSummary() {
    final visible = <String>{};
    for (final det in _visionPipeline.latestDetections) {
      final label = _decisionEngine.getDisplayLabel(det.label);
      if (label == null) continue;
      for (final entry in LostItemCatalog.supportedItems.entries) {
        if (entry.value.contains(label)) visible.add(entry.key);
      }
    }
    final target = _objectFinder.activeTarget;
    if (target != null) {
      return visible.contains(target)
          ? '$target kadrajda. Yönü birazdan söyleyeceğim.'
          : 'Aradığın eşya: $target. Henüz görünmüyor, telefonu yavaşça çevir.';
    }
    if (visible.isEmpty) {
      return 'Kadrajda aranabilir eşya yok. ${LostItemCatalog.supportedListText} arayabilirim; ne aradığını söylemek için uzun bas.';
    }
    return 'Kadrajda görünen eşyalar: ${visible.join(', ')}.';
  }

  /// Sesli "Ses testi yap" komutu -> Ekrana bakmadan Sol / Orta / Sağ 3B kulaklık testi.
  Future<void> _runGuidedAudioTest() async {
    await _audioCoordinator.silenceAll();
    if (!widget.autoStartPlatformServices) {
      if (mounted) setState(() => _statusBanner = '3B ses testi tamamlandı.');
      return;
    }

    const steps = <({String label, double azimuth})>[
      (label: 'Sol', azimuth: -0.95),
      (label: 'Orta', azimuth: 0.0),
      (label: 'Sağ', azimuth: 0.95),
    ];

    if (mounted) setState(() => _statusBanner = '3B kulaklık yön testi yapılıyor...');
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
    if (mounted) setState(() => _statusBanner = done);
    await _audioCoordinator.speak(done, priority: AudioPriority.userInteraction);
  }

  /// Yatay kaydırma -> Modlar arası ileri/geri geçiş.
  void _handleHorizontalSwipe(DragEndDetails details) {
    final v = details.primaryVelocity ?? 0;
    if (v.abs() < 350) return;
    unawaited(_cycleMode(reverse: v > 0));
  }

  /// Dikey kaydırma -> Yukarı = "Neredeyim?" konum oku; Aşağı = Sustur / Devam et.
  void _handleVerticalSwipe(DragEndDetails details) {
    final v = details.primaryVelocity ?? 0;
    if (v.abs() < 350) return;
    if (v < 0) {
      unawaited(_speakCurrentLocation());
    } else {
      unawaited(_toggleMute());
    }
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
          setState(() => _isListening = false);
        }
      }
      return;
    }

    setState(() {
      _isListening = true;
      _lastTranscript = '';
      _statusBanner = 'Dinliyorum... Sorunu söyle.';
    });

    if (!widget.autoStartPlatformServices) return;

    if (_audioCoordinator.isOutputSuspended) {
      // Görüşme sürerken mikrofon açılmaz; titreşimle bildir.
      unawaited(_haptics.triggerError());
      if (mounted) {
        setState(() {
          _isListening = false;
          _statusBanner = 'Görüşme sürerken sesli komut kullanılamaz.';
        });
      }
      return;
    }

    final session = await _audioCoordinator.beginListening();
    _listeningSession = session;
    unawaited(_haptics.triggerListeningStart());
    // Açılış sesi çalarken kullanıcı vazgeçtiyse STT'yi hiç başlatma.
    if (!_audioCoordinator.isListeningSession(session)) return;

    final started = await _voiceAssistant.startListening(
      onPartialResult: (partial) {
        if (mounted) setState(() => _lastTranscript = partial);
      },
      onEnded: (reason, words) =>
          unawaited(_onSttEnded(session, reason, words)),
    );

    if (!started) {
      await _audioCoordinator.endListening(
        session,
        ListeningEndReason.startFailed,
      );
    }
  }

  /// STT oturumu bitti: kilidi koordinatör üzerinden (tek noktadan) aç,
  /// anlamlı bir metin geldiyse komutu işle.
  Future<void> _onSttEnded(
    int session,
    ListeningEndReason reason,
    String words,
  ) async {
    final accepted = await _audioCoordinator.endListening(session, reason);
    if (!accepted || reason != ListeningEndReason.result) return;
    if (mounted) {
      setState(() {
        _lastTranscript = words;
        _statusBanner = 'Analiz ediliyor: "$words"';
      });
    }
    await _handleSpokenQuestion(words);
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
    setState(() {
      _isListening = false;
      switch (reason) {
        case ListeningEndReason.noSpeech:
        case ListeningEndReason.timeout:
        case ListeningEndReason.error:
          _statusBanner = 'Seni duyamadım. Tekrar denemek için uzun bas.';
        case ListeningEndReason.startFailed:
          _statusBanner = 'Mikrofon veya Türkçe konuşma tanıma başlatılamadı.';
        case ListeningEndReason.cancelled:
          _statusBanner = 'Dinleme kapatıldı.';
        case ListeningEndReason.result:
          break;
      }
    });
  }

  Future<void> _handleSpokenQuestion(String question) async {
    if (question.trim().isEmpty) {
      await _audioCoordinator.speak(
        'Seni duyamadım, tekrar sorar mısın?',
        priority: AudioPriority.userInteraction,
      );
      return;
    }

    final waitingTorchConsent = _awaitingTorchConsentUntil != null &&
        DateTime.now().isBefore(_awaitingTorchConsentUntil!);

    final cmd = VoiceCommandRouter.parse(
      question,
      awaitingTorchConsent: waitingTorchConsent,
    );

    switch (cmd.type) {
      case VoiceCommandType.torchOn:
        _awaitingTorchConsentUntil = null;
        await _setTorch(true, spoken: 'Fener açıldı.');
        return;

      case VoiceCommandType.torchOff:
        _awaitingTorchConsentUntil = null;
        await _setTorch(false, spoken: 'Fener kapatıldı.');
        return;

      case VoiceCommandType.torchDecline:
        _awaitingTorchConsentUntil = null;
        const msg = 'Tamam, fener kapalı kalacak.';
        if (mounted) setState(() => _statusBanner = msg);
        await _audioCoordinator.speak(msg, priority: AudioPriority.userInteraction);
        return;

      case VoiceCommandType.readHelp:
        if (mounted) setState(() => _statusBanner = VoiceCommandRouter.helpAnnouncement);
        await _audioCoordinator.speak(
          VoiceCommandRouter.helpAnnouncement,
          priority: AudioPriority.userInteraction,
        );
        return;

      case VoiceCommandType.pauseAssistant:
        await _toggleMute(forceMute: true);
        return;

      case VoiceCommandType.resumeAssistant:
        await _toggleMute(forceMute: false);
        return;

      case VoiceCommandType.runAudioTest:
        await _runGuidedAudioTest();
        return;

      case VoiceCommandType.toggleSonarOff:
        _spatialAudio.setSonarEnabled(false);
        const offMsg = 'Üç boyutlu sonar kapatıldı, yalnızca sesli uyarılar aktif.';
        if (mounted) setState(() => _statusBanner = offMsg);
        await _audioCoordinator.speak(offMsg, priority: AudioPriority.userInteraction);
        return;

      case VoiceCommandType.toggleSonarOn:
        _spatialAudio.setSonarEnabled(true);
        const onMsg = 'Üç boyutlu sonar açıldı.';
        if (mounted) setState(() => _statusBanner = onMsg);
        await _audioCoordinator.speak(onMsg, priority: AudioPriority.userInteraction);
        return;

      case VoiceCommandType.connectSensorAuto:
        final msg = await _sensorManager.autoConnectIfAvailable(silentIfNone: false);
        if (mounted) setState(() => _statusBanner = msg);
        await _audioCoordinator.speak(msg, priority: AudioPriority.userInteraction);
        return;

      case VoiceCommandType.connectUsb:
        await _sensorManager.setUsbEnabled(true);
        const msg = 'USB kablolu sensör bağlantısı açıldı.';
        if (mounted) setState(() => _statusBanner = msg);
        await _audioCoordinator.speak(msg, priority: AudioPriority.userInteraction);
        return;

      case VoiceCommandType.disconnectUsb:
        await _sensorManager.setUsbEnabled(false);
        const msg = 'USB sensör bağlantısı kapatıldı.';
        if (mounted) setState(() => _statusBanner = msg);
        await _audioCoordinator.speak(msg, priority: AudioPriority.userInteraction);
        return;

      case VoiceCommandType.connectBluetooth:
        await _sensorManager.setBluetoothEnabled(true);
        const msg = 'Bluetooth sensör bağlantısı aranıyor.';
        if (mounted) setState(() => _statusBanner = msg);
        await _audioCoordinator.speak(msg, priority: AudioPriority.userInteraction);
        return;

      case VoiceCommandType.disconnectBluetooth:
        await _sensorManager.setBluetoothEnabled(false);
        const msg = 'Bluetooth sensör bağlantısı kapatıldı.';
        if (mounted) setState(() => _statusBanner = msg);
        await _audioCoordinator.speak(msg, priority: AudioPriority.userInteraction);
        return;

      case VoiceCommandType.disconnectSensors:
        await _sensorManager.setUsbEnabled(false);
        await _sensorManager.setBluetoothEnabled(false);
        _sensorManager.setSimulationEnabled(false);
        const msg = 'Tüm harici sensör bağlantıları kapatıldı. Yalnızca kamera aktif.';
        if (mounted) setState(() => _statusBanner = msg);
        await _audioCoordinator.speak(msg, priority: AudioPriority.userInteraction);
        return;

      case VoiceCommandType.reportConnectionStatus:
        final statusText = _sensorManager.buildSpokenStatusSummary(
          isHeadphoneConnected: _spatialAudio.isHeadphoneConnected,
        );
        if (mounted) setState(() => _statusBanner = statusText);
        await _audioCoordinator.speak(
          statusText,
          priority: AudioPriority.userInteraction,
        );
        return;

      case VoiceCommandType.navigateToDestination:
        final dest = cmd.destination ?? question;
        final msg = '$dest için Google Haritalar yürüme rotası başlatılıyor.';
        if (mounted) setState(() => _statusBanner = msg);
        await _audioCoordinator.speak(
          msg,
          priority: AudioPriority.userInteraction,
        );
        await _locationService.openGoogleMapsWalkingTo(dest);
        return;

      case VoiceCommandType.openCurrentLocationMaps:
        const msg = 'Google Haritalar konumunla açılıyor.';
        if (mounted) setState(() => _statusBanner = msg);
        await _audioCoordinator.speak(msg, priority: AudioPriority.userInteraction);
        await _locationService.openCurrentLocationInGoogleMaps();
        return;

      case VoiceCommandType.readLocation:
        await _speakCurrentLocation();
        return;

      case VoiceCommandType.switchMode:
        if (cmd.targetMode != null) {
          await _switchToMode(cmd.targetMode!);
        }
        return;

      case VoiceCommandType.describeScene:
        final detailed = _buildDetailedDescription();
        if (mounted) setState(() => _statusBanner = detailed);
        await _audioCoordinator.speak(
          detailed,
          priority: AudioPriority.userInteraction,
        );
        return;

      case VoiceCommandType.findLostItem:
        if (cmd.lostItem != null) {
          await _startLostItemSearch(
            cmd.lostItem!,
            supported: cmd.lostItemSupported,
          );
        }
        return;

      case VoiceCommandType.openAppSettings:
        await _audioCoordinator.speak(
          'Uygulama ayarlarını açıyorum. İzinler bölümünden gerekli izinleri aç, sonra BlindVision\'a geri dön.',
          priority: AudioPriority.userInteraction,
        );
        final opened = await _permissions.openSettings();
        if (!opened) {
          unawaited(_haptics.triggerError());
          await _audioCoordinator.speak(
            'Ayarlar açılamadı. Telefon ayarlarından uygulamalar, BlindVision, izinler yolunu izle.',
            priority: AudioPriority.userInteraction,
          );
        }
        return;

      case VoiceCommandType.openDeveloperPanel:
        _openHardwareSheet();
        return;

      case VoiceCommandType.openMapPanel:
        _openMapSheet();
        return;

      case VoiceCommandType.askSceneAssistant:
        break;
    }

    // Çevrimdışı sahne / OCR / SKT / TL Para / Nesne sorusu (PC'siz, 100% yerel)
    await _visionPipeline.captureFreshSnapshotForQuestion();

    final snapshot = SceneSnapshot(
      detections: _visionPipeline.latestDetections,
      ocrRawText: _visionPipeline.latestOcrRawText,
      sensorReading: _sensorManager.latestReading,
      depthSummary: _visionPipeline.latestDepthSummary,
      currentAddress: _locationService.snapshot.address,
    );

    final answer = _assistantEngine.answerQuestion(question, snapshot);
    if (mounted) {
      setState(() => _statusBanner = answer);
    }
    await _audioCoordinator.speak(
      answer,
      priority: AudioPriority.userInteraction,
    );
  }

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
          setState(() => _volumeTriggerEnabled = enabled);
          _volumeKeys.keyService.setVolumeKeyTriggerEnabled(enabled);
        },
      ),
    );
  }

  /// Kamera önizlemesini ve YOLO sınırlayıcı kutularını **birebir aynı yerel
  /// piksel oranında** (sıfır yamulma, sıfır kayma) tam ekrana oturtur.
  Widget _buildAlignedCameraAndOverlay(CameraController controller) {
    final rawPreview = controller.value.previewSize;
    // Android dikey modda sensör boyutu yatay (genişlik > yükseklik) gelir;
    // dikey önizleme için en/boy yer değiştirerek birebir doğal oran korunur.
    final double previewW;
    final double previewH;
    if (rawPreview != null && rawPreview.width > 0 && rawPreview.height > 0) {
      final isPortrait =
          MediaQuery.of(context).orientation == Orientation.portrait;
      previewW = isPortrait ? rawPreview.height : rawPreview.width;
      previewH = isPortrait ? rawPreview.width : rawPreview.height;
    } else {
      previewW = 720;
      previewH = 1280;
    }

    return ClipRect(
      child: FittedBox(
        fit: BoxFit.cover,
        alignment: Alignment.center,
        child: SizedBox(
          width: previewW,
          height: previewH,
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              CameraPreview(controller),
              if (_mode.usesObstacleDetection || _mode == AppMode.money)
                CustomPaint(
                  painter: DetectionOverlayPainter(
                    detections: _detections,
                    unknownObstacles: _mode == AppMode.money
                        ? const <DetectionResult>[]
                        : (_depthSummary?.unknownObstacles ??
                            const <DetectionResult>[]),
                    activeAlert:
                        _mode == AppMode.money ? null : _activeAlert,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!widget.autoStartPlatformServices) return;
    if (state == AppLifecycleState.paused) {
      // Arka plana geçerken açık dinleme oturumunu kapat; kilit asılı kalmasın.
      unawaited(_voiceAssistant.cancelListening());
      _audioCoordinator.silenceAll();
      _audioInterruptions.pausePolling();
      // Denetleyici eşzamanlı olarak bırakılır; önizleme hemen yeniden çizilsin.
      final suspended = _visionPipeline.suspendCamera();
      if (mounted) setState(() {});
      unawaited(suspended);
    } else if (state == AppLifecycleState.resumed) {
      unawaited(_recoverAfterResume());
    }
  }

  @override
  void dispose() {
    _tapDecisionTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    for (final sub in _subs) {
      sub.cancel();
    }
    _deviceSensors.dispose();
    _visionPipeline.dispose();
    _audioCoordinator.dispose();
    _audioInterruptions.dispose();
    _spatialAudio.dispose();
    _voiceAssistant.dispose();
    _hardwareTriggers.dispose();
    _locationService.dispose();
    _sensorManager.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cameraController = _visionPipeline.cameraController;
    final accent = _mode.accentColor;
    final isCritical =
        _activeAlert?.urgency == AlertUrgency.critical || _isDropBeaconActive;

    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(
          children: <Widget>[
            // 1. BİLAL FLUTTER ÜST HUD: Aktif mod ikonu + başlık + sensör durumu + Tekrarla / Sustur
            _buildTopHud(accent),

            // 2. ORTA CANLI KAMERA ALANI + KUTU OVERLAY + BİLAL COMPOSE TELEMETRİ HUD + TAM GÖZSÜZ HAREKETLER
            Expanded(
              child: _buildCameraViewport(
                cameraController: cameraController,
                accent: accent,
                isCritical: isCritical,
              ),
            ),

            // 3. BİLAL HİBRİT ALT PANEL: Canlı Durum Kartı + 'Şimdi Oku' & 'Sesli Asistan' + 4 Büyük Mod Sekmesi
            _buildBottomPanel(accent: accent, isCritical: isCritical),
          ],
        ),
      ),
    );
  }

  Widget _buildTopHud(Color accent) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: const BoxDecoration(
        color: Color(0xFF0E1116),
        border: Border(
          bottom: BorderSide(color: Color(0xFF232A36), width: 1.2),
        ),
      ),
      child: StreamBuilder<SensorConnectionState>(
        stream: _sensorManager.stateStream,
        initialData: _sensorManager.state,
        builder: (context, sensorSnap) {
          final reading = sensorSnap.data?.latestReading;
          final bool sensorConnected = reading != null && reading.isValid;
          final String sensorText = sensorConnected
              ? 'Ultrasonik: ${reading.filteredCm} cm'
              : (sensorSnap.data?.shortSummary ?? 'Kamera Modu');

          return Row(
            children: <Widget>[
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  label: 'Aktif mod: ${_mode.title}. $sensorText',
                  child: Row(
                    children: <Widget>[
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: accent, width: 1.5),
                        ),
                        child: Icon(_mode.icon, color: accent, size: 22),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              _mode.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: accent,
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Row(
                              children: <Widget>[
                                Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: sensorConnected
                                        ? const Color(0xFF00E676)
                                        : Colors.amberAccent,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    _isMuted ? 'SESSİZ • $sensorText' : sensorText,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white70,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_isTorchOn)
                const Padding(
                  padding: EdgeInsets.only(right: 4),
                  child: Icon(
                    Icons.flashlight_on_rounded,
                    color: Color(0xFFFFD600),
                    size: 20,
                  ),
                ),
              IconButton(
                key: const Key('btn_replay_announcement'),
                tooltip: 'Son anonsu tekrarla',
                onPressed: _repeatLastAnnouncement,
                icon: const Icon(Icons.replay_rounded, color: Colors.white),
              ),
              IconButton(
                key: const Key('btn_toggle_mute'),
                tooltip: _isMuted ? 'Sesi aç' : 'Sesi kapat',
                onPressed: () => unawaited(_toggleMute()),
                icon: Icon(
                  _isMuted
                      ? Icons.volume_off_rounded
                      : Icons.volume_up_rounded,
                  color: _isMuted ? Colors.redAccent : accent,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildCameraViewport({
    required CameraController? cameraController,
    required Color accent,
    required bool isCritical,
  }) {
    return Semantics(
      label:
          'BlindVision kamera alanı. Aktif mod: ${_mode.title}. '
          'Sesli komut için uzun bas, mod için çift dokun veya yana kaydır, '
          'fener için üç kez dokun, konum için yukarı, susturmak için aşağı kaydır.',
      child: GestureDetector(
        key: const Key('eyes_free_surface'),
        behavior: HitTestBehavior.opaque,
        onTap: _handleScreenTap,
        onLongPress: _startPushToTalk,
        onHorizontalDragEnd: _handleHorizontalSwipe,
        onVerticalDragEnd: _handleVerticalSwipe,
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            if (cameraController != null && cameraController.value.isInitialized)
              _buildAlignedCameraAndOverlay(cameraController)
            else
              Container(
                color: Colors.black,
                alignment: Alignment.center,
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    Icon(
                      _isListening ? Icons.mic_rounded : _mode.icon,
                      color: _isListening ? const Color(0xFFFF1744) : accent,
                      size: 68,
                    ),
                    const SizedBox(height: 14),
                    Text(
                      _cameraError ?? 'BlindVision Hazır • ${_mode.title}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),

            // Bilal Compose Sol Üst Telemetri Kartı (FPS • Tespit Sayısı • 3B Kulaklık) + Yön Radarı
            Positioned(
              top: 10,
              left: 10,
              right: 10,
              child: IgnorePointer(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    StreamBuilder<AudioOutputMode>(
                      stream: _spatialAudio.outputModeStream,
                      initialData: _spatialAudio.outputMode,
                      builder: (context, audioSnap) {
                        final headphones =
                            audioSnap.data == AudioOutputMode.headphones3D;
                        return Container(
                          key: const Key('telemetry_hud_card'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.74),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: accent.withValues(alpha: 0.7),
                              width: 1.2,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Icon(
                                headphones
                                    ? Icons.headphones_rounded
                                    : Icons.volume_up_rounded,
                                color: headphones
                                    ? const Color(0xFF00E676)
                                    : accent,
                                size: 16,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                '${_fps.toStringAsFixed(0)} FPS • Tespit: ${_detections.length} • ${headphones ? '3B Kulaklık' : 'Hoparlör'}',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                    if (_activeAlert != null && _mode.usesObstacleDetection)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: _AzimuthRadarBar(alert: _activeAlert!),
                      ),
                  ],
                ),
              ),
            ),

            if (isCritical)
              IgnorePointer(
                child: Container(
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: const Color(0xFFFF1744),
                      width: 6,
                    ),
                  ),
                ),
              ),

            if (_isListening)
              IgnorePointer(
                child: Container(
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: const Color(0xFFFFD600),
                      width: 6,
                    ),
                  ),
                  alignment: Alignment.center,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 22,
                      vertical: 14,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.88),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: const Color(0xFFFFD600),
                        width: 2,
                      ),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(
                          Icons.mic_rounded,
                          color: Color(0xFFFF1744),
                          size: 32,
                        ),
                        SizedBox(width: 10),
                        Text(
                          'DİNLENİYOR...',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 19,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildBottomPanel({
    required Color accent,
    required bool isCritical,
  }) {
    final borderAccent = isCritical ? const Color(0xFFFF1744) : accent;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      decoration: const BoxDecoration(
        color: Color(0xFF0E1116),
        border: Border(
          top: BorderSide(color: Color(0xFF232A36), width: 1.5),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          // Canlı Durum / Uyarı Kartı (Bilal Flutter stili)
          Semantics(
            liveRegion: true,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              decoration: BoxDecoration(
                color: const Color(0xFF171C24),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: borderAccent.withValues(alpha: 0.75),
                  width: 1.6,
                ),
              ),
              child: Text(
                _isListening && _lastTranscript.isNotEmpty
                    ? 'Komut: "$_lastTranscript"'
                    : _statusBanner,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  height: 1.28,
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),

          // Bilal Compose Hızlı Erişim Butonları: 'Şimdi Oku' + 'Sesli Asistan'
          Row(
            children: <Widget>[
              Expanded(
                child: SizedBox(
                  height: 52,
                  child: Semantics(
                    button: true,
                    label:
                        'Şimdi Oku. Bekleme süresi olmadan önünüzdeki sahneyi veya parayı hemen özetler.',
                    child: ElevatedButton.icon(
                      key: const Key('btn_read_now'),
                      onPressed: () => unawaited(_speakActiveModeSummary()),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFFFD600),
                        foregroundColor: Colors.black,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                          side: const BorderSide(color: Colors.white, width: 1.5),
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                      ),
                      icon: const Icon(Icons.record_voice_over_rounded, size: 20),
                      label: const Text(
                        'Şimdi Oku',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: SizedBox(
                  height: 52,
                  child: Semantics(
                    button: true,
                    label:
                        'Sesli Asistan. Rota, konum, fener, sensör veya çevre sorusu sormak için dokunun.',
                    child: ElevatedButton.icon(
                      key: const Key('btn_voice_assistant'),
                      onPressed: () => unawaited(_startPushToTalk()),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _isListening
                            ? const Color(0xFFFF1744)
                            : const Color(0xFF1A202B),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                          side: BorderSide(
                            color: _isListening ? Colors.white : accent,
                            width: 1.6,
                          ),
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                      ),
                      icon: Icon(
                        _isListening ? Icons.stop_rounded : Icons.mic_rounded,
                        size: 20,
                        color: _isListening ? Colors.white : accent,
                      ),
                      label: Text(
                        _isListening ? 'Dinleniyor' : 'Sesli Asistan',
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),

          // Alt 4 Mod Sekmesi (Yürüyüş | Eşya | Para | Market)
          Row(
            children: AppMode.values.map((mode) {
              final bool selected = mode == _mode;
              return Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: Semantics(
                    selected: selected,
                    button: true,
                    label: mode.title,
                    child: InkWell(
                      key: Key('mode_tab_${mode.name}'),
                      borderRadius: BorderRadius.circular(13),
                      onTap: () => unawaited(_switchToMode(mode)),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        decoration: BoxDecoration(
                          color: selected
                              ? mode.accentColor
                              : const Color(0xFF1A202B),
                          borderRadius: BorderRadius.circular(13),
                          border: Border.all(
                            color: selected ? mode.accentColor : Colors.white24,
                            width: 1.4,
                          ),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              mode.icon,
                              size: 22,
                              color: selected ? Colors.black : Colors.white,
                            ),
                            const SizedBox(height: 3),
                            Text(
                              mode.shortLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: selected ? Colors.black : Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }).toList(growable: false),
          ),
        ],
      ),
    );
  }
}

class _AzimuthRadarBar extends StatelessWidget {
  const _AzimuthRadarBar({required this.alert});

  final ObstacleAlert alert;

  @override
  Widget build(BuildContext context) {
    final color = alert.urgency == AlertUrgency.critical
        ? const Color(0xFFFF1744)
        : const Color(0xFFFFD600);
    return IgnorePointer(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.68),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: <Widget>[
            const Text(
              'SOL',
              style: TextStyle(
                color: Colors.white70,
                fontSize: 10,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final norm = ((alert.azimuth + 1.0) / 2.0).clamp(0.0, 1.0);
                  final dotX = (constraints.maxWidth - 14) * norm;
                  return SizedBox(
                    height: 14,
                    child: Stack(
                      alignment: Alignment.centerLeft,
                      children: <Widget>[
                        Container(
                          height: 4,
                          decoration: BoxDecoration(
                            color: Colors.white24,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                        Positioned(
                          left: dotX,
                          child: Container(
                            width: 14,
                            height: 14,
                            decoration: BoxDecoration(
                              color: color,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
            const SizedBox(width: 8),
            const Text(
              'SAĞ',
              style: TextStyle(
                color: Colors.white70,
                fontSize: 10,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
