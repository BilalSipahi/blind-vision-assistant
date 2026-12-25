import 'dart:ui' show Rect;

import 'package:blindvision/core/engines/currency_parser.dart';
import 'package:blindvision/core/engines/decision_engine.dart';
import 'package:blindvision/core/engines/object_finder_engine.dart';
import 'package:blindvision/core/models/app_mode.dart';
import 'package:blindvision/core/models/depth_zone_summary.dart';
import 'package:blindvision/core/models/detection_result.dart';
import 'package:blindvision/core/models/obstacle_alert.dart';
import 'package:blindvision/core/models/scene_data.dart';
import 'package:blindvision/features/camera/camera_health_monitor.dart';
import 'package:blindvision/features/lost_item/application/lost_item_controller.dart';
import 'package:blindvision/features/lost_item/domain/item_detector.dart';
import 'package:blindvision/features/lost_item/domain/item_query_parser.dart';
import 'package:blindvision/features/lost_item/domain/lost_item_guidance.dart';
import 'package:blindvision/features/modes/app_mode_provider.dart';
import 'package:blindvision/features/modes/free_walk/free_walk_mode.dart';
import 'package:blindvision/features/modes/lost_item/lost_item_mode.dart';
import 'package:blindvision/features/modes/market/market_mode.dart';
import 'package:blindvision/features/modes/mode_controller.dart';
import 'package:blindvision/features/modes/mode_registry.dart';
import 'package:blindvision/features/modes/money/money_mode.dart';
import 'package:blindvision/services/audio/audio_coordinator.dart';
import 'package:blindvision/services/audio/haptic_service.dart';
import 'package:blindvision/services/vision/ocr_vision_service.dart';
import 'package:blindvision/services/vision/yolo_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:para_tanima/para_tanima.dart';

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

  final List<LostItemSnapshot> reports = <LostItemSnapshot>[];
  final List<(String, bool)> announcements = <(String, bool)>[];
  int clears = 0;

  @override
  void reportLostItem(LostItemSnapshot snapshot) => reports.add(snapshot);

  @override
  void announceLostItem(String text, {bool important = false}) => announcements.add((text, important));

  @override
  void clearLostItem() => clears++;
}

ItemQuery _query(String text) => ItemQueryParser.parse(text)!.query;

class _FakeScene implements SceneData {
  @override
  bool hasFreshScene = true;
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

  @override
  Future<void> triggerModeSwitch() async {}
}

class _Harness {
  _Harness() {
    audio = AudioCoordinator(
      onSpeak: (text, {required bool force}) async {
        if (speechBusy) return SpeakOutcome.skippedBusy;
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
  bool speechBusy = false;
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
    test('engel yoksa kutuları temizler ve bekleme sonrası tarama yazar', () {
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
      expect(h.host.statuses, <String>[FreeWalkMode.scanningText]);

      // Dinlerken durum metnine dokunulmaz.
      h.host.statuses.clear();
      h.host.isListening = true;
      mode.onFrameAnalysis(frame, t0.add(const Duration(seconds: 5)));
      expect(h.host.statuses, isEmpty);
    });

    test('mercek kapalı veya karanlıksa engel yokmuş gibi yazmaz', () {
      DepthZoneSummary light(double luma, double std) => DepthZoneSummary(
        leftProximity: 0,
        centerProximity: 0,
        rightProximity: 0,
        hasCloseLeft: false,
        hasCloseCenter: false,
        hasCloseRight: false,
        avgLuma: luma,
        lumaStd: std,
      );
      final h = _Harness();
      final t0 = DateTime(2026, 12, 22, 10);
      for (final (i, depth) in <DepthZoneSummary>[light(5, 1), light(25, 10)].indexed) {
        h.registry.freeWalk.onFrameAnalysis(
          FrameAnalysisResult(detections: const <DetectionResult>[], depthSummary: depth),
          t0.add(Duration(seconds: i)),
        );
      }
      expect(h.host.statuses.first, contains('Kamera önü kapalı'));
      expect(h.host.statuses.last, FreeWalkMode.darkText);
    });

    test('kamera analizi durmuşsa özet "engel görünmüyor" demez', () {
      final h = _Harness()..scene.hasFreshScene = false;
      final summary = h.registry.freeWalk.buildSummary();
      expect(summary, contains('göremiyor'));
      expect(summary, isNot(contains('engel görünmüyor')));
    });
  });

  group('Kayıp Eşya', () {
    test('arama başlatır, özetinde hedefi söyler ve çıkışta temizler', () {
      final h = _Harness();
      final mode = h.registry.lostItem;
      expect(mode.buildSummary(), startsWith('Kadrajda aranabilir eşya görmüyorum.'));

      expect(
        mode.beginSearch(_query('çantamı bul')),
        'Çanta arıyorum. Telefonu göğsünün önünde dik tut, yavaşça sağa sola çevir.',
      );
      expect(mode.activeTarget, 'çanta');
      expect(mode.search, isNotNull);
      expect(mode.buildSummary(), contains('Aradığın eşya: çanta'));
      expect(h.host.reports.last.status, SearchStatus.searching);

      mode.onExit();
      expect(mode.activeTarget, isNull);
      expect(mode.search, isNull);
      expect(h.host.clears, 1);
    });

    test('aranamayan eşyada açık mesaj: model yok ya da çevrimdışı', () {
      final h = _Harness();
      final mode = h.registry.lostItem;
      expect(mode.unavailableMessage(_query('çantamı bul')), isNull);
      expect(
        mode.unavailableMessage(_query('anahtarımı bul')),
        'Bu eşya çevrimdışı listede yok. Yerel sunucu veya akıllı tarama bağlantısı sağlandığında arayabilirim.',
      );
      expect(mode.unavailableMessage(_query('kumandayı bul')), contains('model henüz yüklenmedi'));
      mode.localDetector.cocoModelLoaded = true;
      expect(mode.unavailableMessage(_query('kumandayı bul')), isNull);
    });

    FrameAnalysisResult cupFrame(double size, {double x = 0.5}) => FrameAnalysisResult(
      detections: <DetectionResult>[
        DetectionResult(
          label: 'cup',
          confidence: 0.8,
          left: x - size / 2,
          right: x + size / 2,
          top: 0.5 - size / 2,
          bottom: 0.5 + size / 2,
        ),
      ],
      depthSummary: _clearDepth,
    );

    Future<void> feed(LostItemMode mode, FrameAnalysisResult f, DateTime t) async {
      mode.onFrameAnalysis(f, t);
      await mode.settled;
    }

    test('bardak 3 karede görülünce yön söylenir, titreşir; yakında "elini uzat" der', () async {
      final h = _Harness();
      final mode = h.registry.lostItem;
      final t0 = DateTime(2026, 12, 22, 10);
      mode.beginSearch(_query('bardağımı bul'), now: t0);

      await feed(mode, cupFrame(0.2), t0);
      await feed(mode, cupFrame(0.2), t0.add(const Duration(milliseconds: 100)));
      expect(h.host.announcements, isEmpty, reason: 'tek-iki karede karar verilmez');
      await feed(mode, cupFrame(0.2), t0.add(const Duration(milliseconds: 200)));
      expect(h.host.announcements.single.$1, 'Bardak görüldü. Tam önünde, yaklaşık 1 metre.');
      expect(h.host.statuses.last, startsWith('Bardak görüldü.'));
      expect(h.haptics.searchPulses, 1);
      expect(h.host.reports.last.status, SearchStatus.seen);
      expect(h.host.reports.last.layer, DetectorLayer.onDevice);
      expect(h.host.reports.last.distanceMeters, closeTo(0.95, 0.01));

      await feed(mode, cupFrame(0.7), t0.add(const Duration(milliseconds: 300)));
      expect(h.host.announcements.last, ('Bardak tam önünde, bir kol boyu mesafede. Elini uzat.', true));
      expect(h.host.reports.last.status, SearchStatus.found);
      expect(mode.search, isNull);
      expect(mode.lastQuery?.target, 'bardak', reason: '"aramaya devam" için saklanır');
    });

    test('sessizdeyken titremez ama durumu yazar', () async {
      final h = _Harness();
      final mode = h.registry.lostItem;
      final t0 = DateTime(2026, 12, 22, 10);
      mode.beginSearch(_query('bardağımı bul'), now: t0);
      h.host.isMuted = true;
      for (var i = 0; i < 3; i++) {
        await feed(mode, cupFrame(0.2), t0.add(Duration(milliseconds: 100 * i)));
      }
      expect(h.haptics.searchPulses, 0, reason: 'sessizde titreşim yok');
      expect(h.host.statuses.last, startsWith('Bardak görüldü.'));
      mode.onExit();
    });

    test('tekrar et güncel durumu söyler; aramayı durdur temizler', () async {
      final h = _Harness();
      final mode = h.registry.lostItem;
      final t0 = DateTime(2026, 12, 22, 10);
      expect(mode.cancelSearch(), isFalse);
      expect(mode.repeat(t0), isNull);
      mode.beginSearch(_query('şişemi bul'), now: t0);
      expect(mode.repeat(t0), 'Şişe arıyorum, henüz görmedim. Telefonu yavaşça sağa sola çevir.');
      expect(mode.cancelSearch(), isTrue);
      expect(mode.search, isNull);
      expect(h.host.reports.last.status, SearchStatus.cancelled);
    });

    test('30 sn görülmezse vazgeçer', () async {
      final h = _Harness();
      final mode = h.registry.lostItem;
      final t0 = DateTime(2026, 12, 22, 10);
      mode.beginSearch(_query('şişemi bul'), now: t0);
      mode.tick(t0.add(const Duration(seconds: 30)));
      expect(h.host.announcements.single.$1, 'Şişe görünmedi. Başka bir yerde deneyelim.');
      expect(h.host.reports.last.status, SearchStatus.notFound);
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

    DetectionResult note(String label, double conf) =>
        DetectionResult.fromCenter(label: label, confidence: conf, cx: 0.5, cy: 0.5, w: 0.4, h: 0.25);

    test('emin olunmayan banknotta tutar hiçbir yoldan çıkmaz (ses, ekran, özet, OCR)', () async {
      final h = _Harness();
      final money = h.registry.money;
      final t0 = DateTime(2026, 12, 25, 10);
      for (var i = 0; i < 4; i++) {
        money.onCurrencyDetections([note('banknote_50', 0.80)], t0.add(Duration(milliseconds: 300 * i)));
      }
      money.onOcrResult(
        const OcrScanResult(rawFullText: '50 TL', currencyText: '50 Türk Lirası'),
        t0.add(const Duration(seconds: 2)),
      );
      await _flush();
      expect(h.spoken, isEmpty);
      expect(h.host.statuses.join(' '), isNot(contains('50')));
      expect(money.buildSummary(), 'Banknotu net göremiyorum. Düz tutup kameraya yaklaştır.');
    });

    test('özet, tek karede görülen banknotu doğrulanmış saymaz', () async {
      final h = _Harness();
      final money = h.registry.money;
      final t0 = DateTime(2026, 12, 25, 10);
      money.onCurrencyDetections([note('banknote_50', 0.95)], t0);
      expect(money.buildSummary(), CurrencyEvaluation.verifyingText);
      expect(money.buildSummary(), CurrencyEvaluation.verifyingText);
      money.onCurrencyDetections([note('banknote_50', 0.95)], t0.add(const Duration(milliseconds: 300)));
      expect(money.buildSummary(), '50 Türk Lirası banknot.');
      await _flush();
      expect(h.spoken, <String>['50 Türk Lirası banknot.']);
      money.onExit();
      expect(money.buildSummary(), startsWith('Kamera önünde henüz'));
    });

    MoneyResult reading(List<MoneyItem> items) => MoneyResult(
          items: items,
          brightness: 120,
          sharpness: 30,
          elapsed: const Duration(milliseconds: 1500),
        );
    const note100 = MoneyItem(code: '100TL', isCoin: false, box: Rect.fromLTRB(0.1, 0.2, 0.6, 0.5), confidence: 0.93);
    const coin1 = MoneyItem(code: '1TL', isCoin: true, box: Rect.fromLTRB(0.7, 0.6, 0.8, 0.7), confidence: 0.88);
    const note50 = MoneyItem(code: '50TL', isCoin: false, box: Rect.fromLTRB(0.2, 0.2, 0.7, 0.5), confidence: 0.9);

    test('para_tanima: madeni para dahil toplam iki karede doğrulanıp bir kez söylenir', () async {
      final h = _Harness();
      final money = h.registry.money;
      final t0 = DateTime(2026, 12, 25, 10);
      money.onMoneyResult(reading(const [note100, coin1]), t0);
      await _flush();
      expect(h.spoken, isEmpty);
      expect(h.host.statuses.last, MoneyMode.verifyingText);
      expect(h.host.detections!.map((d) => d.label), <String>['banknote_100', 'coin_100']);

      money.onMoneyResult(reading(const [note100, coin1]), t0.add(const Duration(seconds: 2)));
      money.onMoneyResult(reading(const [note100, coin1]), t0.add(const Duration(seconds: 4)));
      await _flush();
      const total = 'Toplam 101 lira. 1 adet 100 lira, 1 adet madeni 1 lira.';
      expect(h.spoken, <String>[total]);
      expect(money.buildSummary(), total);
    });

    test('ses kanalı meşgulken gelen toplam kaybolmaz, sonraki karede söylenir', () async {
      final h = _Harness()..speechBusy = true;
      final money = h.registry.money;
      final t0 = DateTime(2026, 12, 25, 10);
      money.onMoneyResult(reading(const [note50]), t0);
      money.onMoneyResult(reading(const [note50]), t0.add(const Duration(seconds: 2)));
      await _flush();
      expect(h.spoken, isEmpty);
      h.speechBusy = false;
      money.onMoneyResult(reading(const [note50]), t0.add(const Duration(seconds: 4)));
      await _flush();
      money.onMoneyResult(reading(const [note50]), t0.add(const Duration(seconds: 6)));
      await _flush();
      expect(h.spoken, <String>['Toplam 50 lira. 1 adet 50 lira.']);
    });

    test('para kaldırılınca eski tutar özette ve yeni parada görünmez', () async {
      final h = _Harness();
      final money = h.registry.money;
      final t0 = DateTime(2026, 12, 25, 10);
      money.onMoneyResult(reading(const [note50]), t0);
      money.onMoneyResult(reading(const [note50]), t0.add(const Duration(seconds: 2)));
      expect(money.buildSummary(), contains('50 lira'));
      money.onMoneyResult(reading(const []), t0.add(const Duration(seconds: 4)));
      money.onMoneyResult(reading(const []), t0.add(const Duration(seconds: 6)));
      expect(money.buildSummary(), startsWith('Kamera önünde henüz'));
      expect(money.describeTotal(), startsWith('Kamera önünde henüz'));
      money.onMoneyResult(reading(const [note100]), t0.add(const Duration(seconds: 8)));
      expect(h.host.statuses.last, MoneyMode.verifyingText);
    });

    test('para_tanima çalışınca OCR doğrulanmamış tutar söylemez', () async {
      final h = _Harness();
      final money = h.registry.money;
      final t0 = DateTime(2026, 12, 25, 10);
      money.onMoneyResult(reading(const []), t0);
      money.onOcrResult(
        const OcrScanResult(rawFullText: '20 TL', currencyText: '20 Türk lirası'),
        t0.add(const Duration(seconds: 5)),
      );
      await _flush();
      expect(h.spoken, isEmpty);
    });

    test('tek tek sayma: ekle, ara toplam, geri al, bitir', () async {
      final h = _Harness();
      final money = h.registry.money;
      final t0 = DateTime(2026, 12, 25, 10);
      expect(money.undoLast(), startsWith('Tek tek sayma açık değil'));
      expect(money.startCounting(), startsWith('Tek tek sayma açık'));
      money.onMoneyResult(reading(const [note50]), t0);
      money.onMoneyResult(reading(const [note50]), t0.add(const Duration(seconds: 2)));
      await _flush();
      expect(h.spoken.last, '50 lira eklendi. Toplam 50 lira. Parayı kaldırın.');
      expect(money.describeTotal(), 'Şu ana kadar toplam 50 lira. 1 adet 50 lira.');
      expect(money.buildSummary(), money.describeTotal());
      expect(money.undoLast(), '50 lira çıkarıldı. Toplam 0 lira.');
      expect(money.finishCounting(), 'Hiç para sayılmadı.');
      expect(money.resetCounting(), 'Sayma sıfırlandı.');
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

    test('aynı etiketi sürekli okumaz; yeni etiketi hemen, eskisini 12 sn sonra okur', () async {
      final h = _Harness();
      final t0 = DateTime(2026, 12, 25, 10);
      Future<void> see(String text, int seconds) async {
        h.registry.market.onOcrResult(
          OcrScanResult(rawFullText: text, centralCleanText: text),
          t0.add(Duration(seconds: seconds)),
        );
        await Future<void>.delayed(Duration.zero);
      }

      h.speechBusy = true;
      await see('Pınar tam yağlı süt', 0);
      expect(h.spoken, isEmpty);
      h.speechBusy = false; // kanal boşalınca aynı etiket kaybolmadan okunur
      await see('Pınar tam yağlı süt', 1);
      await see('Pınar tam yağlı süt', 2);
      await see('Pınar tam yağlı sut 1', 3); // OCR titremesi
      expect(h.spoken, <String>['Pınar tam yağlı süt']);
      await see('Ülker çikolatalı gofret', 4);
      expect(h.spoken.last, 'Ülker çikolatalı gofret');
      await see('Ülker çikolatalı gofret', 17);
      expect(h.spoken, hasLength(3));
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

  test('lastOpenMode sıradaki değil, gerçekten son açık olan moddur', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final modes = container.read(appModeProvider.notifier);
    expect(modes.lastOpenMode, isNull);

    modes.select(AppMode.market);
    expect(modes.lastOpenMode, AppMode.freeWalk);
    modes.select(AppMode.lostItem);
    expect(modes.lastOpenMode, AppMode.market);
    // Aynı modu yeniden seçmek geçmişi değiştirmez.
    modes.select(AppMode.lostItem);
    expect(modes.lastOpenMode, AppMode.market);

    // "Önceki mod" iki kez: iki mod arasında gidip gelir.
    modes.select(modes.lastOpenMode!);
    expect(container.read(appModeProvider), AppMode.market);
    expect(modes.lastOpenMode, AppMode.lostItem);
  });
}
