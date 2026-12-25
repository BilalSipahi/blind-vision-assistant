import 'dart:async';
import 'dart:io';

import 'package:blindvision/core/coordination/input_arbitration.dart';
import 'package:blindvision/core/coordination/mode_lifecycle_manager.dart';
import 'package:blindvision/core/engines/decision_engine.dart';
import 'package:blindvision/core/models/app_mode.dart';
import 'package:blindvision/core/models/detection_result.dart';
import 'package:blindvision/features/lost_item/data/analysis_item_detector.dart';
import 'package:blindvision/features/lost_item/domain/item_query_parser.dart';
import 'package:blindvision/services/audio/audio_coordinator.dart';
import 'package:blindvision/services/vision/yolo_service.dart';
import 'package:flutter_test/flutter_test.dart';

class _Pipeline implements ModePipeline {
  _Pipeline(this.name, this.log, {this.broken = false});
  final String name;
  final List<String> log;
  final bool broken;

  @override
  Future<void> onActivate() async {
    await Future<void>.delayed(const Duration(milliseconds: 1));
    log.add('+$name');
    if (broken) throw StateError('yüklenemedi');
  }

  @override
  Future<void> onDeactivate() async {
    await Future<void>.delayed(const Duration(milliseconds: 1));
    log.add('-$name');
  }
}

void main() {
  group('Tek aktif hat', () {
    late List<String> events;
    late Map<AppMode, ModePipeline> pipelines;
    late ModeLifecycleManager manager;

    setUp(() {
      events = <String>[];
      pipelines = <AppMode, ModePipeline>{
        for (final m in AppMode.values) m: _Pipeline(m.name, events, broken: m == AppMode.money),
      };
      manager = ModeLifecycleManager((m) => pipelines[m]!, current: AppMode.freeWalk, active: pipelines[AppMode.freeWalk]);
    });

    test('önce eski hat bırakılır; hiçbir an ikisi birden açık değildir', () async {
      await manager.switchTo(AppMode.lostItem);
      await manager.switchTo(AppMode.freeWalk);
      expect(events, <String>['-freeWalk', '+lostItem', '-lostItem', '+freeWalk']);
    });

    test('aynı moda geçiş hiçbir şey yapmaz, art arda geçişte son istek geçerlidir', () async {
      await manager.switchTo(AppMode.freeWalk);
      expect(events, isEmpty);
      unawaited(manager.switchTo(AppMode.lostItem));
      unawaited(manager.switchTo(AppMode.market));
      await manager.switchTo(AppMode.freeWalk);
      expect(manager.current, AppMode.freeWalk);
      expect(events, <String>['-freeWalk', '+freeWalk']);
    });

    test('yüklenemeyen hat sonraki geçişi kilitlemez', () async {
      await manager.switchTo(AppMode.money);
      await manager.switchTo(AppMode.market);
      expect(events.last, '+market');
      expect(manager.current, AppMode.market);
    });
  });

  group('Girdi haritası', () {
    InputAction on(InputGesture g, {bool sub = false}) => InputArbitration.resolve(g, hasSubFunctions: sub);

    test('yatay kaydırma, dokunma ve tuşlar hiçbir modda değişmez', () {
      for (final g in InputGesture.values) {
        if (g == InputGesture.swipeUp || g == InputGesture.swipeDown) continue;
        expect(on(g, sub: true), on(g), reason: g.name);
      }
      expect(on(InputGesture.swipeLeft), InputAction.nextMode);
      expect(on(InputGesture.swipeRight), InputAction.previousMode);
      expect(on(InputGesture.doubleTap), InputAction.modeSummary);
      expect(on(InputGesture.keyShort), InputAction.pushToTalk);
      expect(on(InputGesture.keyLong), InputAction.stopActive);
    });

    test('dikey kaydırma yalnızca alt işlevi olan modda alt işlev değiştirir', () {
      expect(on(InputGesture.swipeUp), InputAction.whereAmI);
      expect(on(InputGesture.swipeDown), InputAction.toggleMute);
      expect(on(InputGesture.swipeUp, sub: true), InputAction.nextSubFunction);
      expect(on(InputGesture.swipeDown, sub: true), InputAction.previousSubFunction);
    });
  });

  test('kritik sonuç cevabı keser ama acil engel uyarısını kesmez', () async {
    var speaking = false;
    final spoken = <String>[];
    final c = AudioCoordinator(
      onSpeak: (text, {required bool force}) async {
        if (speaking && !force) return SpeakOutcome.skippedBusy;
        speaking = true;
        spoken.add(text);
        return SpeakOutcome.started;
      },
      onStopSpeech: () async => speaking = false,
      isSpeechActive: () => speaking,
      onPlaySonar: (_) async {},
      onStopSonar: () async {},
    );
    addTearDown(c.dispose);
    await c.speak('uzun cevap', priority: AudioPriority.userInteraction);
    expect(await c.speak('elini uzat', priority: AudioPriority.criticalResult), isTrue);
    await c.speak('merdiven', priority: AudioPriority.criticalObstacle);
    expect(spoken.last, 'merdiven');
    expect(await c.speak('50 lira', priority: AudioPriority.criticalResult), isFalse);
    expect(spoken, <String>['uzun cevap', 'elini uzat', 'merdiven']);
  });

  group('Ev eşyası modeli (yolo11n, COCO)', () {
    final labels = File(YoloModel.household.labelPath).readAsLinesSync().where((l) => l.trim().isNotEmpty).toList();
    final engine = DecisionEngine();

    test('model ve etiket dosyaları pakette', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      for (final m in YoloModel.values) {
        expect(pubspec, contains(m.modelPath), reason: 'APK\'ya girmeli');
        expect(pubspec, contains(m.labelPath));
        expect(File(m.modelPath).lengthSync(), greaterThan(1000000), reason: m.modelPath);
        expect(File(m.labelPath).existsSync(), isTrue);
      }
      expect(labels, hasLength(80));
    });

    test('80 sınıfın her biri kendi Türkçe adıyla aranınca bulunur', () {
      final detector = AnalysisItemDetector(displayLabel: engine.getDisplayLabel, cocoModelLoaded: true);
      final missed = <String>[];
      for (final (i, label) in labels.indexed) {
        final query = ItemQueryParser.parse('$label nerede')?.query;
        final hits = query == null
            ? const <Object>[]
            : detector.match(query, <DetectionResult>[
                DetectionResult(label: label, confidence: .9, left: .3, top: .3, right: .6, bottom: .6),
              ]);
        if (hits.isEmpty) missed.add('$i:$label');
      }
      expect(missed, isEmpty);
    });
  });
}
