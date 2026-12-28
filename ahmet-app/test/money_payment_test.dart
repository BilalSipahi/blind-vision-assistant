import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:blindvision/core/engines/currency_parser.dart';
import 'package:blindvision/core/engines/decision_engine.dart';
import 'package:blindvision/core/engines/object_finder_engine.dart';
import 'package:blindvision/core/models/money.dart';
import 'package:blindvision/core/models/scene_data.dart';
import 'package:blindvision/features/market/domain/packaging_text.dart';
import 'package:blindvision/features/modes/mode_controller.dart';
import 'package:blindvision/features/modes/money/money_mode.dart';
import 'package:blindvision/features/money/data/money_recognizer.dart';
import 'package:blindvision/features/money/data/recognizer_banknote_detector.dart';
import 'package:blindvision/features/money/domain/banknote_decision.dart';
import 'package:blindvision/features/money/domain/change_question.dart';
import 'package:blindvision/features/money/domain/denomination.dart';
import 'package:blindvision/features/money/domain/money_tally.dart';
import 'package:blindvision/features/money/domain/receipt_text_reader.dart';
import 'package:blindvision/features/money/evaluation/money_eval_controller.dart';
import 'package:blindvision/services/audio/audio_coordinator.dart';
import 'package:blindvision/services/audio/haptic_service.dart';
import 'package:blindvision/services/vision/frame_source.dart';
import 'package:blindvision/services/vision/ocr_vision_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:para_tanima/para_tanima.dart';

PackagingText _receipt(List<(String, double, double)> lines) => PackagingText(
      lines: <PackagingLine>[
        for (final (text, left, top) in lines)
          PackagingLine(text, left: left, right: left + .3, top: top, bottom: top + .04),
      ],
    );

class _Host implements ModeHost {
  @override
  bool get isMuted => false;
  @override
  bool get isDropBeaconActive => false;
  @override
  bool get isListening => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Scene implements SceneData {
  @override
  String get latestOcrRawText => '';
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Haptics extends HapticService {
  @override
  Future<void> triggerModeSwitch() async {}
}

class _Recognizer implements MoneyRecognizer {
  _Recognizer(this.items);
  final List<MoneyItem> items;
  bool open = false;
  @override
  bool get isReady => open;
  @override
  bool get isBusy => false;
  @override
  Future<bool> start() async => open = true;
  @override
  Future<MoneyResult?> read(VisionFrame frame) async =>
      MoneyResult(items: items, brightness: 120, sharpness: 30, elapsed: Duration.zero);
  @override
  Future<void> close() async => open = false;
}

MoneyItem _note(String code, {double confidence = .7}) =>
    MoneyItem(code: code, isCoin: false, box: const Rect.fromLTRB(.2, .2, .8, .6), confidence: confidence);
MoneyItem _coin(String code) =>
    MoneyItem(code: code, isCoin: true, box: const Rect.fromLTRB(.1, .7, .2, .8), confidence: .9);

void main() {
  group('Fiş ve POS', () {
    test('toplam satırındaki tutar okunur, ara toplam ve KDV karışmaz', () {
      final r = ReceiptTextReader.parse(_receipt(<(String, double, double)>[
        ('EKMEK *15,00', .1, .1),
        ('ARA TOPLAM *110,00', .1, .2),
        ('TOPKDV *10,00', .1, .3),
        ('TOPLAM', .1, .4),
        ('*125,50', .6, .4),
        ('NAKİT *200,00', .1, .5),
        ('PARA ÜSTÜ *74,50', .1, .6),
      ]));
      expect(r.total, const Money(12550));
    });

    test('POS ekranı ve binlik ayraç', () {
      expect(ReceiptTextReader.parse(_receipt(<(String, double, double)>[('TUTAR: 1.249,90 TL', .1, .1)])).total, const Money(124990));
      expect(
        ReceiptTextReader.parse(_receipt(<(String, double, double)>[
          ('TOPLAM 90,00', .1, .1),
          ('GENEL TOPLAM 85,00', .1, .2),
        ])).total,
        const Money(8500),
      );
    });

    test('kuruşu okunmayan, etiketsiz ya da çelişen tutar söylenmez', () {
      ReceiptProblem? problem(List<(String, double, double)> l) => ReceiptTextReader.parse(_receipt(l)).problem;
      expect(problem(<(String, double, double)>[('TOPLAM 125', .1, .1)]), ReceiptProblem.noTotal);
      expect(problem(<(String, double, double)>[('125,50', .1, .1)]), ReceiptProblem.noTotal);
      expect(problem(<(String, double, double)>[('TOPLAM 12,50', .1, .1), ('TOPLAM 72,50', .1, .3)]), ReceiptProblem.ambiguous);
      expect(
        ReceiptTextReader.parse(const PackagingText(lines: <PackagingLine>[PackagingLine('TOPLAM 12,50', confidence: .3)])).problem,
        ReceiptProblem.noTotal,
      );
    });
  });

  test('para üstü sorusu', () {
    String? answer(String s) => ChangeQuestion.parse(s)?.answer;
    expect(answer('100 verdim, tutar 65, para üstü kaç?'), startsWith('Para üstü 35 lira olmalı.'));
    expect(answer('Tutar 130 lira, 200 lira verdim'), startsWith('Para üstü 70 lira olmalı.'));
    expect(answer('50 lira verdim hesap 42,50'), startsWith('Para üstü 7 lira 50 kuruş olmalı.'));
    expect(answer('50 verdim, 42 lira 5 kuruş tuttu'), startsWith('Para üstü 7 lira 95 kuruş olmalı.'));
    expect(answer('100 verdim tutar 100'), 'Para üstü yok, tam verdiniz.');
    expect(answer('50 verdim tutar 65'), 'Verdiğiniz para 15 lira eksik.');
    expect(answer('100 verdim'), isNull);
    expect(ChangeQuestion.asks('ilacımı verdim'), isFalse);
  });

  group('Para modu', () {
    late List<String> spoken;
    late List<bool> scanning;
    late MoneyMode money;
    late _Host host;
    final t0 = DateTime(2026, 12, 26, 12);

    setUp(() {
      spoken = <String>[];
      scanning = <bool>[];
      host = _Host();
      final decision = DecisionEngine();
      money = MoneyMode(
        ModeServices(
          decisionEngine: decision,
          currencyEngine: CurrencyVisionEngine(),
          objectFinder: ObjectFinderEngine(decisionEngine: decision),
          audio: AudioCoordinator(
            onSpeak: (text, {required bool force}) async {
              spoken.add(text);
              return SpeakOutcome.started;
            },
            onStopSpeech: () async {},
            isSpeechActive: () => false,
            onPlaySonar: (_) async {},
            onStopSonar: () async {},
          ),
          haptics: _Haptics(),
          scene: _Scene(),
          latestSensorReading: () => null,
          currentAddress: () => null,
          setMoneyScanning: scanning.add,
        ),
        host,
      );
    });

    Future<void> see(List<MoneyItem> items, {int frames = 3, double brightness = 120, double sharpness = 30}) async {
      for (var i = 0; i < frames; i++) {
        money.onMoneyResult(
          MoneyResult(items: items, brightness: brightness, sharpness: sharpness, elapsed: Duration.zero),
          t0,
        );
        await Future<void>.delayed(Duration.zero);
      }
    }

    test('karanlık ya da bulanık karedeki tutar söylenmez, ne yapılacağı söylenir', () async {
      await see(<MoneyItem>[_note('50TL')], frames: 5, brightness: 30);
      expect(spoken.single, contains('ortam karanlık'));
      await see(<MoneyItem>[_note('50TL')]);
      expect(spoken.last, 'Toplam 50 lira. 1 adet 50 lira.');
    });

    test('sayarken araya giren bulanık kareler aynı banknotu iki kez saydırmaz', () async {
      money.startCounting();
      await see(<MoneyItem>[_note('20TL')]);
      await see(<MoneyItem>[_note('20TL')], frames: 8, sharpness: 1);
      await see(<MoneyItem>[_note('20TL')]);
      expect(money.session.sumKurus, 2000);
    });

    test('madeni para varsayılan olarak sayılır; kapatılınca sayılmaz ve bu söylenir', () async {
      await see(<MoneyItem>[_note('50TL'), _coin('5TL')], frames: 5);
      expect(spoken.last, startsWith('Toplam 55 lira.'));
      money.onExit();
      money.flags = const MoneyFeatureFlags();
      await see(<MoneyItem>[_note('50TL'), _coin('5TL')]);
      expect(spoken, contains(MoneyMode.coinNotice));
      expect(spoken.last, 'Toplam 50 lira. 1 adet 50 lira.');
    });

    test('panel: kameradaki toplam, tek tek sayma, geri alma ve biten sayma', () async {
      MoneyTally t() => money.tally.value;
      await see(<MoneyItem>[_note('100TL')], frames: 1);
      expect((t().phase, t().kurus), (TallyPhase.reading, 10000), reason: 'ilk karede görünür');
      expect(spoken, isEmpty, reason: 'doğrulanmadan söylenmez');
      await see(<MoneyItem>[_note('100TL'), _note('50TL')], frames: 5);
      expect((t().phase, t().kurus, t().pieces), (TallyPhase.visible, 15000, 2));
      await see(<MoneyItem>[_note('100TL')], frames: 1);
      expect((t().phase, t().kurus), (TallyPhase.visible, 15000), reason: 'tek karede kaçan para toplamı düşürmez');
      await see(<MoneyItem>[_note('100TL'), _note('50TL'), _note('20TL')], frames: 1);
      expect((t().phase, t().kurus), (TallyPhase.reading, 17000));
      await see(const <MoneyItem>[], frames: 6);
      expect(t().isEmpty, isTrue, reason: 'para kaldırıldı');

      money.startCounting();
      expect((t().phase, t().kurus), (TallyPhase.counting, 0));
      await see(<MoneyItem>[_note('100TL')]);
      await see(const <MoneyItem>[], frames: 4);
      await see(<MoneyItem>[_note('50TL')]);
      expect((t().kurus, t().pieces), (15000, 2));
      expect(spoken.last, startsWith('50 lira eklendi. Toplam 150 lira.'));
      money.undoLast();
      expect((t().kurus, t().pieces), (10000, 1));

      money.finishCounting();
      expect((t().phase, t().kurus), (TallyPhase.finished, 10000));
      await see(const <MoneyItem>[], frames: 4);
      expect(t().phase, TallyPhase.finished, reason: 'sonuç yeni paraya kadar kalır');
      await see(<MoneyItem>[_note('20TL')], frames: 5);
      expect((t().phase, t().kurus), (TallyPhase.visible, 2000));
      money.onExit();
      expect(t().isEmpty, isTrue);
    });

    test('para üstü sayılınca beklenenle karşılaştırılır', () async {
      expect(money.answerChange('200 verdim tutar 130'), startsWith('Para üstü 70 lira olmalı.'));
      money.startCounting();
      await see(<MoneyItem>[_note('50TL')]);
      await see(const <MoneyItem>[], frames: 6);
      await see(<MoneyItem>[_note('10TL')]);
      expect(money.finishCounting(), endsWith('Dikkat, 10 lira eksik.'));
      money.startCounting();
      await see(<MoneyItem>[_note('50TL')]);
      expect(money.finishCounting(), isNot(contains('eksik')), reason: 'eski soru yeni sayıma karışmaz');
    });

    test('alt işlevler: sayma ve fiş; fişte para motoru durur, toplam iki okumada söylenir', () async {
      expect(money.subFunctionIndex, 0);
      await money.selectSubFunction(1);
      expect((money.subFunctionIndex, money.session.isCounting), (1, true));
      await money.selectSubFunction(2);
      expect((money.subFunctionIndex, money.session.isCounting, scanning.last), (2, false, false));
      const page = OcrScanResult(rawFullText: '', lines: <OcrLine>[OcrLine('TOPLAM *125,50')]);
      money.onOcrResult(page, t0);
      await Future<void>.delayed(Duration.zero);
      expect(spoken, isEmpty);
      money.onOcrResult(page, t0.add(const Duration(seconds: 1)));
      await Future<void>.delayed(Duration.zero);
      expect(spoken, <String>['Toplam tutar 125 lira 50 kuruş yazıyor.']);
      expect(money.buildSummary(), spoken.single);
      expect(money.stopActive(), 'Fiş okuma kapandı.');
      expect((money.subFunctionIndex, scanning.last), (0, true));
    });
  });

  test('ölçüm canlı motoru kullanır ve bitince bellekten atar', () async {
    final engine = _Recognizer(<MoneyItem>[_note('50TL', confidence: .66)]);
    final detector = RecognizerBanknoteDetector(engine);
    final detections = await detector.detectJpeg(Uint8List(0));
    final decision = liveEngineDecider.decide(detections);
    expect((decision.outcome, decision.denomination), (DecisionOutcome.accepted, Denomination.tl50));
    await detector.close();
    expect(engine.open, isFalse);
  });
}
