import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../models/app_mode.dart';
import '../models/detection_result.dart';
import '../services/bluetooth_service.dart';
import '../services/currency_recognizer.dart';
import '../services/decision_engine.dart';
import '../services/text_reader.dart';
import '../services/tts_service.dart';
import '../services/yolo_detector.dart';
import '../utils/camera_image_utils.dart';
import 'widgets/detection_overlay.dart';

class BlindVisionHomeScreen extends StatefulWidget {
  const BlindVisionHomeScreen({super.key});

  @override
  State<BlindVisionHomeScreen> createState() => _BlindVisionHomeScreenState();
}

class _BlindVisionHomeScreenState extends State<BlindVisionHomeScreen>
    with WidgetsBindingObserver {
  static const int _inferenceIntervalMs = 150;

  final DecisionEngine _decisionEngine = DecisionEngine();
  final TtsService _ttsService = TtsService();
  final BluetoothSppService _bluetoothService = BluetoothSppService();
  final TextReaderService _textReader = TextReaderService();
  final CurrencyRecognizerService _currencyRecognizer =
      CurrencyRecognizerService();

  YoloDetector? _yoloDetector;
  CameraController? _cameraController;
  StreamSubscription<BluetoothSensorState>? _btSubscription;

  AppMode _currentMode = AppMode.objectDetection;
  BluetoothSensorState _sensorState = BluetoothSensorState.disconnected;
  List<DetectionResult> _detections = const <DetectionResult>[];

  String _statusText = 'Sistem hazırlanıyor...';
  String _lastAnnouncement = '';
  bool _permissionsDenied = false;
  bool _isProcessingFrame = false;
  int _lastInferenceMs = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bootstrapSystem();
  }

  Future<void> _bootstrapSystem() async {
    await WakelockPlus.enable();
    await _ttsService.initialize();

    _btSubscription = _bluetoothService.stream.listen((state) {
      if (!mounted) return;
      setState(() {
        _sensorState = state;
      });
    });

    await _loadModels();
    await _requestPermissionsAndStart();

    await _ttsService.speak(
      'Görme engelli asistanı aktif. Mod değiştirmek için ekrana dokunun.',
      force: true,
    );
  }

  Future<void> _loadModels() async {
    try {
      _yoloDetector = await YoloDetector.create();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _statusText =
            'Model Hatası: $e\nassets/models klasöründe .tflite ve labels.txt olmalıdır.';
      });
    }

    await _currencyRecognizer.tryLoadCustomModel();
  }

  Future<void> _requestPermissionsAndStart() async {
    final permissions = <Permission>[Permission.camera];
    if (Platform.isAndroid) {
      permissions.addAll(<Permission>[
        Permission.bluetoothConnect,
        Permission.bluetoothScan,
      ]);
    }

    final statuses = await permissions.request();
    final cameraGranted = statuses[Permission.camera]?.isGranted ?? false;

    if (!cameraGranted) {
      if (!mounted) return;
      setState(() {
        _permissionsDenied = true;
        _statusText = 'Kamera izni gerekli. Lütfen izin verin.';
      });
      await _ttsService.speak(
        'Kamera izni verilmedi. Devam etmek için kamera izni verin.',
        force: true,
      );
      return;
    }

    if (!mounted) return;
    setState(() {
      _permissionsDenied = false;
    });

    _bluetoothService.startListening();
    await _startCamera();
  }

  Future<void> _startCamera() async {
    if (!mounted) return;
    setState(() {
      _statusText = 'Kamera başlatılıyor...';
    });

    try {
      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        if (!mounted) return;
        setState(() {
          _statusText = 'Cihazda kullanılabilir kamera bulunamadı.';
        });
        return;
      }

      final backCamera = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );

      final controller = CameraController(
        backCamera,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: Platform.isAndroid
            ? ImageFormatGroup.nv21
            : ImageFormatGroup.bgra8888,
      );

      await controller.initialize();
      await controller.lockCaptureOrientation(DeviceOrientation.portraitUp);

      if (!mounted) {
        await controller.dispose();
        return;
      }

      _cameraController = controller;
      setState(() {
        _statusText = '${_currentMode.title} Aktif';
      });

      await controller.startImageStream(_onCameraImage);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _statusText = 'Kamera Başlatma Hatası: $e';
      });
    }
  }

  Future<void> _onCameraImage(CameraImage image) async {
    if (_isProcessingFrame || !mounted) return;

    final int now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastInferenceMs < _inferenceIntervalMs) return;

    _isProcessingFrame = true;
    _lastInferenceMs = now;

    try {
      final nv21Bytes = CameraImageUtils.toNv21Bytes(image);
      if (nv21Bytes == null) return;

      final int sensorOrientation =
          _cameraController?.description.sensorOrientation ?? 90;

      switch (_currentMode) {
        case AppMode.objectDetection:
          await _processObjectDetection(
            nv21Bytes: nv21Bytes,
            width: image.width,
            height: image.height,
            sensorOrientation: sensorOrientation,
          );
          break;
        case AppMode.textReading:
          await _processTextReading(
            nv21Bytes: nv21Bytes,
            width: image.width,
            height: image.height,
            sensorOrientation: sensorOrientation,
          );
          break;
        case AppMode.currencyRecognition:
          await _processCurrencyRecognition(
            nv21Bytes: nv21Bytes,
            width: image.width,
            height: image.height,
            sensorOrientation: sensorOrientation,
          );
          break;
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _statusText = 'Analiz Hatası: $e';
        });
      }
    } finally {
      _isProcessingFrame = false;
    }
  }

  Future<void> _processObjectDetection({
    required Uint8List nv21Bytes,
    required int width,
    required int height,
    required int sensorOrientation,
  }) async {
    final detector = _yoloDetector;
    if (detector == null) return;

    final results = detector.detectFromNv21(
      nv21Bytes: nv21Bytes,
      width: width,
      height: height,
      sensorOrientation: sensorOrientation,
    );

    final int distanceCm = _sensorState.hasValidDistance
        ? _sensorState.distanceCm
        : -1;
    final warning = _decisionEngine.evaluateDetections(results, distanceCm);

    if (!mounted) return;

    if (warning != null) {
      setState(() {
        _detections = results;
        _statusText = warning;
        _lastAnnouncement = warning;
      });
      await HapticFeedback.lightImpact();
      await _ttsService.speak(warning);
    } else {
      final topDetections = results
          .map((d) {
            final label = _decisionEngine.getDisplayLabel(d.label);
            if (label == null) return null;
            return '$label (%${(d.confidence * 100).round()})';
          })
          .whereType<String>()
          .take(3)
          .join(', ');

      final distanceStr =
          distanceCm > 0 ? '$distanceCm cm' : _sensorState.status;

      setState(() {
        _detections = results;
        _statusText = topDetections.isNotEmpty
            ? 'Tespit: $topDetections | Mesafe: $distanceStr'
            : 'Sistem Aktif (Tespit Yok) | $distanceStr';
      });
    }
  }

  Future<void> _processTextReading({
    required Uint8List nv21Bytes,
    required int width,
    required int height,
    required int sensorOrientation,
  }) async {
    final recognized = await _textReader.processNv21Frame(
      nv21Bytes: nv21Bytes,
      width: width,
      height: height,
      sensorOrientation: sensorOrientation,
    );

    if (!mounted || recognized == null) return;

    setState(() {
      _detections = const <DetectionResult>[];
      _statusText = 'Okunan Metin: $recognized';
      _lastAnnouncement = recognized;
    });
    await HapticFeedback.selectionClick();
    await _ttsService.speak(recognized);
  }

  Future<void> _processCurrencyRecognition({
    required Uint8List nv21Bytes,
    required int width,
    required int height,
    required int sensorOrientation,
  }) async {
    final currency = await _currencyRecognizer.processNv21Frame(
      nv21Bytes: nv21Bytes,
      width: width,
      height: height,
      sensorOrientation: sensorOrientation,
    );

    if (!mounted || currency == null) return;

    setState(() {
      _detections = const <DetectionResult>[];
      _statusText = 'Algılanan Para: $currency';
      _lastAnnouncement = currency;
    });
    await HapticFeedback.mediumImpact();
    await _ttsService.speak(currency);
  }

  void _selectMode(AppMode mode) {
    if (_currentMode == mode) {
      _ttsService.speak(mode.spokenAnnouncement, force: true);
      return;
    }

    HapticFeedback.heavyImpact();
    setState(() {
      _currentMode = mode;
      _detections = const <DetectionResult>[];
      _statusText = mode.title;
    });

    _decisionEngine.reset();
    _textReader.reset();
    _currencyRecognizer.reset();
    _ttsService.speak(mode.spokenAnnouncement, force: true);
  }

  void _cycleMode() {
    _selectMode(_currentMode.next());
  }

  void _repeatLastAnnouncement() {
    HapticFeedback.mediumImpact();
    final text = _lastAnnouncement.isNotEmpty
        ? _lastAnnouncement
        : _currentMode.spokenAnnouncement;
    _ttsService.speak(text, force: true);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final controller = _cameraController;
    if (controller == null || !controller.value.isInitialized) return;

    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      controller.stopImageStream().catchError((_) {});
      controller.dispose();
      _cameraController = null;
    } else if (state == AppLifecycleState.resumed) {
      _startCamera();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    WakelockPlus.disable();
    _btSubscription?.cancel();
    _bluetoothService.dispose();
    _cameraController?.dispose();
    _yoloDetector?.close();
    _textReader.close();
    _currencyRecognizer.close();
    _ttsService.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Color accent = _currentMode.accentColor;

    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(
          children: [
            _buildTopHud(accent),
            Expanded(
              child: _buildCameraViewport(accent),
            ),
            _buildBottomPanel(accent),
          ],
        ),
      ),
    );
  }

  Widget _buildTopHud(Color accent) {
    final bool connected = _sensorState.connected;
    final String sensorBadgeText = _sensorState.hasValidDistance
        ? 'ToF: ${_sensorState.distanceCm} cm'
        : _sensorState.status;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      color: const Color(0xFF0E1116),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              liveRegion: true,
              label: 'Aktif mod: ${_currentMode.title}',
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: accent, width: 1.5),
                    ),
                    child: Icon(_currentMode.icon, color: accent, size: 22),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _currentMode.title,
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
                          children: [
                            Container(
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: connected
                                    ? const Color(0xFF00E676)
                                    : Colors.amberAccent,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                sensorBadgeText,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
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
          IconButton(
            tooltip: 'Son anonsu tekrarla',
            onPressed: _repeatLastAnnouncement,
            icon: const Icon(Icons.replay_rounded, color: Colors.white),
          ),
          IconButton(
            tooltip: _ttsService.isMuted ? 'Sesi aç' : 'Sesi kapat',
            onPressed: () {
              HapticFeedback.selectionClick();
              setState(() {
                _ttsService.toggleMute();
              });
            },
            icon: Icon(
              _ttsService.isMuted
                  ? Icons.volume_off_rounded
                  : Icons.volume_up_rounded,
              color: _ttsService.isMuted ? Colors.redAccent : accent,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCameraViewport(Color accent) {
    if (_permissionsDenied) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(
                Icons.camera_alt_outlined,
                color: Colors.amberAccent,
                size: 64,
              ),
              const SizedBox(height: 16),
              const Text(
                'Kamera ve Bluetooth izinleri gerekli',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 12),
              ElevatedButton.icon(
                onPressed: _requestPermissionsAndStart,
                icon: const Icon(Icons.lock_open_rounded),
                label: const Text('İzinleri Tekrar İste'),
              ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: openAppSettings,
                child: const Text('Uygulama Ayarlarını Aç'),
              ),
            ],
          ),
        ),
      );
    }

    final controller = _cameraController;
    final bool cameraReady = controller != null && controller.value.isInitialized;

    return Semantics(
      button: true,
      label:
          'Kamera alanı. Mod değiştirmek için dokunun. Şu an ${_currentMode.title} açık.',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _cycleMode,
        onDoubleTap: _repeatLastAnnouncement,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (cameraReady)
              ClipRect(
                child: FittedBox(
                  fit: BoxFit.cover,
                  child: SizedBox(
                    width: controller.value.previewSize?.height ?? 720,
                    height: controller.value.previewSize?.width ?? 1280,
                    child: CameraPreview(controller),
                  ),
                ),
              )
            else
              const Center(
                child: CircularProgressIndicator(color: Colors.white),
              ),
            if (cameraReady && _currentMode == AppMode.objectDetection)
              CustomPaint(
                painter: DetectionOverlayPainter(
                  detections: _detections,
                  decisionEngine: _decisionEngine,
                  accentColor: accent,
                ),
              ),
            Positioned(
              bottom: 12,
              left: 16,
              right: 16,
              child: Center(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.68),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: accent.withValues(alpha: 0.6),
                      width: 1,
                    ),
                  ),
                  child: const Text(
                    'Mod değiştirmek için ekrana dokunun',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBottomPanel(Color accent) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      decoration: const BoxDecoration(
        color: Color(0xFF0E1116),
        border: Border(
          top: BorderSide(color: Color(0xFF232A36), width: 1.5),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            liveRegion: true,
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFF171C24),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: accent.withValues(alpha: 0.55),
                  width: 1.5,
                ),
              ),
              child: Text(
                _statusText,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  height: 1.3,
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: AppMode.values.map((mode) {
              final bool selected = mode == _currentMode;
              return Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Semantics(
                    selected: selected,
                    button: true,
                    label: mode.title,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: () => _selectMode(mode),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        decoration: BoxDecoration(
                          color: selected
                              ? mode.accentColor
                              : const Color(0xFF1A202B),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: selected
                                ? mode.accentColor
                                : Colors.white24,
                            width: 1.5,
                          ),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              mode.icon,
                              size: 24,
                              color: selected ? Colors.black : Colors.white,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              mode.shortLabel,
                              style: TextStyle(
                                color: selected ? Colors.black : Colors.white,
                                fontSize: 14,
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

