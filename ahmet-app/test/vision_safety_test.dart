import 'dart:async';

import 'package:blindvision/core/engines/decision_engine.dart';
import 'package:blindvision/core/engines/voice_command_router.dart';
import 'package:blindvision/core/models/app_mode.dart';
import 'package:blindvision/core/models/depth_zone_summary.dart';
import 'package:blindvision/core/models/detection_result.dart';
import 'package:blindvision/features/camera/vision_watchdog.dart';
import 'package:blindvision/features/market/data/zxing_barcode_scanner.dart';
import 'package:blindvision/features/market/domain/barcode.dart';
import 'package:blindvision/features/money/data/money_recognizer.dart';
import 'package:blindvision/services/audio/audio_types.dart';
import 'package:blindvision/services/audio/voice_assistant_service.dart';
import 'package:blindvision/services/vision/frame_light.dart';
import 'package:blindvision/services/vision/frame_source.dart';
import 'package:blindvision/services/vision/ocr_vision_service.dart';
import 'package:blindvision/services/vision/vision_pipeline_service.dart';
import 'package:blindvision/services/vision/yolo_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:para_tanima/para_tanima.dart' show MoneyResult;

/// "Uyarı gelmiyor" görme engelli kullanıcı için "yol açık" demektir. Bu
/// testler görüntü durduğunda uygulamanın susmadığını doğrular.
DetectionResult _box(
  String label, {
  double confidence = 0.92,
  String? trafficLightColor,
}) => DetectionResult(
  label: label,
  confidence: confidence,
  left: 0.30,
  top: 0.30,
  right: 0.70,
  bottom: 0.80,
  trafficLightColor: trafficLightColor,
);

class _FakeYolo extends YoloService {
  _FakeYolo(this.initResults);

  final List<bool> initResults;
  int initCalls = 0;
  FrameAnalysisResult? next;

  @override
  Future<bool> initialize({
    String modelPath = '',
    String labelPath = '',
    String metaPath = '',
    String depthModelPath = '',
    DepthLoad depth = DepthLoad.reload,
  }) async {
    loads.add('${modelPath.split('/').last.split('_').first}:${depth.name}');
    if (initCalls >= initResults.length) return true;
    return initResults[initCalls++];
  }

  /// Yüklenen modeller ve bırakmalar, sırasıyla.
  final List<String> loads = <String>[];

  @override
  Future<void> release({bool vision = false, bool currency = false}) async =>
      loads.add('birak:${vision ? 'gorus' : ''}${currency ? 'para' : ''}');

  @override
  Future<FrameAnalysisResult?> detectFrame(VisionFrame frame) async => next;
}

class _FakeOcr extends OcrVisionService {
  String? text;

  @override
  Future<OcrScanResult?> processFrame(VisionFrame frame, {bool force = false}) async =>
      text == null ? null : OcrScanResult(rawFullText: text!);
}

class _FakeScanner implements BarcodeScanner {
  @override
  Future<ProductBarcode?> scan(VisionFrame frame) async => ProductBarcode.tryParse('8690504158912');
}

class _FakeMoney implements MoneyRecognizer {
  @override
  bool isReady = false;
  @override
  bool get isBusy => true;
  @override
  Future<bool> start() async => isReady = true;
  @override
  Future<MoneyResult?> read(VisionFrame frame) async => null;
  @override
  Future<void> close() async => isReady = false;
}

class _FakeSource implements FrameSource {
  final StreamController<VisionFrame> _controller =
      StreamController<VisionFrame>.broadcast(sync: true);
  @override
  String get name => 'sahte';
  @override
  bool isRunning = false;
  @override
  Stream<VisionFrame> get frames => _controller.stream;
  @override
  Future<void> start() async => isRunning = true;
  @override
  Future<void> stop() async => isRunning = false;
  @override
  Future<void> dispose() async {}

  void emit() => _controller.add(VisionFrame.jpeg(bytes: Uint8List(0)));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('VisionWatchdog', () {
    final t0 = DateTime(2026, 12, 25, 10);
    DateTime at(int s) => t0.add(Duration(seconds: s));

    /// [from]..[to] saniyeleri arasında her saniye denetler; bildirimleri toplar.
    List<(int, VisionFault, VisionReportKind)> run(
      VisionWatchdog dog,
      int from,
      int to, {
      DateTime? Function(int s)? frameAt,
      DateTime? Function(int s)? analysisAt,
      bool analysisExpected = true,
      bool aiReady = true,
      bool aiFailed = false,
    }) => <(int, VisionFault, VisionReportKind)>[
      for (var s = from; s <= to; s++)
        if (dog.check(
              at(s),
              analysisExpected: analysisExpected,
              aiReady: aiReady,
              aiFailed: aiFailed,
              lastFrameAt: (frameAt ?? at)(s),
              lastAnalysisAt: (analysisAt ?? at)(s),
            )
            case final report?)
          (s, report.fault, report.kind),
    ];

    test('her şey çalışırken susar', () {
      expect(run(VisionWatchdog(), 0, 120), isEmpty);
    });

    test('kare kesilince 5 sn sonra bildirir, 30 sn sonra hatırlatır, gelince haber verir', () {
      final dog = VisionWatchdog();
      expect(run(dog, 0, 10), isEmpty);
      expect(run(dog, 11, 50, frameAt: (_) => at(10)), <Object>[
        (15, VisionFault.noFrames, VisionReportKind.first),
        (45, VisionFault.noFrames, VisionReportKind.reminder),
      ]);
      expect(run(dog, 51, 60), <Object>[
        (51, VisionFault.noFrames, VisionReportKind.recovered),
      ]);
    });

    test('kamera yeniden başlatılırken sahte "düzeldi" demez', () {
      final dog = VisionWatchdog();
      run(dog, 0, 6, frameAt: (_) => null);
      expect(dog.activeFault, VisionFault.noFrames);
      dog.pause();
      expect(run(dog, 7, 20, frameAt: (_) => null), isEmpty);
      expect(dog.activeFault, VisionFault.noFrames);
    });

    test('kare varken analiz durursa bildirir; para modunda analiz beklenmez', () {
      final dog = VisionWatchdog();
      run(dog, 0, 5);
      expect(run(dog, 6, 15, analysisAt: (_) => at(5)), <Object>[
        (13, VisionFault.noAnalysis, VisionReportKind.first),
      ]);
      expect(
        run(VisionWatchdog(), 0, 60, analysisAt: (_) => null, analysisExpected: false),
        isEmpty,
      );
    });

    test('model yüklenirken sabırlı, yüklenemezse hemen bildirir', () {
      expect(
        run(VisionWatchdog(), 0, 30, aiReady: false, analysisAt: (_) => null),
        isEmpty,
      );
      expect(
        run(VisionWatchdog(), 0, 5, aiReady: false, aiFailed: true, analysisAt: (_) => null),
        <Object>[(1, VisionFault.aiUnavailable, VisionReportKind.first)],
      );
    });

    test('söylenemeyen bildirim bir sonraki denetimde yinelenir', () {
      final dog = VisionWatchdog();
      run(dog, 0, 5, frameAt: (_) => null);
      dog.postpone();
      expect(run(dog, 6, 8, frameAt: (_) => null), <Object>[
        (6, VisionFault.noFrames, VisionReportKind.retry),
      ]);
    });

    test('telefon uyuyup uyanınca eski süreyle alarm vermez', () {
      final dog = VisionWatchdog();
      run(dog, 0, 5);
      expect(run(dog, 600, 603, frameAt: (_) => at(5)), isEmpty);
    });
  });

  group('VisionPipelineService', () {
    late DateTime now;
    late _FakeYolo yolo;
    late _FakeOcr ocr;
    late _FakeSource source;

    VisionPipelineService build({
      List<bool> init = const <bool>[true],
      BarcodeScanner? scanner,
      MoneyRecognizer? money,
    }) {
      now = DateTime(2026, 12, 25, 10);
      yolo = _FakeYolo(init);
      ocr = _FakeOcr();
      source = _FakeSource();
      return VisionPipelineService(
        yoloService: yolo,
        ocrService: ocr,
        barcodeScanner: scanner,
        moneyRecognizer: money,
        aiRetryDelay: Duration.zero,
        clock: () => now,
      );
    }

    test('model yüklenemezse yeniden dener; olmazsa bildirir ve sonra tekrar denenebilir', () async {
      final ok = build(init: <bool>[false, true]);
      await ok.loadAiModels();
      expect((ok.isYoloReady, ok.aiLoadFailed, yolo.initCalls), (true, false, 2));
      await ok.loadAiModels();
      expect(yolo.initCalls, 2, reason: 'hazırken yeniden yüklenmez');

      final bad = build(init: <bool>[false, false, false, true]);
      final events = <bool>[];
      bad.aiReadyStream.listen(events.add);
      await bad.loadAiModels();
      expect((bad.isYoloReady, bad.aiLoadFailed), (false, true));
      await bad.loadAiModels();
      expect((bad.isYoloReady, bad.aiLoadFailed), (true, false));
      await Future<void>.delayed(Duration.zero);
      expect(events, <bool>[false, true]);
    });

    test('market modunda kareden barkod ve ambalaj yazısı ayrı akışlarla gelir', () async {
      final p = build(scanner: _FakeScanner());
      addTearDown(p.dispose);
      final codes = <String>[];
      final texts = <String>[];
      p.barcodeStream.listen((c) => codes.add(c.value));
      p.packagingStream.listen((t) => texts.add(t.fullText));
      await p.useFrameSource(source);
      ocr.text = 'Net 500 g';

      source.emit();
      await Future<void>.delayed(Duration.zero);
      expect(codes, isEmpty, reason: 'başka modda barkod aranmaz');

      p.setMode(AppMode.market);
      source.emit();
      await Future<void>.delayed(Duration.zero);
      expect(codes, <String>['8690504158912']);
      expect(texts, <String>['Net 500 g']);

      // Okuma sürerken moddan çıkılırsa sonucu artık kimse beklemiyor.
      source.emit();
      p.setMode(AppMode.freeWalk);
      await Future<void>.delayed(Duration.zero);
      expect(codes, hasLength(1));
      expect(texts, hasLength(1));
    });

    test('para motoru çalışırken yazı okuyucu boşuna çalışmaz; fişte çalışır', () async {
      final p = build(money: _FakeMoney());
      addTearDown(p.dispose);
      final texts = <String>[];
      p.ocrStream.listen((r) => texts.add(r.rawFullText));
      await p.useFrameSource(source);
      ocr.text = 'TOPLAM *125,50';
      p.setMode(AppMode.money);
      await p.modeSettled;

      source.emit();
      await Future<void>.delayed(Duration.zero);
      expect(texts, isEmpty);

      p.moneyScanning = false;
      source.emit();
      await Future<void>.delayed(Duration.zero);
      expect(texts, <String>['TOPLAM *125,50']);
    });

    test('eski karenin engeli ve metni "şu an görünen" sayılmaz', () async {
      final p = build();
      await p.useFrameSource(source);
      yolo.next = FrameAnalysisResult(
        detections: <DetectionResult>[_box('masa')],
        depthSummary: DepthZoneSummary.unavailable,
      );
      ocr.text = 'ÇIKIŞ';
      source.emit();
      await Future<void>.delayed(Duration.zero);
      expect(p.hasFreshScene, isTrue);
      expect(p.latestDetections, hasLength(1));
      expect(p.latestOcrRawText, 'ÇIKIŞ');

      now = now.add(const Duration(seconds: 4));
      expect(p.hasFreshScene, isFalse);
      expect(p.latestDetections, isEmpty);
      expect(p.latestDepthSummary, isNull);
      now = now.add(const Duration(seconds: 5));
      expect(p.latestOcrRawText, isEmpty);
    });

    group('aynı anda tek model', () {
      test('mod değişince eskisi bırakılır, yalnızca yenisi yüklenir', () async {
        final p = build();
        await p.loadAiModels();
        expect(p.loadedModel, YoloModel.walking);
        p.setMode(AppMode.lostItem);
        await p.modeSettled;
        expect(p.loadedModel, YoloModel.household);
        p.setMode(AppMode.market);
        await p.modeSettled;
        expect(p.loadedModel, isNull);
        expect(p.isYoloReady, isFalse);
        p.setMode(AppMode.freeWalk);
        await p.modeSettled;
        expect(yolo.loads, <String>['yolo11s:keep', 'yolo11n:keep', 'birak:gorus', 'yolo11s:keep']);
      });

      test('hızlı kaydırınca aradaki modların modeli yüklenmez', () async {
        final p = build();
        await p.loadAiModels();
        yolo.loads.clear();
        for (final m in <AppMode>[AppMode.lostItem, AppMode.money, AppMode.market, AppMode.freeWalk]) {
          p.setMode(m);
        }
        await p.modeSettled;
        expect(p.loadedModel, YoloModel.walking);
        expect(yolo.loads.where((l) => l.startsWith('yolo11n')), isEmpty);
      });

      test('ev eşyası modeli açılmazsa yürüyüş modeli kalır, engel uyarısı kesilmez', () async {
        final p = build(init: <bool>[true, false, false, false, true]);
        await p.loadAiModels();
        p.setMode(AppMode.lostItem);
        await p.modeSettled;
        expect(p.householdModelAvailable, isFalse);
        expect((p.loadedModel, p.isYoloReady, p.aiLoadFailed), (YoloModel.walking, true, false));
      });

      test('kutu yalnızca yürüyüş modelinde: aranınca model değişir', () async {
        final p = build();
        await p.loadAiModels();
        p.setMode(AppMode.lostItem);
        await p.modeSettled;
        p.useItemModel(YoloModel.walking);
        await p.loadAiModels();
        expect(p.loadedModel, YoloModel.walking);
      });

      test('"hazır" bildirimi her mod geçişinde yinelenmez', () async {
        final p = build();
        final events = <bool>[];
        p.aiReadyStream.listen(events.add);
        await p.loadAiModels();
        p.setMode(AppMode.lostItem);
        await p.modeSettled;
        p.setMode(AppMode.freeWalk);
        await p.modeSettled;
        await Future<void>.delayed(Duration.zero);
        expect(events, <bool>[true]);
      });
    });

    test('engel modeli çalışmayan modda karanlık yine ölçülür', () {
      VisionFrame frame(int luma) => VisionFrame.yuv420(
        width: 64, height: 64, rotation: 90, //
        planes: <FramePlane>[
          for (final n in <int>[4096, 1024, 1024])
            FramePlane(bytes: Uint8List(n)..fillRange(0, n, luma), bytesPerRow: 64),
        ],
      );
      expect(FrameLight.measure(frame(25))!.isDarkEnvironment, isTrue);
      expect(FrameLight.measure(frame(4))!.isLensLikelyBlocked, isTrue);
      expect(FrameLight.measure(frame(120))!.isDarkEnvironment, isFalse);
      expect(FrameLight.measure(VisionFrame.jpeg(bytes: Uint8List(9))), isNull);
    });

    test('para modunda soru gelince engel analizi son kareden yapılır', () async {
      final p = build();
      await p.loadAiModels();
      p.setMode(AppMode.money);
      await p.useFrameSource(source);
      source.emit();
      expect(p.hasFreshScene, isFalse);
      yolo.next = FrameAnalysisResult(
        detections: <DetectionResult>[_box('masa')],
        depthSummary: DepthZoneSummary.unavailable,
      );
      await p.captureFreshSnapshotForQuestion(needsText: false);
      expect(p.hasFreshScene, isTrue);
      expect(p.latestDetections.single.label, 'masa');
      expect(yolo.loads.last, 'birak:gorus', reason: 'model cevaptan sonra bellekte kalmaz');
    });
  });

  group('Yersiz "yol açık" iddiası', () {
    final engine = DecisionEngine();

    test('derinlik verisi yoksa açık yön söylenmez', () {
      final empty = DepthZoneSummary.fromMap(const <String, Object>{});
      expect(empty.isAvailable, isFalse);
      expect(empty.sideClearanceHint, isNull);
      final text = engine.buildDetailedSceneDescription(
        detections: const <DetectionResult>[],
        depthSummary: empty,
      );
      expect(text, isNot(contains('açık')));
    });

    test('önünde yakın engel sayılmışken "ön taraf açık" denmez', () {
      const open = DepthZoneSummary(
        leftProximity: 0,
        centerProximity: 0,
        rightProximity: 0,
        hasCloseLeft: false,
        hasCloseCenter: false,
        hasCloseRight: false,
      );
      expect(
        engine.buildDetailedSceneDescription(
          detections: const <DetectionResult>[],
          depthSummary: open,
        ),
        contains('Ön taraf açık görünüyor'),
      );
      expect(
        engine.buildDetailedSceneDescription(
          detections: <DetectionResult>[_box('masa')],
          depthSummary: open,
        ),
        allOf(contains('masa'), isNot(contains('Ön taraf açık'))),
      );
    });
  });

  group('Sensör ölçümü geldiğinde', () {
    final t0 = DateTime(2026, 12, 25, 10);

    test('aynı kare ikinci kare sayılıp hayalet tespit onaylanmaz', () {
      final engine = DecisionEngine();
      final ghost = <DetectionResult>[_box('masa', confidence: 0.35)];
      expect(engine.evaluate(detections: ghost, now: t0), isNull);
      expect(
        engine.evaluate(
          detections: ghost,
          now: t0.add(const Duration(milliseconds: 100)),
          isNewFrame: false,
        ),
        isNull,
      );
      expect(
        engine.evaluate(
          detections: ghost,
          now: t0.add(const Duration(milliseconds: 200)),
        )?.objectLabel,
        'masa',
      );
    });

    test('başka bir engelin geri alınması kırmızı ışık kaydını bozmaz', () {
      final engine = DecisionEngine();
      final light = <DetectionResult>[
        _box('trafik ışığı', trafficLightColor: 'red'),
      ];
      expect(engine.evaluate(detections: light, now: t0)?.shouldSpeak, isTrue);
      final table = engine.evaluate(
        detections: <DetectionResult>[_box('masa')],
        now: t0.add(const Duration(milliseconds: 300)),
      )!;
      engine.rollbackSpoken(table);
      expect(
        engine.evaluate(
          detections: light,
          now: t0.add(const Duration(milliseconds: 600)),
        )?.shouldSpeak,
        isFalse,
      );
    });
  });

  group('VoiceAssistantService', () {
    const channel = MethodChannel('flutter_tts');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('uzun cümle bitmeden kanal boş sayılmaz', () {
      final help = VoiceAssistantService.estimateSpeechDuration(
        VoiceCommandRouter.helpAnnouncement,
      );
      expect(help, greaterThan(const Duration(seconds: 40)));
      expect(
        VoiceAssistantService.estimateSpeechDuration('Dur'),
        const Duration(milliseconds: 1800),
      );
    });

    test('açılışta hazır olmayan TTS sonradan devreye girer', () async {
      var engineReady = false;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (!engineReady) throw PlatformException(code: 'not_bound');
        return 1;
      });
      final voice = VoiceAssistantService(ttsRetryInterval: Duration.zero);
      await voice.initialize();
      expect(await voice.speak('Merhaba'), SpeakOutcome.unavailable);
      engineReady = true;
      expect(await voice.speak('Merhaba'), SpeakOutcome.started);
      await voice.dispose();
    });
  });
}
