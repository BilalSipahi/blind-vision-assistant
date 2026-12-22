import 'package:flutter_test/flutter_test.dart';
import 'package:yoldas/komutlar.dart';

void main() {
  const ornekler = <String, Komut>{
    'market modu': Komut.market,
    'Markete geç': Komut.market,
    'alışveriş': Komut.market,
    'para modu': Komut.paraOdeme,
    'PARA': Komut.paraOdeme,
    'parayı say': Komut.paraOdeme,
    'ödeme modunu aç': Komut.paraOdeme,
    'ÖDEME': Komut.paraOdeme,
    'kayıp eşya bulucu': Komut.kayipEsya,
    'KAYIP EŞYA': Komut.kayipEsya,
    'eşyamı kaybettim': Komut.kayipEsya,
    'bardağımı bul': Komut.kayipEsya,
    'paramı bul': Komut.kayipEsya,
    'anahtarım nerede': Komut.kayipEsya,
    'gözlüğüm nerde': Komut.kayipEsya,
    'telefonumu bulur musun': Komut.kayipEsya,
    'bardak': Komut.kayipEsya,
    'yardım': Komut.yardim,
    'YARDIM ET': Komut.yardim,
    'hangi moddayım': Komut.hangiMod,
    'neredeyim': Komut.hangiMod,
    'bulut': Komut.anlasilmadi,
    'paragraf': Komut.anlasilmadi,
    'paraşüt': Komut.anlasilmadi,
    'merhaba': Komut.anlasilmadi,
    '': Komut.anlasilmadi,
  };

  ornekler.forEach((soz, beklenen) {
    test('"$soz" -> ${beklenen.name}', () {
      expect(komutuCoz(soz), beklenen);
    });
  });

  const esyaOrnekleri = <String, String?>{
    'bardağımı bul': 'bardak',
    'ŞİŞEMİ BUL': 'şişe',
    'anahtarım nerede': 'anahtar',
    'gözlüğüm nerde': 'gözlük',
    'kitabımı bul': 'kitap',
    'cüzdanımı kaybettim': 'cüzdan',
    'telefonumu bulur musun': 'telefon',
    'paramı bul': null,
    'kayıp eşya': null,
  };

  esyaOrnekleri.forEach((soz, beklenen) {
    test('eşya: "$soz" -> $beklenen', () {
      expect(arananEsya(soz), beklenen);
    });
  });
}
