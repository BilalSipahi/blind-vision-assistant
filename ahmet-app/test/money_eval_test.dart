import 'dart:io';
import 'dart:typed_data';

import 'package:blindvision/core/engines/voice_command_router.dart';
import 'package:blindvision/core/models/detection_result.dart';
import 'package:blindvision/features/money/data/banknote_detector.dart';
import 'package:blindvision/features/money/domain/banknote_decision.dart';
import 'package:blindvision/features/money/domain/denomination.dart';
import 'package:blindvision/features/money/evaluation/money_eval.dart';
import 'package:blindvision/features/money/evaluation/money_eval_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

DetectionResult _d(String label, double conf, {double l = 0.2, double t = 0.3, double r = 0.8, double b = 0.6}) =>
    DetectionResult(label: label, confidence: conf, left: l, top: t, right: r, bottom: b);

/// Dosya adına göre sabit yanıt veren sahte hat.
class _FakeDetector implements BanknoteDetector {
  _FakeDetector(this.byWidth);

  /// Fotoğraf genişliği → yanıt (dosyaları farklı genişlikte üretiyoruz).
  final Map<int, List<DetectionResult>> byWidth;
  int calls = 0;

  @override
  Future<void> close() async {}

  @override
  Future<List<DetectionResult>> detectJpeg(Uint8List jpegBytes) async {
    calls++;
    final w = img.decodeJpg(jpegBytes)!.width;
    final r = byWidth[w];
    if (r == null) throw StateError('kanal hatası');
    return r;
  }
}

void main() {
  group('Denomination', () {
    test('etiketler model sırasıyla, kodlar ve tehlikeli eşler', () {
      final labels = File('assets/models/labels_tr_currency.txt')
          .readAsLinesSync()
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .toList();
      expect(labels, [for (final d in Denomination.values) d.label]);
      expect(Denomination.fromLabel(' Banknote_50 '), Denomination.tl50);
      expect(Denomination.fromCode('005'), Denomination.tl5);
      expect(Denomination.fromCode('200tl'), Denomination.tl200);
      expect(Denomination.fromCode('7'), isNull);
      expect(Denomination.tl20.partner, Denomination.tl200);
      expect(Denomination.tl100.code, '100');
      expect(Denomination.coin1tl.isBanknote, isFalse);
    });
  });

  group('BanknoteDecider', () {
    const decider = BanknoteDecider();

    test('tek banknot ≥0,85 kabul; altı söylenmez', () {
      final ok = decider.decide([_d('banknote_50', 0.91)]);
      expect(ok.outcome, DecisionOutcome.accepted);
      expect(ok.denomination, Denomination.tl50);
      final low = decider.decide([_d('banknote_50', 0.80)]);
      expect(low.outcome, DecisionOutcome.lowConfidence);
      expect(low.denomination, isNull);
      expect(low.best!.denomination, Denomination.tl50);
      expect(decider.decide([_d('banknote_50', 0.3)]).outcome, DecisionOutcome.lowConfidence);
      expect(decider.decide(const []).outcome, DecisionOutcome.none);
    });

    test('ayrı iki banknot çoklu; aynı yerde iki kupür çelişki', () {
      final multi = decider.decide([
        _d('banknote_100', 0.95, l: 0.0, r: 0.45),
        _d('banknote_50', 0.70, l: 0.55, r: 1.0),
      ]);
      expect(multi.outcome, DecisionOutcome.multiple);
      final clash = decider.decide([_d('banknote_20', 0.92), _d('banknote_200', 0.60, l: 0.25)]);
      expect(clash.outcome, DecisionOutcome.conflicting);
      // Zayıf ikinci aday (< 0,5) çokluk sayılmaz.
      expect(decider.decide([_d('banknote_100', 0.95, l: 0, r: 0.4), _d('banknote_5', 0.3, l: 0.6, r: 1)]).outcome,
          DecisionOutcome.accepted);
    });

    test('madeni paralar bayrak kapalıyken yok sayılır', () {
      expect(decider.decide([_d('coin_100', 0.97)]).outcome, DecisionOutcome.none);
      expect(decider.decide([_d('coin_100', 0.97), _d('banknote_10', 0.9, l: 0.5)]).outcome, DecisionOutcome.accepted);
      const withCoins = BanknoteDecider(flags: MoneyFeatureFlags(coinsEnabled: true));
      expect(withCoins.decide([_d('coin_100', 0.97)]).denomination, Denomination.coin1tl);
    });
  });

  group('EvalSample', () {
    test('yol ve dosya adından etiket', () {
      final s = EvalSample.fromRelativePath('x', '/iyi/050/arka_katli_los_03.jpg')!;
      expect(s.set, EvalSet.good);
      expect(s.truth, Denomination.tl50);
      expect([s.face, s.condition, s.light], ['arka', 'katli', 'los']);
      final bad = EvalSample.fromRelativePath('x', r'\kotu\200\kismi_07.JPG')!;
      expect([bad.set, bad.truth, bad.issue], [EvalSet.bad, Denomination.tl200, 'kismi']);
      expect(EvalSample.fromRelativePath('x', 'negatif/fis_02.jpg')!.truth, isNull);
      expect(EvalSample.fromRelativePath('x', 'iyi/7/on_duz_aydinlik_1.jpg'), isNull);
      expect(EvalSample.fromRelativePath('x', 'baska/a.jpg'), isNull);
      expect(EvalSample.fromRelativePath('x', 'iyi/on_duz.jpg'), isNull);
    });
  });

  group('MoneyEvalRunner', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('money_eval'));
    tearDown(() => dir.deleteSync(recursive: true));

    void put(String rel, int width) {
      final f = File('${dir.path}/para_test/$rel')..createSync(recursive: true);
      f.writeAsBytesSync(img.encodeJpg(img.Image(width: width, height: 20)));
    }

    test('tarar, çalıştırır, CSV ve özet üretir; hata "yok" sayılmaz', () async {
      put('iyi/50/on_duz_aydinlik_01.jpg', 30);
      put('iyi/5/arka_katli_los_01.jpg', 31);
      put('iyi/20/on_buruk_los_01.jpg', 32);
      put('kotu/100/bulanik_01.jpg', 33);
      put('negatif/fis_01.jpg', 34);
      put('coklu/iki_01.jpg', 35);
      put('negatif/kart_01.jpg', 36); // dedektör hata verir
      put('iyi/7/on_duz_aydinlik_01.jpg', 30); // kurala uymuyor
      File('${dir.path}/para_test/not.txt').writeAsStringSync('x');

      final det = _FakeDetector({
        30: [_d('banknote_50', 0.93)],
        31: [_d('banknote_50', 0.90)], // 5 → 50: tehlikeli
        32: [_d('banknote_20', 0.70)],
        33: [_d('banknote_100', 0.60)],
        34: const [],
        35: [_d('banknote_100', 0.9, l: 0, r: 0.4), _d('banknote_50', 0.9, l: 0.6, r: 1)],
      });
      final skipped = <String>[];
      final samples = await MoneyEvalRunner.scan(Directory('${dir.path}/para_test'), skipped: skipped);
      expect(samples, hasLength(7));
      expect(skipped, hasLength(1));

      final runner = MoneyEvalRunner(detector: det, prepare: (b, _) async => b);
      final progress = <int>[];
      final preds = await runner.run(samples, onProgress: (d, _) => progress.add(d));
      expect(progress.last, 7);
      final byFile = {for (final p in preds) p.sample.relativePath: p};
      expect(byFile['iyi/50/on_duz_aydinlik_01.jpg']!.correct, isTrue);
      expect(byFile['iyi/5/arka_katli_los_01.jpg']!.wrongAnnouncement, isTrue);
      expect(byFile['iyi/20/on_buruk_los_01.jpg']!.outcome, 'dusuk_guven');
      expect(byFile['coklu/iki_01.jpg']!.outcome, 'coklu');
      expect(byFile['negatif/kart_01.jpg']!.outcome, 'hata');

      final sum = EvalSummary(preds);
      expect(sum.goodTotal, 3);
      expect(sum.goodCorrect, 1);
      expect(sum.wrongAnnouncements, 1);
      expect(sum.dangerous, 1);
      expect(sum.rejectTotal, 4);
      expect(sum.rejected, 3);
      expect(sum.errors, 1);
      expect(sum.spoken, contains('3 fotoğrafta 1 doğru'));
      expect(sum.spoken, contains('1 tanesi tehlikeli karışma'));

      final csv = MoneyEvalRunner.toCsv(preds).split('\n');
      expect(csv.first, startsWith('\uFEFFdosya,set,gercek,yuz,durum,isik,sorun,karar,tahmin,guven'));
      expect(csv.any((l) => l.startsWith('iyi/5/arka_katli_los_01.jpg,iyi,5,arka,katli,los,,kabul,50,0.900,1,banknote_50:0.90')), isTrue);
    });

    test('hiç kutu çıkmazsa model yüklenmemiş olabilir uyarısı', () async {
      for (var i = 0; i < 5; i++) {
        put('iyi/10/on_duz_aydinlik_0$i.jpg', 30);
      }
      final samples = await MoneyEvalRunner.scan(Directory('${dir.path}/para_test'));
      final preds = await MoneyEvalRunner(detector: _FakeDetector({30: const []}), prepare: (b, _) async => b).run(samples);
      expect(EvalSummary(preds).spoken, contains('Para modeli yüklenmemiş olabilir'));
    });

    test('EXIF yönü uygulanır ve uzun kenar küçültülür', () {
      final src = img.Image(width: 3000, height: 1000);
      src.exif.imageIfd.orientation = 6; // 90° döndürülmüş kayıt
      final out = img.decodeJpg(MoneyEvalRunner.prepareImage(img.encodeJpg(src), 1280))!;
      expect([out.width, out.height], [427, 1280]);
    });

    test('denetleyici klasörü oluşturur ve sonucu yazar', () async {
      put('iyi/50/on_duz_aydinlik_01.jpg', 30);
      final c = ProviderContainer(overrides: [
        moneyEvalBaseDirProvider.overrideWithValue(() async => dir),
        banknoteDetectorProvider.overrideWithValue(_FakeDetector({30: [_d('banknote_50', 0.95)]})),
      ]);
      addTearDown(c.dispose);
      final n = c.read(moneyEvalProvider.notifier);
      expect(await n.scan(), 1);
      final summary = await n.start();
      expect(summary!.goodCorrect, 1);
      final s = c.read(moneyEvalProvider);
      expect(s.running, isFalse);
      expect(File(s.csvPath!).readAsStringSync(), contains('iyi/50/on_duz_aydinlik_01.jpg,iyi,50'));
    });
  });

  test('sesli komut: para testi ve kayıp eşya testi ayrışır', () {
    VoiceCommandType t(String s) => VoiceCommandRouter.parse(s).type;
    expect(t('para testini aç'), VoiceCommandType.openMoneyEvalPanel);
    expect(t('para ölçüm sayfası'), VoiceCommandType.openMoneyEvalPanel);
    expect(t('test ayarlarını aç'), VoiceCommandType.openLostItemTestPanel);
  });
}
