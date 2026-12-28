import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:para_tanima/src/money_models.dart';
import 'package:para_tanima/src/money_session.dart';

MoneyResult res(List<String> keys, {double bright = 120, double sharp = 20, bool stacked = false, bool missing = false}) =>
    MoneyResult(
      stacked: stacked,
      unexplained: missing,
      items: <MoneyItem>[
        for (final k in keys)
          MoneyItem(code: k.substring(1), isCoin: k.startsWith('m'), box: Rect.zero, confidence: 1),
      ],
      brightness: bright,
      sharpness: sharp,
      elapsed: Duration.zero,
    );

void main() {
  test('toplam ve cümle', () {
    final r = res(<String>['b100TL', 'm5TL', 'b5TL', 'm50kr', 'm50kr', 'm25kr']);
    expect(r.totalKurus, 11125);
    expect(r.sentence,
        'Toplam 111 lira 25 kuruş. 1 adet 100 lira, 1 adet 5 lira, 1 adet madeni 5 lira, 2 adet 50 kuruş, 1 adet 25 kuruş.');
    expect(res(<String>[]).sentence, 'Para görünmüyor.');
  });

  test('aynı sonuç iki kez görülmeden söylenmez, değişmedikçe tekrarlanmaz', () {
    final s = MoneySession(clockMs: () => 0);
    expect(s.add(res(<String>['b50TL'])), isNull);
    expect(s.add(res(<String>['b20TL'])), isNull); // tek karelik yanlış okuma
    expect(s.add(res(<String>['b50TL'])), isNull);
    expect(s.add(res(<String>['b50TL'])), startsWith('Toplam 50 lira.'));
    expect(s.add(res(<String>['b50TL'])), isNull);
    expect(s.repeat(), startsWith('Toplam 50 lira.'));
  });

  test('kalabalık masada arada kaçan banknot yine sayılır', () {
    final s = MoneySession(clockMs: () => 0);
    String? son;
    for (final k in <List<String>>[
      <String>['b200TL', 'b10TL', 'b50TL'],
      <String>['b200TL', 'b10TL'],
      <String>['b200TL', 'b10TL', 'b5TL', 'b50TL'],
      <String>['b10TL', 'b5TL'],
      <String>['b200TL', 'b10TL', 'b50TL'],
      <String>['b200TL', 'b10TL'],
    ]) {
      son = s.add(res(k)) ?? son;
    }
    expect(son, startsWith('Toplam 265 lira.'));
    for (var i = 0; i < 6; i++) {
      son = s.add(res(<String>['b200TL', 'b10TL'])) ?? son;
    }
    expect(son, startsWith('Toplam 210 lira.')); // gerçekten kaldırılınca düşer
  });

  test('art arda gösterilen iki banknot toplanmaz', () {
    final s = MoneySession(clockMs: () => 0);
    expect(s.add(res(<String>['b100TL'])), isNull);
    expect(s.add(res(<String>['b100TL'])), startsWith('Toplam 100 lira.'));
    expect(s.add(res(<String>['b50TL'])), isNull);
    expect(s.add(res(<String>['b50TL'])), startsWith('Toplam 50 lira.'));
    expect(s.add(res(<String>['b50TL'])), isNull);
  });

  test('madeni parada en sık okuma alınır, 1 TL ile 5 TL birlikte sayılmaz', () {
    final s = MoneySession(clockMs: () => 0);
    String? son;
    for (final k in <List<String>>[
      <String>['m5TL', 'm1TL'],
      <String>['m1TL', 'm1TL'],
      <String>['m5TL', 'm1TL'],
      <String>['m1TL', 'm1TL'],
      <String>['m5TL', 'm1TL'],
      <String>['m5TL', 'm1TL'],
    ]) {
      son = s.add(res(k)) ?? son;
    }
    expect(son, startsWith('Toplam 6 lira.'));
  });

  test('tek tek say: aynı para iki kez eklenmez, geri alınır, biter', () {
    final s = MoneySession(clockMs: () => 0);
    s.startCounting();
    void see(List<String> k, String? starts) {
      s.add(res(k));
      final v = s.add(res(k));
      starts == null ? expect(v, isNull) : expect(v, startsWith(starts));
    }

    see(<String>['b100TL'], '100 lira eklendi. Toplam 100 lira.');
    see(<String>['b100TL'], null);
    see(<String>['b100TL', 'b200TL'], '200 lira eklendi. Toplam 300 lira.');
    expect(s.undo(), '200 lira çıkarıldı. Toplam 100 lira.');
    see(<String>['b100TL', 'b200TL'], null); // geri alınan para masada dururken yeniden eklenmez
    see(<String>[], 'Sıradaki parayı koyun.');
    see(<String>['m1TL', 'm50kr'], '1 lira 50 kuruş eklendi. Toplam 101 lira 50 kuruş.');
    expect(s.undo(), '1 lira 50 kuruş çıkarıldı. Toplam 100 lira.');
    see(<String>[], 'Sıradaki parayı koyun.');
    see(<String>['b100TL'], '100 lira eklendi. Toplam 200 lira.');
    expect(s.finishCounting(), 'Sayma bitti. Toplam 200 lira. 2 adet 100 lira.');
    expect(s.add(res(<String>['b100TL'])), isNull); // masada kalan para yeniden okunmaz
  });

  group('tek tek say, masa boşaltılmadan', () {
    late MoneySession s;
    List<String> show(List<String> k, [int frames = 1]) =>
        <String?>[for (var i = 0; i < frames; i++) s.add(res(k))].whereType<String>().toList();
    setUp(() => s = MoneySession(clockMs: () => 0)..startCounting());

    test('yanına konan para eklenir (telefonda görülen hata: 85 lirada kalıyordu)', () {
      show(<String>['b50TL', 'b20TL', 'b10TL', 'b5TL'], 2);
      expect(s.sumKurus, 8500);
      expect(show(<String>['b50TL', 'b20TL', 'b20TL', 'b10TL', 'b5TL'], 2), <String>['20 lira eklendi. Toplam 105 lira.']);
      expect(show(<String>['b50TL', 'b20TL', 'b20TL', 'b10TL', 'b5TL'], 5), isEmpty);
      expect(s.sumCounts, <String, int>{'b50TL': 1, 'b20TL': 2, 'b10TL': 1, 'b5TL': 1});
    });

    test('ilk okumada kaçan para sonradan görülünce tamamlanır', () {
      show(<String>['b50TL', 'b10TL'], 2);
      show(<String>['b50TL', 'b20TL', 'b10TL'], 2);
      expect(s.sumKurus, 8000);
    });

    test('arada kaçan ya da eli kapatan kare parayı iki kez saydırmaz', () {
      show(<String>['b50TL', 'b20TL'], 2);
      show(<String>['b50TL'], 3);
      show(<String>[]);
      show(<String>['b50TL', 'b20TL'], 4);
      expect(s.sumKurus, 7000);
    });

    test('para yenisiyle değiştirilince üç karede eklenir, tek karelik yanılma eklenmez', () {
      show(<String>['b100TL'], 2);
      show(<String>['b50TL']);
      show(<String>['b100TL'], 2);
      expect(s.sumKurus, 10000);
      expect(show(<String>['b50TL'], 3).last, startsWith('50 lira eklendi. Toplam 150 lira.'));
    });

    test('bir kısmı kaldırılıp başkası konursa ne yapılacağı söylenir', () {
      show(<String>['b50TL', 'b20TL'], 2);
      expect(show(<String>['b50TL', 'b10TL'], 4), <String>['Önce önceki parayı kaldırın.']);
      expect(s.sumKurus, 7000);
    });

    test('kalabalıkta her karede başkası kaçsa da toplam tamamlanır', () {
      for (final k in <List<String>>[
        <String>['b50TL', 'b20TL', 'b10TL'],
        <String>['b50TL', 'b20TL', 'b5TL'],
        <String>['b50TL', 'b10TL', 'b5TL'],
        <String>['b50TL', 'b20TL', 'b10TL', 'b5TL'],
      ]) {
        s.add(res(k));
      }
      expect(s.sumKurus, 8500);
    });
  });

  test('ipuçları: karanlık, bulanık, boş', () {
    var t = 0;
    final s = MoneySession(clockMs: () => t);
    s.add(res(<String>[], bright: 20));
    t = 4000;
    expect(s.add(res(<String>[], bright: 20)), contains('karanlık'));
    t = 6000;
    expect(s.add(res(<String>[], bright: 20)), isNull);
    t = 14000;
    expect(s.add(res(<String>[], sharp: 2)), contains('sabit'));
    t = 24000;
    expect(s.add(res(<String>[])), contains('Para görünmüyor'));
  });

  test('tanınmayan para varsa toplam "en az" diye söylenir, uyarı bir kez verilir', () {
    final s = MoneySession(clockMs: () => 0);
    s.add(res(<String>['b50TL'], missing: true));
    expect(s.add(res(<String>['b50TL'], missing: true)), allOf(startsWith('En az 50 lira.'), contains('tanıyamadığım para olabilir')));
    for (var i = 0; i < 6; i++) {
      expect(s.add(res(<String>['b50TL'], missing: true)), isNull);
    }
    // Paralar ayrılınca altından çıkan da sayılır, uyarı biter
    final said = <String?>[for (var i = 0; i < 7; i++) s.add(res(<String>['b50TL', 'b20TL']))].whereType<String>().toList();
    expect(said.first, contains('70 lira'));
    expect(said.last, 'Paralar artık ayrı. Toplam 70 lira.');
  });

  test('üst üste uyarısı sonradan da gelir, tek karelik yanılma uyarı doğurmaz', () {
    final s = MoneySession(clockMs: () => 0);
    s.add(res(<String>['b10TL', 'b5TL']));
    expect(s.add(res(<String>['b10TL', 'b5TL'])), startsWith('Toplam 15 lira.'));
    expect(s.add(res(<String>['b10TL', 'b5TL'], stacked: true)), isNull);
    expect(s.add(res(<String>['b10TL', 'b5TL'])), isNull);
    expect(s.add(res(<String>['b10TL', 'b5TL'], stacked: true)), startsWith('Paralar üst üste duruyor.'));
    expect(s.add(res(<String>['b10TL', 'b5TL'], stacked: true)), isNull);
    s.reset();
    s.add(res(<String>['b10TL']));
    expect(s.add(res(<String>['b10TL'])), isNot(contains('Dikkat')));
  });

  test('tek tek sayarken altında para olabileceği söylenir', () {
    final s = MoneySession(clockMs: () => 0)..startCounting();
    s.add(res(<String>['b20TL'], missing: true));
    expect(s.add(res(<String>['b20TL'], missing: true)), allOf(startsWith('20 lira eklendi.'), contains('altında başka para olabilir')));
  });
}
