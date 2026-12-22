import 'package:flutter_test/flutter_test.dart';
import 'package:yoldas/arama_mantigi.dart';
import 'package:yoldas/esya_arama.dart';
import 'package:yoldas/komutlar.dart';

Tespit kutu(double sol, double ust, double sag, double alt,
        {int sinif = 46, double skor = 0.9}) =>
    Tespit(sinif: sinif, skor: skor, ust: ust, sol: sol, alt: alt, sag: sag);

void main() {
  group('yön tarifi', () {
    const ornekler = {
      (0.5, 0.5): 'tam önünde',
      (0.1, 0.5): 'solda',
      (0.9, 0.5): 'sağda',
      (0.5, 0.1): 'önünde, biraz yukarıda',
      (0.5, 0.9): 'önünde, biraz aşağıda',
      (0.2, 0.8): 'solda, biraz aşağıda',
      (0.8, 0.2): 'sağda, biraz yukarıda',
    };
    ornekler.forEach((nokta, beklenen) {
      test('$nokta -> $beklenen', () {
        expect(yonTarifi(nokta.$1, nokta.$2), beklenen);
      });
    });
  });

  test('yaklaştıkça titreşim hızlanır', () {
    final uzak = nabizAraligi(0.01);
    final orta = nabizAraligi(0.1);
    final yakin = nabizAraligi(0.3);
    expect(uzak, const Duration(milliseconds: 900));
    expect(orta < uzak, isTrue);
    expect(yakin < orta, isTrue);
    expect(nabizAraligi(0.9), yakin); // üst sınır
  });

  test('çok yakın: büyük ve ortada', () {
    expect(cokYakin(kutu(0.2, 0.2, 0.8, 0.8)), isTrue);
    expect(cokYakin(kutu(0.4, 0.4, 0.6, 0.6)), isFalse); // küçük
    expect(cokYakin(kutu(0.0, 0.2, 0.6, 0.8)), isFalse); // solda
  });

  test('eşya sınıfları doğru COCO etiketlerine bakıyor', () {
    const beklenen = {
      'bardak': {'cup', 'wine glass'},
      'şişe': {'bottle'},
      'telefon': {'cell phone'},
      'kumanda': {'remote'},
      'kitap': {'book'},
      'çanta': {'backpack', 'handbag'},
      'sandalye': {'chair'},
      'bilgisayar': {'laptop'},
      'kase': {'bowl'},
      'makas': {'scissors'},
      'şemsiye': {'umbrella'},
      'bavul': {'suitcase'},
    };
    beklenen.forEach((ad, etiketler) {
      final esya = esyalar[ad]!;
      expect(esya.siniflar.map(cocoAdi).toSet(), etiketler, reason: ad);
    });
    expect(cocoEtiketleri.length, 91);
    expect(esyalar['anahtar']!.taninabilir, isFalse);
  });

  group('arama', () {
    late List<String> soylenen;
    late int bitti;
    late EsyaArama arama;

    setUp(() {
      soylenen = [];
      bitti = 0;
      arama = EsyaArama(
        ad: 'bardak',
        siniflar: const [46],
        soyle: soylenen.add,
        nabiz: () {},
        bitti: () => bitti++,
      )..baslat();
    });
    tearDown(() => arama.durdur());

    test('tek karelik tespit yok sayılır, ikincide yön söylenir', () {
      arama.tespitler([kutu(0.0, 0.4, 0.2, 0.6)]);
      expect(soylenen.length, 1); // yalnızca "aranıyor"
      arama.tespitler([kutu(0.0, 0.4, 0.2, 0.6)]);
      expect(soylenen.last, 'Bardak görüldü. Solda.');
    });

    test('başka eşya ve düşük skor sayılmaz', () {
      for (var i = 0; i < 3; i++) {
        arama.tespitler([
          kutu(0.0, 0.4, 0.2, 0.6, sinif: 43), // şişe
          kutu(0.0, 0.4, 0.2, 0.6, skor: 0.3),
        ]);
      }
      expect(soylenen.length, 1);
    });

    test('çok yakınsa arama biter', () {
      arama.tespitler([kutu(0.2, 0.2, 0.8, 0.8)]);
      arama.tespitler([kutu(0.2, 0.2, 0.8, 0.8)]);
      expect(soylenen.last, 'Bardak tam önünde, çok yakın. Elini uzat.');
      expect(bitti, 1);
    });
  });
}
