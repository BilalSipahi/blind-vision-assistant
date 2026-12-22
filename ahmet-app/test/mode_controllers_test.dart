import 'package:blindvision/core/engines/currency_parser.dart';
import 'package:blindvision/core/engines/decision_engine.dart';
import 'package:blindvision/core/engines/object_finder_engine.dart';
import 'package:blindvision/core/models/app_mode.dart';
import 'package:blindvision/core/models/depth_zone_summary.dart';
import 'package:blindvision/core/models/detection_result.dart';
import 'package:blindvision/core/models/obstacle_alert.dart';
import 'package:blindvision/core/models/scene_data.dart';
import 'package:blindvision/features/camera/camera_health_monitor.dart';
import 'package:blindvision/features/modes/app_mode_provider.dart';
import 'package:blindvision/features/modes/market/market_mode.dart';
import 'package:blindvision/features/modes/mode_controller.dart';
import 'package:blindvision/features/modes/mode_registry.dart';
import 'package:blindvision/services/audio/audio_coordinator.dart';
import 'package:blindvision/services/audio/haptic_service.dart';
import 'package:blindvision/services/vision/ocr_vision_service.dart';
import 'package:blindvision/services/vision/yolo_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const DepthZoneSummary _clearDepth = DepthZoneSummary(
  leftProximity: 0,
  centerProximity: 0,
  rightProximity: 0,
  hasCloseLeft: false,
  hasCloseCenter: false,
  hasCloseRight: false,
);

class _FakeHost implements ModeHost {
  @override
  bool isMuted = false;
  @override
  bool isDropBeaconActive = false;
  @override
  bool isListening = false;

  final List<String> statuses = <String>[];
  List<DetectionResult>? detections;
  DepthZoneSummary? depth;
  ObstacleAlert? alert;
  final List<ObstacleAlert> dispatched = <ObstacleAlert>[];

  @override
  void showStatus(String text) => statuses.add(text);

  @override
  void showDetections(List<DetectionResult> detections, {DepthZoneSummary? depth}) {
    this.detections = detections;
    if (depth != null) this.depth = depth;
  }

  @override
  void showAlert(ObstacleAlert? alert) => this.alert = alert;

  @override
  Future<void> dispatchAlert(ObstacleAlert alert) async => dispatched.add(alert);
}

class _FakeScene implements SceneData {
  @override
  List<DetectionResult> latestDetections = const <DetectionResult>[];
  @override
  DepthZoneSummary? latestDepthSummary;
  @override
  String latestOcrRawText = '';
}

/// Titreşim platformuna gitmeden arama darbelerini sayar.
class _CountingHaptics extends HapticService {
  int searchPulses = 0;

  @override
  Future<void> triggerSearchPulse() async => searchPulses++;
}

class _Harness {
  _Harness() {
    audio = AudioCoordinator(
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
    registry = ModeRegistry(
      ModeServices(
        decisionEngine: decision,
        currencyEngine: CurrencyVisionEngine(),
        objectFinder: ObjectFinderEngine(decisionEngine: decision),
        audio: audio,
        haptics: haptics,
        scene: scene,
        latestSensorReading: () => null,
        currentAddress: () => null,
      ),
      host,
    );
  }

  final _CountingHaptics haptics = _CountingHaptics();
  final _FakeHost host = _FakeHost();
  final _FakeScene scene = _FakeScene();
  final List<String> spoken = <String>[];
  late final AudioCoordinator audio;
  late final ModeRegistry registry;
}

Future<void> _flush() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  group('ModeRegistry', () {
    test('her mod kendi denetleyicisine ve ayrı kısa sese sahip', () {
      final h = _Harness();
      final earcons = <Object>{};
      for (final mode in AppMode.values) {
        final controller = h.registry.of(mode);
        expect(controller.mode, mode);
        earcons.add(controller.earcon);
      }
      expect(earcons, hasLength(AppMode.values.length));
    });
  });

  group('Serbest Yürüyüş', () {
    test('engel yoksa kutuları temizler ve bekleme sonrası "önün açık" der', () {
      final h = _Harness();
      final mode = h.registry.freeWalk;
      final t0 = DateTime(2026, 12, 22, 10);
      const frame = FrameAnalysisResult(
        detections: <DetectionResult>[],
        depthSummary: _clearDepth,
      );
      mode.onFrameAnalysis(frame, t0);
      expect(h.host.detections, isEmpty);
      expect(h.host.depth, same(_clearDepth));
      expect(h.host.alert, isNull);
      expect(h.host.statuses, contains('Önün açık — çevre taranıyor.'));

      // Dinlerken durum metnine dokunulmaz.
      h.host.statuses.clear();
      h.host.isListening = true;
      mode.onFrameAnalysis(frame, t0.add(const Duration(seconds: 5)));
      expect(h.host.statuses, isEmpty);
    });
  });

  group('Kayıp Eşya', () {
    test('arama başlatır, özetinde hedefi söyler ve çıkışta temizler', () {
      final h = _Harness();
      final mode = h.registry.lostItem;
      expect(mode.buildSummary(), startsWith('Kadrajda aranabilir eşya yok.'));

      expect(
        mode.beginSearch('çanta'),
        'Çanta arıyorum. Telefonu göğsünün önünde dik tut, yavaşça sağa sola çevir.',
      );
      expect(mode.activeTarget, 'çanta');
      expect(mode.search, isNotNull);
      expect(mode.buildSummary(), contains('Aradığın eşya: çanta'));

      mode.onExit();
      expect(mode.activeTarget, isNull);
      expect(mode.search, isNull);
    });

    FrameAnalysisResult cupFrame(double size) => FrameAnalysisResult(
      detections: <DetectionResult>[
        DetectionResult(
          label: 'cup',
          confidence: 0.8,
          left: 0.5 - size / 2,
          right: 0.5 + size / 2,
          top: 0.5 - size / 2,
          bottom: 0.5 + size / 2,
        ),
      ],
      depthSummary: _clearDepth,
    );

    test('bardak görününce yön söylenir, titreşir; çok yakında "elini uzat" deyip biter', () async {
      final h = _Harness();
      final mode = h.registry.lostItem;
      final t0 = DateTime(2026, 12, 22, 10);
      mode.beginSearch('bardak', now: t0);

      mode.onFrameAnalysis(cupFrame(0.2), t0);
      mode.onFrameAnalysis(cupFrame(0.2), t0.add(const Duration(milliseconds: 100)));
      await _flush();
      expect(h.spoken.single, startsWith('Bardak görüldü. Tam önünde'));
      expect(h.host.statuses.last, startsWith('Bardak görüldü.'));
      expect(h.haptics.searchPulses, 1);

      // Bu boyutta (alan 0,04) darbe aralığı ~0,82 sn.
      mode.tick(t0.add(const Duration(milliseconds: 700)));
      expect(h.haptics.searchPulses, 1);
      mode.onFrameAnalysis(cupFrame(0.2), t0.add(const Duration(milliseconds: 950)));
      expect(h.haptics.searchPulses, 2);

      mode.onFrameAnalysis(cupFrame(0.7), t0.add(const Duration(milliseconds: 1000)));
      await _flush();
      expect(h.spoken.last, 'Bardak tam önünde, çok yakın. Elini uzat.');
      expect(mode.search, isNull);
      expect(mode.activeTarget, isNull);
    });

    test('sessizdeyken konuşmaz ve titremez ama durumu yazar', () async {
      final h = _Harness();
      final mode = h.registry.lostItem;
      final t0 = DateTime(2026, 12, 22, 10);
      h.host.isMuted = true;
      mode.beginSearch('bardak', now: t0);
      mode.onFrameAnalysis(cupFrame(0.2), t0);
      mode.onFrameAnalysis(cupFrame(0.2), t0.add(const Duration(milliseconds: 100)));
      await _flush();
      expect(h.spoken, isEmpty);
      expect(h.haptics.searchPulses, 0);
      expect(h.host.statuses.last, startsWith('Bardak görüldü.'));
      mode.onExit();
    });

    test('aramayı durdur: arama varsa bitirir, yoksa false döner', () {
      final h = _Harness();
      final mode = h.registry.lostItem;
      expect(mode.cancelSearch(), isFalse);
      mode.beginSearch('şişe');
      expect(mode.cancelSearch(), isTrue);
      expect(mode.search, isNull);
      expect(mode.activeTarget, isNull);
    });

    test('30 sn görülmezse vazgeçer ve hedefi temizler', () async {
      final h = _Harness();
      final mode = h.registry.lostItem;
      final t0 = DateTime(2026, 12, 22, 10);
      mode.beginSearch('kutu', now: t0);
      mode.tick(t0.add(const Duration(seconds: 30)));
      await _flush();
      expect(h.spoken.single, 'Kutu görünmedi. Başka bir yerde deneyelim.');
      expect(mode.search, isNull);
    });
  });

  group('Para ve Ödeme', () {
    test('para görünmüyorsa özet yönlendirme verir', () {
      final h = _Harness();
      expect(
        h.registry.money.buildSummary(),
        'Kamera önünde henüz Türk lirası algılanmadı. Paraları kameraya yaklaştır.',
      );
    });

    test('OCR para metnini söyler; sessizdeyken söylemez', () async {
      final h = _Harness();
      final now = DateTime(2026, 12, 22, 10);
      const result = OcrScanResult(rawFullText: '100 TL', currencyText: '100 Türk lirası');

      h.host.isMuted = true;
      h.registry.money.onOcrResult(result, now);
      await _flush();
      expect(h.spoken, isEmpty);

      h.host.isMuted = false;
      h.registry.money.onOcrResult(result, now);
      await _flush();
      expect(h.host.statuses.last, 'Para: 100 Türk lirası');
      expect(h.spoken, <String>['100 Türk lirası']);
    });
  });

  group('Market', () {
    test('son kullanma tarihi metinden önce söylenir', () {
      expect(
        MarketMode.spokenTextFor(
          const OcrScanResult(
            rawFullText: 'x',
            centralCleanText: 'Parol',
            expirationDate: '03.2027',
          ),
        ),
        'Son kullanma tarihi 03.2027. Parol',
      );
      expect(
        MarketMode.spokenTextFor(const OcrScanResult(rawFullText: '', centralCleanText: '  ')),
        isNull,
      );
    });

    test('özet son okunan metni verir', () {
      final h = _Harness();
      expect(h.registry.market.buildSummary(), 'Henüz okunabilir metin algılanmadı.');
      h.scene.latestOcrRawText = 'Süt 1 L ';
      expect(h.registry.market.buildSummary(), 'Okunan metin: Süt 1 L');
    });

    test('trafik ışığı veya yaya geçidi yoksa hiçbir şey yapmaz', () {
      final h = _Harness();
      h.registry.market.onFrameAnalysis(
        const FrameAnalysisResult(detections: <DetectionResult>[], depthSummary: _clearDepth),
        DateTime(2026, 12, 22, 10),
      );
      expect(h.host.statuses, isEmpty);
      expect(h.host.dispatched, isEmpty);
    });
  });

  group('CameraHealthMonitor', () {
    const blocked = DepthZoneSummary(
      leftProximity: 0,
      centerProximity: 0,
      rightProximity: 0,
      hasCloseLeft: false,
      hasCloseCenter: false,
      hasCloseRight: false,
      avgLuma: 5,
      lumaStd: 1,
    );
    const dark = DepthZoneSummary(
      leftProximity: 0,
      centerProximity: 0,
      rightProximity: 0,
      hasCloseLeft: false,
      hasCloseCenter: false,
      hasCloseRight: false,
      avgLuma: 30,
    );

    test('kapalı mercek 2,5 sn sürünce bir kez uyarır, 20 sn susar', () {
      final m = CameraHealthMonitor();
      final t0 = DateTime(2026, 12, 22, 10);
      CameraHealthPrompt? at(int ms) => m.evaluate(
            blocked,
            t0.add(Duration(milliseconds: ms)),
            torchOn: false,
            speechBusy: false,
          );
      expect(at(0), isNull);
      expect(at(2400), isNull);
      expect(at(2500)?.issue, CameraHealthIssue.lensBlocked);
      expect(at(10000), isNull);
      expect(at(22600)?.issue, CameraHealthIssue.lensBlocked);
    });

    test('karanlıkta fener önerir; fener açıkken veya konuşurken susar', () {
      final m = CameraHealthMonitor();
      final t0 = DateTime(2026, 12, 22, 10);
      expect(m.evaluate(dark, t0, torchOn: false, speechBusy: false), isNull);
      final late = t0.add(const Duration(seconds: 3));
      expect(m.evaluate(dark, late, torchOn: true, speechBusy: false), isNull);
      expect(m.evaluate(dark, late, torchOn: false, speechBusy: true), isNull);
      // Fener açıkken sayaç sıfırlandığı için yeniden 2,5 sn beklenir.
      expect(m.evaluate(dark, late, torchOn: false, speechBusy: false), isNull);
      final prompt = m.evaluate(
        dark,
        late.add(const Duration(milliseconds: 2500)),
        torchOn: false,
        speechBusy: false,
      );
      expect(prompt?.issue, CameraHealthIssue.darkEnvironment);
      expect(prompt?.message, CameraHealthMonitor.darkMessage);
    });
  });

  test('appModeProvider Serbest Yürüyüşle başlar ve seçimi tutar', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    expect(container.read(appModeProvider), AppMode.freeWalk);
    container.read(appModeProvider.notifier).select(AppMode.market);
    expect(container.read(appModeProvider), AppMode.market);
  });
}
