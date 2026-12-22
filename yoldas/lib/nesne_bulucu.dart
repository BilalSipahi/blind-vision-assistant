import 'dart:async';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:tflite_flutter/tflite_flutter.dart';

import 'arama_mantigi.dart';

/// Kameradan gelen kareleri telefonun içinde (internetsiz) tanır.
/// Model: SSD MobileNet v1 (COCO, 300x300). Tanıma arka planda ayrı bir
/// işçide (isolate) yapılır, böylece ekran ve ses takılmaz.
class NesneBulucu {
  static const modelYolu = 'assets/models/ssd_mobilenet.tflite';

  Interpreter? _yorumlayici;
  Isolate? _isci;
  SendPort? _isciyeGonder;
  ReceivePort? _isciden;
  Completer<Object?>? _bekleyen;
  Future<bool>? _hazirlik;

  /// Modeli bir kez yükler. Model dosyası yoksa ya da açılamazsa false döner.
  Future<bool> hazirla() => _hazirlik ??= _yukle();

  Future<bool> _yukle() async {
    try {
      final yorumlayici = await Interpreter.fromAsset(
        modelYolu,
        options: InterpreterOptions()..threads = 4,
      );
      _yorumlayici = yorumlayici;

      final isciden = _isciden = ReceivePort();
      final ilkCevap = Completer<SendPort>();
      isciden.listen((mesaj) {
        if (mesaj is SendPort) {
          ilkCevap.complete(mesaj);
        } else {
          final bekleyen = _bekleyen;
          _bekleyen = null;
          bekleyen?.complete(mesaj);
        }
      });
      _isci = await Isolate.spawn(
        _isciAna,
        _Baslangic(isciden.sendPort, yorumlayici.address),
      );
      _isciyeGonder = await ilkCevap.future;
      return true;
    } catch (e) {
      debugPrint('Model yüklenemedi: $e');
      _hazirlik = null; // bir dahaki sefere yeniden dene
      return false;
    }
  }

  /// Model yüklendi mi?
  bool get hazir => _yorumlayici != null && _isciyeGonder != null;

  /// Önceki kare hâlâ işleniyor mu? İşleniyorsa yeni kare atlanır.
  bool get mesgul => _bekleyen != null;

  /// [donus]: kameranın sensör açısı (CameraDescription.sensorOrientation).
  Future<List<Tespit>> isle(CameraImage goruntu, int donus) async {
    final gonder = _isciyeGonder;
    if (gonder == null || _bekleyen != null) return const [];

    final kare = _Kare(
      en: goruntu.width,
      boy: goruntu.height,
      donus: donus,
      bgra: goruntu.format.group == ImageFormatGroup.bgra8888,
      duzlemler: [for (final p in goruntu.planes) p.bytes],
      satirlar: [for (final p in goruntu.planes) p.bytesPerRow],
      adimlar: [for (final p in goruntu.planes) p.bytesPerPixel ?? 1],
    );
    final bekleyen = _bekleyen = Completer<Object?>();
    gonder.send(kare); // kare burada kopyalanır, kamera tamponu serbest kalabilir
    final cevap = await bekleyen.future;

    if (cevap is! Float64List) {
      debugPrint('Tanıma hatası: $cevap');
      return const [];
    }
    return [
      for (var i = 0; i + 5 < cevap.length; i += 6)
        Tespit(
          sinif: cevap[i].round(),
          skor: cevap[i + 1],
          ust: cevap[i + 2],
          sol: cevap[i + 3],
          alt: cevap[i + 4],
          sag: cevap[i + 5],
        ),
    ];
  }

  void kapat() {
    // Model kapatılmıyor: işçi o an modeli kullanıyor olabilir ve kapatmak
    // uygulamayı çökertebilir. Uygulama kapanınca sistem belleği zaten geri alır.
    _isci?.kill(priority: Isolate.immediate);
    _isciden?.close();
    _bekleyen?.complete(null);
    _bekleyen = null;
    _isci = null;
    _isciyeGonder = null;
    _hazirlik = null;
    _yorumlayici = null;
  }
}

class _Baslangic {
  const _Baslangic(this.cevap, this.adres);
  final SendPort cevap;
  final int adres;
}

/// İşçiye gönderilen bir kamera karesi.
class _Kare {
  const _Kare({
    required this.en,
    required this.boy,
    required this.donus,
    required this.bgra,
    required this.duzlemler,
    required this.satirlar,
    required this.adimlar,
  });

  final int en, boy, donus;
  final bool bgra;
  final List<Uint8List> duzlemler;
  final List<int> satirlar, adimlar;
}

/// Arka plandaki işçi. Ana taraftaki modeli adresinden kullanır.
void _isciAna(_Baslangic b) {
  final yorumlayici = Interpreter.fromAddress(b.adres);
  final boyut = yorumlayici.getInputTensor(0).shape[1]; // 300
  final adet = yorumlayici.getOutputTensor(0).shape[1]; // 10
  final gelen = ReceivePort();
  b.cevap.send(gelen.sendPort);
  gelen.listen((mesaj) {
    if (mesaj is! _Kare) {
      gelen.close();
      return;
    }
    try {
      b.cevap.send(_tani(yorumlayici, mesaj, boyut, adet));
    } catch (e) {
      b.cevap.send('$e');
    }
  });
}

/// Çıktı: her tespit için 6 sayı [sınıf, skor, üst, sol, alt, sağ].
Float64List _tani(Interpreter y, _Kare k, int s, int adet) {
  final p = _rgbHazirla(k, s);
  final girdi = [
    List.generate(
      s,
      (r) => List.generate(s, (c) {
        final o = (r * s + c) * 3;
        return [p[o], p[o + 1], p[o + 2]];
      }),
    ),
  ];
  // Model çıktıları: kutular [1,N,4], sınıflar [1,N], skorlar [1,N], sayı [1].
  final kutular = [List.generate(adet, (_) => List<double>.filled(4, 0))];
  final siniflar = [List<double>.filled(adet, 0)];
  final skorlar = [List<double>.filled(adet, 0)];
  final sayi = [0.0];
  y.runForMultipleInputs(
    [girdi],
    {0: kutular, 1: siniflar, 2: skorlar, 3: sayi},
  );

  final n = min(adet, sayi[0].round());
  final sonuc = <double>[];
  for (var i = 0; i < n; i++) {
    final skor = skorlar[0][i];
    if (skor < 0.35) continue;
    final k4 = kutular[0][i]; // ymin, xmin, ymax, xmax
    sonuc.addAll([siniflar[0][i], skor, k4[0], k4[1], k4[2], k4[3]]);
  }
  return Float64List.fromList(sonuc);
}

/// Kareyi s x s boyutunda, telefon dik tutulmuş gibi döndürülmüş RGB'ye çevirir.
/// Tüm kareyi çevirmek yerine yalnızca gereken s*s noktayı okuyoruz, çok daha hızlı.
Uint8List _rgbHazirla(_Kare k, int s) {
  final cikti = Uint8List(s * s * 3);
  final d0 = k.duzlemler[0];
  var o = 0;
  for (var v = 0; v < s; v++) {
    final b = (v + 0.5) / s;
    for (var u = 0; u < s; u++) {
      final a = (u + 0.5) / s;
      // (a, b): dik görüntüde nokta. (nx, ny): sensör görüntüsünde aynı nokta.
      double nx, ny;
      switch (k.donus) {
        case 90:
          nx = b;
          ny = 1 - a;
        case 180:
          nx = 1 - a;
          ny = 1 - b;
        case 270:
          nx = 1 - b;
          ny = a;
        default:
          nx = a;
          ny = b;
      }
      final px = (nx * k.en).floor().clamp(0, k.en - 1).toInt();
      final py = (ny * k.boy).floor().clamp(0, k.boy - 1).toInt();

      int r, g, bl;
      if (k.bgra) {
        final i = py * k.satirlar[0] + px * 4;
        bl = d0[i];
        g = d0[i + 1];
        r = d0[i + 2];
      } else {
        final yy = d0[py * k.satirlar[0] + px];
        int uu, vv;
        if (k.duzlemler.length >= 3) {
          final ui = (py >> 1) * k.satirlar[1] + (px >> 1) * k.adimlar[1];
          final vi = (py >> 1) * k.satirlar[2] + (px >> 1) * k.adimlar[2];
          uu = ui < k.duzlemler[1].length ? k.duzlemler[1][ui] : 128;
          vv = vi < k.duzlemler[2].length ? k.duzlemler[2][vi] : 128;
        } else {
          // NV21: Y düzleminin arkasında V,U sırayla.
          final i = k.en * k.boy + (py >> 1) * k.en + (px & ~1);
          vv = i < d0.length ? d0[i] : 128;
          uu = i + 1 < d0.length ? d0[i + 1] : 128;
        }
        final du = uu - 128, dv = vv - 128;
        r = (yy + 1.402 * dv).round().clamp(0, 255).toInt();
        g = (yy - 0.344136 * du - 0.714136 * dv).round().clamp(0, 255).toInt();
        bl = (yy + 1.772 * du).round().clamp(0, 255).toInt();
      }
      cikti[o++] = r;
      cikti[o++] = g;
      cikti[o++] = bl;
    }
  }
  return cikti;
}
