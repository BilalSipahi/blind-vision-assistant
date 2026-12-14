import 'dart:async';

import 'package:camera/camera.dart';
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';

import '../core/engines/currency_parser.dart';
import '../core/engines/decision_engine.dart';
import '../core/engines/local_assistant_engine.dart';
import '../core/engines/voice_command_router.dart';
import '../core/models/app_mode.dart';
import '../core/models/depth_zone_summary.dart';
import '../core/models/detection_result.dart';
import '../core/models/obstacle_alert.dart';
import '../core/models/sensor_reading.dart';
import '../services/audio/audio_coordinator.dart';
import '../services/audio/haptic_service.dart';
import '../services/audio/spatial_audio_service.dart';
import '../services/audio/voice_assistant_service.dart';
import '../services/hardware/device_sensors_service.dart';
import '../services/hardware/hardware_key_service.dart';
import '../services/location/location_navigation_service.dart';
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

  final SpatialAudioService _spatialAudio = SpatialAudioService();
  final VoiceAssistantService _voiceAssistant = VoiceAssistantService();
  late final AudioCoordinator _audioCoordinator = AudioCoordinator.fromServices(
    voice: _voiceAssistant,
    spatial: _spatialAudio,
  );
  final HapticService _haptics = HapticService();
  final HardwareKeyService _hardwareKeys = HardwareKeyService();
  final DeviceSensorsService _deviceSensors = DeviceSensorsService();
  final LocationNavigationService _locationService = LocationNavigationService();
  late final SensorConnectionManager _sensorManager = SensorConnectionManager(
    enablePlatformChannels: widget.autoStartPlatformServices,
  );
  final VisionPipelineService _visionPipeline = VisionPipelineService();

  AppMode _mode = AppMode.objectDetection;
  List<DetectionResult> _detections = const <DetectionResult>[];
  DepthZoneSummary? _depthSummary;
  ObstacleAlert? _activeAlert;
  DateTime _lastAlertAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastDetailedSpokenAt = DateTime.fromMillisecondsSinceEpoch(0);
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
    if (widget.autoStartPlatformServices) {
      _bootstrapAllSystems();
    } else {
      _statusBanner =
          'Nesne ve Engel Tespiti hazır. Mod için iki kez dokun, soru için uzun bas.';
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
      _hardwareKeys.events.listen((action) {
        if (action == 'push_to_talk') {
          _startPushToTalk();
        } else if (action == 'describe_scene') {
          _speakQuickSceneOverview();
        }
      }),
    );
    _subs.add(
      _deviceSensors.events.listen(_onDeviceSensorEvent),
    );
  }

  Future<void> _bootstrapAllSystems() async {
    await _requestCorePermissions();

    await _spatialAudio.initialize();
    await _voiceAssistant.initialize();
    _hardwareKeys.initialize();
    _deviceSensors.start();
    _sensorManager.initialize();

    // Sıfır ayarlı tak-çalıştır ESP32 otomatik bağlantısı (donanım yoksa sessizce kamera modunda kalır)
    unawaited(_sensorManager.autoConnectIfAvailable(silentIfNone: true));

    // GPS konum izni ile adres bilgisini arka planda hemen aç
    unawaited(_locationService.startTracking());

    try {
      await _visionPipeline.initialize();
      if (mounted) {
        setState(() {
          _cameraError = null;
          _statusBanner = _visionPipeline.isYoloReady
              ? 'Yapay zeka aktif — çevre taranıyor.'
              : 'Kamera hazır. Yapay zeka motoru başlatılıyor...';
        });
      }
      await _audioCoordinator.speak(
        'BlindVision hazır. ${_mode.spokenAnnouncement} Konuşmak için ekrana uzun bas veya ses kısma tuşuna bas. Yardım için yardım de.',
        priority: AudioPriority.userInteraction,
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _cameraError = 'Kamera başlatılamadı: $e';
          _statusBanner = 'Kamera izni gerekli veya kamera bulunamadı.';
        });
      }
      await _audioCoordinator.speak(
        'Kamera başlatılamadı. Lütfen kamera iznini kontrol edin.',
        priority: AudioPriority.userInteraction,
      );
    }
  }

  Future<void> _requestCorePermissions() async {
    try {
      await <Permission>[
        Permission.camera,
        Permission.microphone,
        Permission.locationWhenInUse,
        Permission.bluetoothConnect,
        Permission.bluetoothScan,
      ].request();
    } catch (_) {}
  }

  void _onFrameAnalysis(FrameAnalysisResult analysis) {
    final now = DateTime.now();
    final depth = analysis.depthSummary;

    // 1. Kamera kapalı/örtülü (#7 — habire uyarmaz, sadece gerçekten kapalıysa)
    //    ve karanlık ortam -> sesli onaylı fener önerisi (#3)
    _checkCameraHealthAndLighting(depth, now);

    // 2. Metin/OCR modundayken ek mod açmadan trafik ışığı rengi ve yaya geçidi kontrolü (#5)
    if (_mode == AppMode.textReading) {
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

    // 3. Nesne Tespiti veya Detaylı Çevre Tarifi modu değerlendirmesi
    final alert = _decisionEngine.evaluate(
      detections: analysis.detections,
      sensorReading: _sensorManager.latestReading,
      depthSummary: depth,
      now: now,
      speechChannelBusy: _audioCoordinator.isSpeechBusy,
    );

    if (_mode == AppMode.detailedDescription) {
      if (mounted) {
        setState(() {
          _detections = analysis.detections;
          _depthSummary = depth;
          _activeAlert = alert;
        });
      }

      // Acil (<100 cm / merdiven) tehlike varsa önce hemen bildir
      if (alert != null &&
          alert.urgency == AlertUrgency.critical &&
          alert.shouldSpeak) {
        if (mounted) {
          setState(() {
            _lastAlertAt = now;
            _statusBanner = alert.spokenMessage ?? _statusBanner;
          });
        }
        _dispatchAlertFeedback(alert);
        return;
      }

      // Periyodik (%100 çevrimdışı) zengin Türkçe sahne tarifi (~5.5 sn aralıkla)
      if (!_isListening &&
          !_isDropBeaconActive &&
          !_isMuted &&
          !_audioCoordinator.isSpeechBusy &&
          now.difference(_lastDetailedSpokenAt) >=
              const Duration(milliseconds: 5500)) {
        _lastDetailedSpokenAt = now;
        final detailed = _decisionEngine.buildDetailedSceneDescription(
          detections: analysis.detections,
          depthSummary: depth,
          sensorReading: _sensorManager.latestReading,
          ocrRawText: _visionPipeline.latestOcrRawText,
          currentAddress: _locationService.snapshot.address,
          now: now,
          includeAddress: false,
        );
        if (mounted) {
          setState(() {
            _lastAlertAt = now;
            _statusBanner = detailed;
          });
        }
        unawaited(
          _audioCoordinator.speak(
            detailed,
            priority: AudioPriority.normalAnnouncement,
          ),
        );
      }
      return;
    }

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
  /// - 2 dokunma: Mod değiştirir (Nesne -> Detaylı Tarif -> Metin/OCR -> TL Para).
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
        unawaited(_cycleMode());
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
    if (_mode != AppMode.objectDetection) return;
    final alert = _decisionEngine.evaluate(
      detections: _detections,
      sensorReading: reading,
      depthSummary: _depthSummary,
      speechChannelBusy: _audioCoordinator.isSpeechBusy,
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
    if (_mode != AppMode.currencyRecognition) return;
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
    if (_mode == AppMode.currencyRecognition) {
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

    if (_mode == AppMode.textReading) {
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

  /// Ekrana İKİ KEZ DOKUNMA veya SAĞA/SOLA KAYDIRMA ile 4 mod arasında geçer.
  Future<void> _cycleMode({bool reverse = false}) async {
    await _switchToMode(reverse ? _mode.previous : _mode.next);
  }

  Future<void> _switchToMode(AppMode targetMode) async {
    _visionPipeline.setMode(targetMode);
    _decisionEngine.resetCooldowns();
    _currencyVisionEngine.reset();

    setState(() {
      _mode = targetMode;
      _detections = const <DetectionResult>[];
      _activeAlert = null;
      _statusBanner = targetMode.spokenAnnouncement;
    });

    if (widget.autoStartPlatformServices) {
      unawaited(_haptics.triggerModeSwitch());
      await _audioCoordinator.speak(
        targetMode.spokenAnnouncement,
        priority: AudioPriority.userInteraction,
      );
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

  /// Ses Açma tuşu -> Tek basışta %100 çevrimdışı "Etrafımda ne var?" özeti okur.
  Future<void> _speakQuickSceneOverview() async {
    final summary = _decisionEngine.buildDetailedSceneDescription(
      detections: _visionPipeline.latestDetections,
      depthSummary: _visionPipeline.latestDepthSummary,
      sensorReading: _sensorManager.latestReading,
      ocrRawText: _visionPipeline.latestOcrRawText,
      currentAddress: _locationService.snapshot.address,
      includeAddress: false,
    );
    if (mounted) setState(() => _statusBanner = summary);
    if (widget.autoStartPlatformServices) {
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

  Future<void> _startPushToTalk() async {
    if (_isListening) {
      await _voiceAssistant.stopListening();
      _audioCoordinator.endListening();
      if (mounted) setState(() => _isListening = false);
      return;
    }

    setState(() {
      _isListening = true;
      _lastTranscript = '';
      _statusBanner = 'Dinliyorum... Sorunu söyle.';
    });

    if (!widget.autoStartPlatformServices) return;

    await _audioCoordinator.beginListening();
    unawaited(_haptics.triggerListeningStart());
    final started = await _voiceAssistant.startListening(
      onPartialResult: (partial) {
        if (mounted) setState(() => _lastTranscript = partial);
      },
      onFinalResult: (question) async {
        _audioCoordinator.endListening();
        unawaited(_haptics.triggerListeningStop());
        if (mounted) {
          setState(() {
            _isListening = false;
            _lastTranscript = question;
            _statusBanner = 'Analiz ediliyor: "$question"';
          });
        }
        await _handleSpokenQuestion(question);
      },
    );

    if (!started && mounted) {
      _audioCoordinator.endListening();
      setState(() {
        _isListening = false;
        _statusBanner = 'Mikrofon veya Türkçe konuşma tanıma başlatılamadı.';
      });
      await _audioCoordinator.speak(
        'Mikrofon başlatılamadı. Lütfen mikrofon iznini kontrol edin.',
        priority: AudioPriority.userInteraction,
      );
    }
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
          _hardwareKeys.setVolumeKeyTriggerEnabled(enabled);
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
              if (_mode == AppMode.objectDetection ||
                  _mode == AppMode.detailedDescription ||
                  _mode == AppMode.currencyRecognition)
                CustomPaint(
                  painter: DetectionOverlayPainter(
                    detections: _detections,
                    unknownObstacles: _mode == AppMode.currencyRecognition
                        ? const <DetectionResult>[]
                        : (_depthSummary?.unknownObstacles ??
                            const <DetectionResult>[]),
                    activeAlert:
                        _mode == AppMode.currencyRecognition ? null : _activeAlert,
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
      _audioCoordinator.silenceAll();
      _visionPipeline.stopStream();
    } else if (state == AppLifecycleState.resumed) {
      _visionPipeline.startStream();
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
    _spatialAudio.dispose();
    _voiceAssistant.dispose();
    _hardwareKeys.dispose();
    _locationService.dispose();
    _sensorManager.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cameraController = _visionPipeline.cameraController;
    final isCritical =
        _activeAlert?.urgency == AlertUrgency.critical || _isDropBeaconActive;

    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            // 1. %100 GÖZSÜZ TAM EKRAN ETKİLEŞİM YÜZEYİ (SIFIR BUTON — NEREYE DOKUNURSAN AYNI!)
            //    - Uzun basma / Ses Kısma / Kulaklık tuşu : Sesli Komut (Her şeyi yönetir)
            //    - 2x Dokunma veya Sağa/Sola Kaydırma     : Mod değiştir (4 çevrimdışı mod)
            //    - 3x Dokunma                             : Sesli onaylı Fener
            //    - Yukarı Kaydırma                        : Hızlı "Neredeyim?" konum oku
            //    - Aşağı Kaydırma                         : Anında Sustur / Devam Et
            Semantics(
              label:
                  'BlindVision tam ekran gözsüz arayüz. Aktif mod: ${_mode.title}. '
                  'Sesli komut için herhangi bir yere uzun bas veya ses kısma tuşuna bas. '
                  'Mod için iki kez dokun veya yana kaydır. Konum için yukarı, susturmak için aşağı kaydır. '
                  'Fener için üç kez dokun.',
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
                    if (cameraController != null &&
                        cameraController.value.isInitialized)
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
                              _isListening ? Icons.mic : Icons.visibility,
                              color: _isListening
                                  ? const Color(0xFFFF1744)
                                  : const Color(0xFFFFD600),
                              size: 76,
                            ),
                            const SizedBox(height: 16),
                            Text(
                              _cameraError ?? 'BlindVision Gözsüz Rehber Hazır',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 19,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (isCritical)
                      IgnorePointer(
                        child: Container(
                          decoration: BoxDecoration(
                            border: Border.all(
                              color: const Color(0xFFFF1744),
                              width: 8,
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
                              width: 8,
                            ),
                          ),
                          alignment: Alignment.center,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 24,
                              vertical: 16,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.85),
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                color: const Color(0xFFFFD600),
                                width: 2,
                              ),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Icon(
                                  Icons.mic,
                                  color: Color(0xFFFF1744),
                                  size: 34,
                                ),
                                SizedBox(width: 10),
                                Text(
                                  'DİNLENİYOR...',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 20,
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
            ),

            // 2. SALT-OKUNUR (DOKUNULMAZ) ÜST DURUM BANDI + 3B YÖN RADARI
            //    Gören refakatçi / sunum için bilgi gösterir; dokunmaları ASLA engellemez.
            Positioned(
              top: 8,
              left: 12,
              right: 12,
              child: IgnorePointer(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    StreamBuilder<AudioOutputMode>(
                      stream: _spatialAudio.outputModeStream,
                      initialData: _spatialAudio.outputMode,
                      builder: (context, audioSnap) {
                        final headphones =
                            audioSnap.data == AudioOutputMode.headphones3D;
                        return StreamBuilder<SensorConnectionState>(
                          stream: _sensorManager.stateStream,
                          initialData: _sensorManager.state,
                          builder: (context, sensorSnap) {
                            final sensorText =
                                sensorSnap.data?.shortSummary ?? 'Kamera Modu';
                            return Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.80),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: _isMuted
                                      ? Colors.white38
                                      : (headphones
                                          ? const Color(0xFF00E676)
                                          : const Color(0xFFFFD600)),
                                ),
                              ),
                              child: Row(
                                children: <Widget>[
                                  Icon(
                                    _isMuted
                                        ? Icons.volume_off
                                        : (headphones
                                            ? Icons.headphones
                                            : Icons.volume_up),
                                    color: _isMuted
                                        ? Colors.white54
                                        : (headphones
                                            ? const Color(0xFF00E676)
                                            : const Color(0xFFFFD600)),
                                    size: 18,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      _isMuted
                                          ? 'SESSİZ • $sensorText'
                                          : '${headphones ? '3B Kulaklık' : 'Hoparlör'} • $sensorText • ${_fps.toStringAsFixed(0)} FPS',
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                  if (_isTorchOn) ...<Widget>[
                                    const SizedBox(width: 6),
                                    const Icon(
                                      Icons.flashlight_on,
                                      color: Color(0xFFFFD600),
                                      size: 16,
                                    ),
                                  ],
                                ],
                              ),
                            );
                          },
                        );
                      },
                    ),
                    if (_activeAlert != null && _mode == AppMode.objectDetection)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: _AzimuthRadarBar(alert: _activeAlert!),
                      ),
                  ],
                ),
              ),
            ),

            // 3. SALT-OKUNUR (DOKUNULMAZ) ALT YÜKSEK KONTRASTLI ALTYAZI BANDI
            //    Hiçbir küçük buton yok — ekranın bu alanı da sesli komut/hareketleri alır!
            Positioned(
              left: 12,
              right: 12,
              bottom: 12,
              child: IgnorePointer(
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.88),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: isCritical
                          ? const Color(0xFFFF1744)
                          : const Color(0xFFFFD600),
                      width: 2,
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: <Widget>[
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFFD600),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              _mode.title,
                              style: const TextStyle(
                                color: Colors.black,
                                fontWeight: FontWeight.w900,
                                fontSize: 13,
                              ),
                            ),
                          ),
                          StreamBuilder<SensorConnectionState>(
                            stream: _sensorManager.stateStream,
                            initialData: _sensorManager.state,
                            builder: (context, snap) {
                              final reading = snap.data?.latestReading;
                              final distLabel = reading != null && reading.isValid
                                  ? '${reading.filteredCm} cm'
                                  : (_activeAlert != null
                                      ? '~${_activeAlert!.distanceCm} cm'
                                      : 'Sesli Kontrol');
                              return Text(
                                distLabel,
                                style: TextStyle(
                                  color: isCritical
                                      ? const Color(0xFFFF5252)
                                      : const Color(0xFF00E676),
                                  fontWeight: FontWeight.w800,
                                  fontSize: 14,
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          _isListening && _lastTranscript.isNotEmpty
                              ? 'Komut: "$_lastTranscript"'
                              : _statusBanner,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'Uzun Bas / Ses Kısma: Komut • 2x Dokun / Yana Kaydır: Mod • Yukarı: Konum • Aşağı: Sustur',
                        style: TextStyle(
                          color: Colors.white60,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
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
