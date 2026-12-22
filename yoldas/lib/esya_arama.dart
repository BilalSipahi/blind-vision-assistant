import 'dart:async';

import 'arama_mantigi.dart';

/// Tek bir kayıp eşya araması: kameradan gelen tespitleri dinler,
/// yönü söyler, yaklaştıkça hızlanan titreşim verir, bulunca ya da
/// 30 saniye göremeyince kendiliğinden biter.
class EsyaArama {
  EsyaArama({
    required this.ad,
    required List<int> siniflar,
    required this.soyle,
    required this.nabiz,
    required this.bitti,
  }) : siniflar = siniflar.toSet();

  final String ad;
  final Set<int> siniflar;
  final void Function(String metin) soyle;
  final void Function() nabiz;

  /// Arama kendiliğinden bittiğinde (bulundu ya da zaman aşımı) çağrılır.
  final void Function() bitti;

  static const aramaSuresi = Duration(seconds: 30);
  static const enDusukSkor = 0.5;

  Timer? _zamanlayici;
  DateTime _sonGorulme = DateTime.now();
  DateTime _sonNabiz = DateTime.now();
  DateTime? _sonKonusma;
  String? _sonYon;
  int _arkaArkaya = 0;
  bool _gorunuyor = false;
  bool _hicGorulmedi = true;
  bool _bitti = false;

  /// Ekranda kutu çizmek için son görülen hedef.
  Tespit? sonHedef;

  bool get gorunuyor => _gorunuyor;

  void baslat({String onEk = ''}) {
    _sonGorulme = DateTime.now();
    soyle('$onEk${buyukBasla(ad)} aranıyor. Telefonu göğsünün önünde dik tut, '
        'yavaşça sağa sola çevir.');
    _zamanlayici = Timer.periodic(const Duration(milliseconds: 100), _tik);
  }

  /// Her işlenen karede çağrılır.
  void tespitler(List<Tespit> liste) {
    if (_bitti) return;
    Tespit? hedef;
    for (final t in liste) {
      if (!siniflar.contains(t.sinif) || t.skor < enDusukSkor) continue;
      if (hedef == null || t.skor > hedef.skor) hedef = t;
    }
    if (hedef == null) {
      _arkaArkaya = 0;
      return;
    }
    // Tek karelik yanlış tespitlere kanmamak için iki kare üst üste görmek gerekiyor.
    if (++_arkaArkaya < 2) return;

    final simdi = DateTime.now();
    sonHedef = hedef;
    _sonGorulme = simdi;
    _gorunuyor = true;

    if (cokYakin(hedef)) {
      soyle('${buyukBasla(ad)} tam önünde, çok yakın. Elini uzat.');
      _bitir();
      return;
    }

    final yon = yonTarifi(hedef.ortaX, hedef.ortaY);
    final gecen = _sonKonusma == null
        ? const Duration(days: 1)
        : simdi.difference(_sonKonusma!);
    final yonDegisti = yon != _sonYon;
    if ((yonDegisti && gecen >= const Duration(milliseconds: 1500)) ||
        gecen >= const Duration(seconds: 4)) {
      soyle(_hicGorulmedi
          ? '${buyukBasla(ad)} görüldü. ${buyukBasla(yon)}.'
          : '${buyukBasla(yon)}.');
      _hicGorulmedi = false;
      _sonYon = yon;
      _sonKonusma = simdi;
    }
  }

  void _tik(Timer _) {
    if (_bitti) return;
    final simdi = DateTime.now();
    final gorunmeyen = simdi.difference(_sonGorulme);
    final hedef = sonHedef;

    if (_gorunuyor && hedef != null &&
        gorunmeyen < const Duration(milliseconds: 800)) {
      if (simdi.difference(_sonNabiz) >= nabizAraligi(hedef.alan)) {
        nabiz();
        _sonNabiz = simdi;
      }
    } else if (_gorunuyor && gorunmeyen >= const Duration(milliseconds: 1500)) {
      _gorunuyor = false;
      sonHedef = null;
      _sonYon = null;
      _sonKonusma = simdi;
      soyle('${buyukBasla(ad)} kayboldu. Telefonu yavaşça geri çevir.');
    }

    if (gorunmeyen >= aramaSuresi) {
      soyle(_hicGorulmedi
          ? '${buyukBasla(ad)} görünmedi. Başka bir yerde deneyelim.'
          : '${buyukBasla(ad)} bir süredir görünmüyor. Arama bitti.');
      _bitir();
    }
  }

  void _bitir() {
    durdur();
    bitti();
  }

  /// Sessizce durdurur (kullanıcı iptal etti, mod değişti, uygulama arka plana gitti).
  void durdur() {
    _bitti = true;
    _zamanlayici?.cancel();
    _zamanlayici = null;
    sonHedef = null;
  }
}
