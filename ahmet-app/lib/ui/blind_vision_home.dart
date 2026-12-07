import 'dart:async';

import 'package:camera/camera.dart';
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';

import '../core/engines/decision_engine.dart';
import '../core/engines/local_assistant_engine.dart';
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
  DateTime? _darkSince;
  DateTime _lastDarkPromptAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime? _awaitingTorchConsentUntil;
  DateTime? _blockedLensSince;
  DateTime _lastBlockedLensAlertAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _isTorchOn = false;
  bool _isDropBeaconActive = false;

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
      _hardwareKeys.events.listen((action) {
        if (action == 'push_to_talk') {
          _startPushToTalk();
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

    // GPS konum izni ile harita ve adres bilgisini arka planda hemen aç
    unawaited(_locationService.startTracking());

    try {
      await _visionPipeline.initialize();
      if (mounted) {
        setState(() {
          _cameraError = null;
          _statusBanner = _visionPipeline.isYoloReady
              ? 'Yapay zeka aktif — merdiven, engel ve derinlik taranıyor.'
              : 'Kamera hazır. Yapay zeka motoru başlatılıyor...';
        });
      }
      await _audioCoordinator.speak(
        'BlindVision hazır. ${_mode.spokenAnnouncement}',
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
        return mapped == 'trafik ışığı' && d.trafficLightColor != null;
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

  void _onOcrResult(OcrScanResult result) {
    if (_mode == AppMode.currencyRecognition) {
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

  /// Ekrana İKİ KEZ DOKUNULDUĞUNDA (onDoubleTap) mod değiştirir.
  Future<void> _cycleMode() async {
    final nextMode = _mode.next;
    _visionPipeline.setMode(nextMode);
    _decisionEngine.resetCooldowns();

    setState(() {
      _mode = nextMode;
      _activeAlert = null;
      _statusBanner = nextMode.spokenAnnouncement;
    });

    if (widget.autoStartPlatformServices) {
      unawaited(_haptics.triggerModeSwitch());
      await _audioCoordinator.speak(
        nextMode.spokenAnnouncement,
        priority: AudioPriority.userInteraction,
      );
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

    // 0. Sesli fener açma / kapatma ve karanlık ortam onayı (#3)
    final qLow = question
        .toLowerCase()
        .replaceAll('ı', 'i')
        .replaceAll('İ', 'i')
        .replaceAll('ş', 's')
        .replaceAll('ç', 'c')
        .replaceAll('ğ', 'g')
        .replaceAll('ö', 'o')
        .replaceAll('ü', 'u')
        .trim();
    final waitingTorchConsent = _awaitingTorchConsentUntil != null &&
        DateTime.now().isBefore(_awaitingTorchConsentUntil!);

    if (qLow.contains('feneri ac') ||
        qLow.contains('isigi ac') ||
        qLow.contains('flasi ac') ||
        (waitingTorchConsent &&
            (qLow.contains('evet') || qLow.contains('ac') || qLow.contains('olur')))) {
      _awaitingTorchConsentUntil = null;
      await _setTorch(true, spoken: 'Fener açıldı.');
      return;
    }
    if (qLow.contains('feneri kapat') ||
        qLow.contains('isigi kapat') ||
        qLow.contains('flasi kapat')) {
      _awaitingTorchConsentUntil = null;
      await _setTorch(false, spoken: 'Fener kapatıldı.');
      return;
    }
    if (waitingTorchConsent && qLow.contains('hayir')) {
      _awaitingTorchConsentUntil = null;
      const msg = 'Tamam, fener kapalı kalacak.';
      if (mounted) setState(() => _statusBanner = msg);
      await _audioCoordinator.speak(msg, priority: AudioPriority.userInteraction);
      return;
    }

    // 1. Önce sesli Google Maps yürüme rotası isteği mi kontrol et
    final navDestination =
        LocationNavigationService.extractNavigationDestination(question);
    if (navDestination != null) {
      final msg = '$navDestination için Google Haritalar yürüme rotası başlatılıyor.';
      if (mounted) setState(() => _statusBanner = msg);
      await _audioCoordinator.speak(
        msg,
        priority: AudioPriority.userInteraction,
      );
      await _locationService.openGoogleMapsWalkingTo(navDestination);
      return;
    }

    // 2. Güncel kare üzerinden hem OCR hem YOLO taraması al (PC'siz, 100% çevrimdışı)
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
                  _mode == AppMode.detailedDescription)
                CustomPaint(
                  painter: DetectionOverlayPainter(
                    detections: _detections,
                    unknownObstacles:
                        _depthSummary?.unknownObstacles ?? const <DetectionResult>[],
                    activeAlert: _activeAlert,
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
    final isCritical = _activeAlert?.urgency == AlertUrgency.critical;

    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            // 1. TAM EKRAN ORANTILI KAMERA + KUTU KATMANI + ÇİFT/ÜÇLÜ DOKUNMA / UZUN BASMA
            Semantics(
              label:
                  'Canlı görüş alanı. Aktif mod: ${_mode.title}. Mod için iki kez, fener için üç kez dokun, soru için uzun bas.',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _handleScreenTap,
                onLongPress: _startPushToTalk,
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
                            const Icon(
                              Icons.visibility,
                              color: Color(0xFFFFD600),
                              size: 72,
                            ),
                            const SizedBox(height: 16),
                            Text(
                              _cameraError ?? 'BlindVision Canlı Görüş Hazırlanıyor...',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 18,
                                fontWeight: FontWeight.w700,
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
                  ],
                ),
              ),
            ),

            // 2. ÜST KOMPAKT ERİŞİLEBİLİR ÇUBUK + EKRAN KOORDİNATINDA 3B YÖN RADARI
            Positioned(
              top: 8,
              left: 10,
              right: 10,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: StreamBuilder<AudioOutputMode>(
                          stream: _spatialAudio.outputModeStream,
                          initialData: _spatialAudio.outputMode,
                          builder: (context, audioSnap) {
                            final headphones =
                                audioSnap.data == AudioOutputMode.headphones3D;
                            return Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.78),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: headphones
                                      ? const Color(0xFF00E676)
                                      : const Color(0xFFFFD600),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Icon(
                                    headphones
                                        ? Icons.headphones
                                        : Icons.volume_up,
                                    color: headphones
                                        ? const Color(0xFF00E676)
                                        : const Color(0xFFFFD600),
                                    size: 18,
                                  ),
                                  const SizedBox(width: 6),
                                  Flexible(
                                    child: Text(
                                      headphones
                                          ? '3B Kulaklık • ${_fps.toStringAsFixed(0)} FPS'
                                          : 'Hoparlör • ${_fps.toStringAsFixed(0)} FPS',
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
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
                      _TopActionChip(
                        key: const Key('open_map_button'),
                        icon: Icons.map,
                        label: 'Harita',
                        onPressed: _openMapSheet,
                      ),
                      const SizedBox(width: 6),
                      _TopActionChip(
                        key: const Key('open_hardware_button'),
                        icon: Icons.tune,
                        label: 'Bağlantı',
                        onPressed: _openHardwareSheet,
                      ),
                    ],
                  ),
                  if (_activeAlert != null && _mode == AppMode.objectDetection)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: _AzimuthRadarBar(alert: _activeAlert!),
                    ),
                ],
              ),
            ),

            // 3. ALT YÜKSEK KONTRASTLI HUD + ERİŞİLEBİLİR BAS-KONUŞ BUTONU
            Positioned(
              left: 12,
              right: 12,
              bottom: 12,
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
                                    : 'Kamera Modu');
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
                            ? 'Soru: "$_lastTranscript"'
                            : _statusBanner,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    StreamBuilder<LocationSnapshot>(
                      stream: _locationService.stream,
                      initialData: _locationService.snapshot,
                      builder: (context, locSnap) {
                        final address = locSnap.data?.address;
                        if (address == null || address.isEmpty) {
                          return const SizedBox.shrink();
                        }
                        return Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Row(
                            children: <Widget>[
                              const Icon(
                                Icons.location_on,
                                color: Color(0xFFFFD600),
                                size: 15,
                              ),
                              const SizedBox(width: 4),
                              Expanded(
                                child: Text(
                                  address,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white70,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: ElevatedButton.icon(
                            key: const Key('push_to_talk_button'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: _isListening
                                  ? const Color(0xFFFF1744)
                                  : const Color(0xFFFFD600),
                              foregroundColor:
                                  _isListening ? Colors.white : Colors.black,
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            onPressed: _startPushToTalk,
                            icon: Icon(_isListening ? Icons.stop : Icons.mic),
                            label: Text(
                              _isListening
                                  ? 'Dinleniyor... (Durdur)'
                                  : 'Bas-Konuş (Soru Sor / Rota)',
                              style: const TextStyle(
                                fontWeight: FontWeight.w900,
                                fontSize: 15,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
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
              style: TextStyle(color: Colors.white70, fontSize: 10, fontWeight: FontWeight.w700),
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
              style: TextStyle(color: Colors.white70, fontSize: 10, fontWeight: FontWeight.w700),
            ),
          ],
        ),
      ),
    );
  }
}

class _TopActionChip extends StatelessWidget {
  const _TopActionChip({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: '$label panelini aç',
      child: ElevatedButton.icon(
        style: ElevatedButton.styleFrom(
          backgroundColor: const Color(0xFFFFD600),
          foregroundColor: Colors.black,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          minimumSize: const Size(0, 38),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        onPressed: onPressed,
        icon: Icon(icon, size: 18),
        label: Text(
          label,
          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
        ),
      ),
    );
  }
}
