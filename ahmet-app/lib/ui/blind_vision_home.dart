import 'dart:async';

import 'package:camera/camera.dart';
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';

import '../core/engines/decision_engine.dart';
import '../core/engines/local_assistant_engine.dart';
import '../core/models/app_mode.dart';
import '../core/models/detection_result.dart';
import '../core/models/obstacle_alert.dart';
import '../core/models/sensor_reading.dart';
import '../services/audio/haptic_service.dart';
import '../services/audio/spatial_audio_service.dart';
import '../services/audio/voice_assistant_service.dart';
import '../services/hardware/hardware_key_service.dart';
import '../services/location/location_navigation_service.dart';
import '../services/sensor/sensor_connection_manager.dart';
import '../services/sensor/sensor_connection_state.dart';
import '../services/vision/ocr_vision_service.dart';
import '../services/vision/vision_pipeline_service.dart';
import 'sheets/hardware_sheet.dart';
import 'sheets/map_sheet.dart';
import 'widgets/detection_overlay_painter.dart';

/// Tek Tam Ekran "Sıfır Karmaşa" Görme Engelli Erişilebilir Ana Ekranı.
///
/// Etkileşim Kuralları (Eyes-Free / TalkBack Uyumlu):
/// - Açılır açılmaz arka kamera + YOLOv8n (15 FPS) + 3B Mekansal Ses + GPS aktif olur.
/// - Ekrana KISA DOKUNMA: Mod değiştirir (Nesne -> Metin/İlaç OCR -> TL Para).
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
  final HapticService _haptics = HapticService();
  final HardwareKeyService _hardwareKeys = HardwareKeyService();
  final LocationNavigationService _locationService = LocationNavigationService();
  late final SensorConnectionManager _sensorManager = SensorConnectionManager(
    enablePlatformChannels: widget.autoStartPlatformServices,
  );
  final VisionPipelineService _visionPipeline = VisionPipelineService();

  AppMode _mode = AppMode.objectDetection;
  List<DetectionResult> _detections = const <DetectionResult>[];
  ObstacleAlert? _activeAlert;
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
      _statusBanner = 'Nesne ve Engel Tespiti hazır. Mod için dokun, soru için uzun bas.';
    }
  }

  void _wireStreams() {
    _subs.add(
      _visionPipeline.detectionsStream.listen(_onDetections),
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
      _sensorManager.readingStream.listen(_onSensorReading),
    );
    _subs.add(
      _hardwareKeys.events.listen((action) {
        if (action == 'push_to_talk') {
          _startPushToTalk();
        }
      }),
    );
  }

  Future<void> _bootstrapAllSystems() async {
    await _requestCorePermissions();

    await _spatialAudio.initialize();
    await _voiceAssistant.initialize();
    _hardwareKeys.initialize();
    _sensorManager.initialize();

    // GPS konum izni ile harita ve adres bilgisini arka planda hemen aç
    unawaited(_locationService.startTracking());

    try {
      await _visionPipeline.initialize();
      if (mounted) {
        setState(() {
          _cameraError = null;
          _statusBanner =
              'Nesne ve engel tespiti aktif. Mod için dokun, soru sormak için uzun bas.';
        });
      }
      await _voiceAssistant.speak(
        'BlindVision hazır. ${_mode.spokenAnnouncement}',
        force: true,
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _cameraError = 'Kamera başlatılamadı: $e';
          _statusBanner = 'Kamera izni gerekli veya kamera bulunamadı.';
        });
      }
      await _voiceAssistant.speak(
        'Kamera başlatılamadı. Lütfen kamera iznini kontrol edin.',
        force: true,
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

  void _onDetections(List<DetectionResult> detections) {
    final alert = _decisionEngine.evaluate(
      detections: detections,
      sensorReading: _sensorManager.latestReading,
    );

    if (mounted) {
      setState(() {
        _detections = detections;
        _activeAlert = alert;
        if (alert != null && alert.spokenMessage != null) {
          _statusBanner = alert.spokenMessage!;
        }
      });
    }

    if (alert != null) {
      _dispatchAlertFeedback(alert);
    }
  }

  void _onSensorReading(SensorReading reading) {
    // Kamera nesne göremese bile (cam kapı / ayna / karanlık) ultrasonik < 120 cm
    // geldiği anda derhal şeffaf engel güvenlik değerlendirmesini tetikle.
    if (_mode != AppMode.objectDetection) return;
    final alert = _decisionEngine.evaluate(
      detections: _detections,
      sensorReading: reading,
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
    if (alert.shouldPlaySonar) {
      unawaited(_spatialAudio.playForAlert(alert));
    }
    if (alert.shouldSpeak && alert.spokenMessage != null) {
      await _voiceAssistant.speak(
        alert.spokenMessage!,
        force: alert.urgency == AlertUrgency.critical,
      );
    }
  }

  void _onOcrResult(OcrScanResult result) {
    if (_mode == AppMode.currencyRecognition) {
      if (result.currencyText != null) {
        if (mounted) {
          setState(() => _statusBanner = 'Para: ${result.currencyText}');
        }
        _voiceAssistant.speak(result.currencyText!);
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
        _voiceAssistant.speak(spoken);
      }
    }
  }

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
      await _voiceAssistant.speak(nextMode.spokenAnnouncement, force: true);
    }
  }

  Future<void> _startPushToTalk() async {
    if (_isListening) {
      await _voiceAssistant.stopListening();
      if (mounted) setState(() => _isListening = false);
      return;
    }

    setState(() {
      _isListening = true;
      _lastTranscript = '';
      _statusBanner = 'Dinliyorum... Sorunu söyle.';
    });

    if (!widget.autoStartPlatformServices) return;

    unawaited(_haptics.triggerListeningStart());
    final started = await _voiceAssistant.startListening(
      onPartialResult: (partial) {
        if (mounted) setState(() => _lastTranscript = partial);
      },
      onFinalResult: (question) async {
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
      setState(() {
        _isListening = false;
        _statusBanner = 'Mikrofon veya Türkçe konuşma tanıma başlatılamadı.';
      });
      await _voiceAssistant.speak(
        'Mikrofon başlatılamadı. Lütfen mikrofon iznini kontrol edin.',
        force: true,
      );
    }
  }

  Future<void> _handleSpokenQuestion(String question) async {
    if (question.trim().isEmpty) {
      await _voiceAssistant.speak('Seni duyamadım, tekrar sorar mısın?', force: true);
      return;
    }

    // 1. Önce sesli Google Maps yürüme rotası isteği mi kontrol et
    final navDestination =
        LocationNavigationService.extractNavigationDestination(question);
    if (navDestination != null) {
      final msg = '$navDestination için Google Haritalar yürüme rotası başlatılıyor.';
      if (mounted) setState(() => _statusBanner = msg);
      await _voiceAssistant.speak(msg, force: true);
      await _locationService.openGoogleMapsWalkingTo(navDestination);
      return;
    }

    // 2. Güncel kare üzerinden hem OCR hem YOLO taraması al (PC'siz, 100% çevrimdışı)
    await _visionPipeline.captureFreshSnapshotForQuestion();

    final snapshot = SceneSnapshot(
      detections: _visionPipeline.latestDetections,
      ocrRawText: _visionPipeline.latestOcrRawText,
      sensorReading: _sensorManager.latestReading,
      currentAddress: _locationService.snapshot.address,
    );

    final answer = _assistantEngine.answerQuestion(question, snapshot);
    if (mounted) {
      setState(() => _statusBanner = answer);
    }
    await _voiceAssistant.speak(answer, force: true);
  }

  void _openMapSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.black,
      builder: (_) => MapNavigationSheet(
        locationService: _locationService,
        enableMapTiles: widget.autoStartPlatformServices,
        onSpeak: (text) => _voiceAssistant.speak(text, force: true),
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
        onVolumeTriggerChanged: (enabled) {
          setState(() => _volumeTriggerEnabled = enabled);
          _hardwareKeys.setVolumeKeyTriggerEnabled(enabled);
        },
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!widget.autoStartPlatformServices) return;
    if (state == AppLifecycleState.paused) {
      _visionPipeline.stopStream();
    } else if (state == AppLifecycleState.resumed) {
      _visionPipeline.startStream();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final sub in _subs) {
      sub.cancel();
    }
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
            // 1. TAM EKRAN KAMERA + YOLO KUTULARI + EYES-FREE DOKUNMA ALANI
            Semantics(
              label:
                  'Canlı görüş alanı. Aktif mod: ${_mode.title}. Mod değiştirmek için kısa dokun, sesli soru sormak için uzun bas.',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _cycleMode,
                onLongPress: _startPushToTalk,
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    if (cameraController != null &&
                        cameraController.value.isInitialized)
                      CameraPreview(cameraController)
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
                    if (_mode == AppMode.objectDetection)
                      CustomPaint(
                        painter: DetectionOverlayPainter(
                          detections: _detections,
                          activeAlert: _activeAlert,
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

            // 2. ÜST KOMPAKT ERİŞİLEBİLİR ÇUBUK (Kulaklık + Sensör + Harita + Bağlantı)
            Positioned(
              top: 8,
              left: 10,
              right: 10,
              child: Row(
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
                                headphones ? Icons.headphones : Icons.volume_up,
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
