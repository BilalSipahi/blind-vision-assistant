import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'arama_mantigi.dart';
import 'esya_arama.dart';
import 'komutlar.dart';
import 'modlar.dart';
import 'nesne_bulucu.dart';
import 'ses_servisi.dart';

const _sari = Color(0xFFFFD600);

const _yardimMetni = 'Konuşmak için ekranın üst yarısına dokun, '
    'titreşimden sonra söyle. '
    'Bir eşyayı aramak için, örneğin, bardağımı bul, de. '
    'Eşyayı görünce yönünü söylerim, yaklaştıkça titreşim hızlanır. '
    'Aramayı durdurmak için üst yarıya tekrar dokun. '
    'Kayıp eşya, para ya da market diyerek mod değiştirebilirsin. '
    'Hangi modda olduğunu öğrenmek için, hangi mod, de.';

class AnaEkran extends StatefulWidget {
  const AnaEkran({super.key});

  @override
  State<AnaEkran> createState() => _AnaEkranState();
}

class _AnaEkranState extends State<AnaEkran> with WidgetsBindingObserver {
  final _ses = SesServisi();

  Mod _mod = Mod.kayipEsya;
  bool _dinliyor = false;
  bool _iptalEdildi = false;
  String _sonDuyulan = '';

  /// Uygulamanın son söylediği cümle. Ekranda yazılır, TalkBack bunu okur.
  String _sonMesaj = '';
  bool _mesajIsareti = false;

  /// Kayıp eşya modunda aranan eşya ("bardak").
  String? _aranan;

  final _bulucu = NesneBulucu();
  EsyaArama? _arama;
  int _kameraAcisi = 90;
  DateTime _sonKare = DateTime.fromMillisecondsSinceEpoch(0);

  /// Ekranda gösterilen son tanıma sonucu (görenler ve jüri için).
  String _gorulen = '';

  CameraController? _kamera;
  bool _kameraAciliyor = false;
  bool _arkaPlanda = false;
  String? _kameraHatasi;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _baslat();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _arama?.durdur();
    _bulucu.kapat();
    _ses.dinlemeyiIptalEt();
    _ses.sustur();
    _kamera?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        _arkaPlanda = true;
        _aramayiDurdur();
        _iptalEt();
        _ses.sustur();
        _kamerayiKapat();
      case AppLifecycleState.resumed:
        _arkaPlanda = false;
        _kamerayiAc();
      case AppLifecycleState.inactive:
      case AppLifecycleState.detached:
        // İzin penceresi açılınca da "inactive" olur, kamerayı kapatmıyoruz.
        break;
    }
  }

  /// TalkBack (Android) açıkken kendi sesimizle konuşmuyoruz, çünkü iki ses
  /// üst üste biniyor. Mesajı ekrandaki "canlı bölge"ye yazıyoruz,
  /// TalkBack onu kendi sesiyle, kullanıcının ayarladığı hızda okuyor.
  /// iPhone'da VoiceOver canlı bölgeyi güvenilir okumadığı için orada sesimiz devam eder.
  void _soyle(String metin) {
    if (!mounted) return;
    setState(() {
      // Aynı cümle art arda gelince de okunsun diye görünmez bir işaret değiştiriyoruz.
      _mesajIsareti = !_mesajIsareti;
      _sonMesaj = _mesajIsareti ? metin : '$metin\u200B';
    });
    final talkBackAcik = defaultTargetPlatform == TargetPlatform.android &&
        MediaQuery.accessibleNavigationOf(context);
    if (!talkBackAcik) _ses.soyle(metin);
  }

  Future<void> _baslat() async {
    await _ses.hazirla();
    await _kamerayiAc();
    if (!mounted) return;
    if (!_ses.turkceSesVar) {
      // Türkçe ses yoksa Türkçe cümleler anlaşılmaz okunur. Uyarıyı İngilizce söyle,
      // Türkçesini ekrana yaz.
      setState(() => _sonMesaj = 'Türkçe ses yüklü değil. Ayarlar > Erişilebilirlik > '
          'Metin okuma çıkışı bölümünden Türkçe sesi indir.');
      _ses.soyle('Turkish voice is not installed. Please download the Turkish '
          'voice in text to speech settings.');
      return;
    }
    final uyari = _kameraHatasi == null ? '' : '$_kameraHatasi ';
    _soyle('${uyari}Yoldaş açıldı. ${_mod.ad} açık. '
        'Konuşmak için ekranın üst yarısına dokun. '
        'Neler yapabileceğini öğrenmek için yardım de.');
  }

  Future<void> _kamerayiAc() async {
    if (_kamera != null || _kameraAciliyor) return;
    _kameraAciliyor = true;
    CameraController? yeni;
    try {
      final kameralar = await availableCameras();
      if (kameralar.isEmpty) {
        throw CameraException('kameraYok', 'Kamera bulunamadı');
      }
      final arka = kameralar.firstWhere(
        (k) => k.lensDirection == CameraLensDirection.back,
        orElse: () => kameralar.first,
      );
      _kameraAcisi = arka.sensorOrientation;
      yeni = CameraController(
        arka,
        ResolutionPreset.medium,
        enableAudio: false,
        // Eşya tanıma kareleri bu biçimde okur.
        imageFormatGroup: defaultTargetPlatform == TargetPlatform.iOS
            ? ImageFormatGroup.bgra8888
            : ImageFormatGroup.yuv420,
      );
      await yeni.initialize();
      if (!mounted || _arkaPlanda) {
        await yeni.dispose();
        return;
      }
      setState(() {
        _kamera = yeni;
        _kameraHatasi = null;
      });
    } on CameraException catch (e) {
      debugPrint('Kamera: ${e.code} ${e.description}');
      await yeni?.dispose();
      if (!mounted) return;
      setState(() {
        _kameraHatasi = e.code.contains('AccessDenied')
            ? 'Kamera izni yok. Telefon ayarlarından izin ver.'
            : 'Kamera açılamadı.';
      });
    } finally {
      _kameraAciliyor = false;
    }
  }

  void _kamerayiKapat() {
    final eski = _kamera;
    if (eski == null) return;
    setState(() => _kamera = null);
    eski.dispose();
  }

  void _iptalEt() {
    if (!_dinliyor) return;
    _iptalEdildi = true;
    _ses.dinlemeyiIptalEt();
  }

  void _modSec(Mod yeni, {String? aranan}) {
    _iptalEt();
    _aramayiDurdur();
    setState(() {
      _mod = yeni;
      _aranan = aranan;
    });
    _ses.titret(yeni.index + 1);
    if (aranan != null) {
      _aramayiBaslat(aranan, onEk: '${yeni.ad}. ');
    } else if (yeni == Mod.kayipEsya) {
      _soyle('${yeni.ad} açık. Ne arıyorsun? Üst yarıya dokunup söyle, '
          'örneğin, bardağımı bul.');
    } else {
      _soyle('${yeni.ad} açık.');
    }
  }

  Future<void> _aramayiBaslat(String ad, {String onEk = ''}) async {
    final esya = esyalar[ad];
    if (esya == null || !esya.taninabilir) {
      _soyle('${onEk}Henüz tanıyamadığım bir eşya: $ad. Bulabildiklerim: '
          '${taninabilenEsyalar.join(', ')}.');
      return;
    }
    final kamera = _kamera;
    if (kamera == null) {
      _soyle('${onEk}Kamera açık değil, arama yapamıyorum.');
      return;
    }
    if (!await _bulucu.hazirla()) {
      _soyle('${onEk}Eşya tanıma modeli yüklenemedi. '
          'Kurulum rehberindeki model adımına bak.');
      return;
    }
    if (!mounted || _kamera != kamera || _mod != Mod.kayipEsya) return;
    if (_arama != null) return; // bu arada başka bir arama başladı

    final arama = EsyaArama(
      ad: ad,
      siniflar: esya.siniflar,
      soyle: _soyle,
      nabiz: _ses.nabiz,
      bitti: () => _aramayiDurdur(),
    );
    setState(() {
      _arama = arama;
      _gorulen = '';
    });
    arama.baslat(onEk: onEk);
    try {
      await kamera.startImageStream(_kareGeldi);
    } catch (e) {
      debugPrint('Görüntü akışı: $e');
      _aramayiDurdur();
      _soyle('Kameradan görüntü alınamadı.');
    }
  }

  /// Aramayı sessizce durdurur. Mesajı çağıran söyler.
  void _aramayiDurdur() {
    final arama = _arama;
    if (arama == null) return;
    arama.durdur();
    _arama = null;
    final kamera = _kamera;
    if (kamera != null && kamera.value.isStreamingImages) {
      kamera.stopImageStream().catchError((Object e) {
        debugPrint('Akış durdurulamadı: $e');
      });
    }
    if (mounted) setState(() => _gorulen = '');
  }

  void _kareGeldi(CameraImage goruntu) {
    final arama = _arama;
    if (arama == null || _bulucu.mesgul) return;
    // Saniyede en fazla 5 kare: pil ve ısınma için yeterli.
    final simdi = DateTime.now();
    if (simdi.difference(_sonKare) < const Duration(milliseconds: 200)) return;
    _sonKare = simdi;

    _bulucu.isle(goruntu, _kameraAcisi).then((liste) {
      if (!mounted || _arama != arama) return;
      arama.tespitler(liste);
      if (liste.isEmpty) {
        setState(() => _gorulen = '');
        return;
      }
      final enIyi = liste.reduce((a, b) => a.skor >= b.skor ? a : b);
      setState(() => _gorulen =
          '${_esyaAdi(enIyi.sinif)} %${(enIyi.skor * 100).round()}');
    });
  }

  /// Ekranda gösterilecek ad: bildiğimiz eşyaysa Türkçesi, değilse modelin adı.
  String _esyaAdi(int sinif) {
    for (final e in esyalar.entries) {
      if (e.value.siniflar.contains(sinif)) return e.key;
    }
    return cocoAdi(sinif);
  }

  Future<void> _konus() async {
    if (_arama != null) {
      _aramayiDurdur();
      _soyle('Arama durduruldu.');
      return;
    }
    if (_dinliyor) {
      _iptalEt();
      return;
    }
    setState(() {
      _dinliyor = true;
      _iptalEdildi = false;
      _sonDuyulan = '';
    });

    final metin = await _ses.dinle();
    if (!mounted) return;
    setState(() {
      _dinliyor = false;
      _sonDuyulan = metin ?? '';
    });
    if (_iptalEdildi) return;

    if (metin == null) {
      _soyle('Mikrofonu kullanamıyorum. Telefon ayarlarından mikrofon '
          'iznini kontrol et. Alttaki düğmelerle mod değiştirebilirsin.');
      return;
    }
    if (metin.trim().isEmpty) {
      _soyle('Seni duyamadım. Tekrar dokunup söyle.');
      return;
    }

    switch (komutuCoz(metin)) {
      case Komut.kayipEsya:
        _modSec(Mod.kayipEsya, aranan: arananEsya(metin));
      case Komut.paraOdeme:
        _modSec(Mod.paraOdeme);
      case Komut.market:
        _modSec(Mod.market);
      case Komut.yardim:
        _soyle(_yardimMetni);
      case Komut.hangiMod:
        final ek = _mod == Mod.kayipEsya && _aranan != null
            ? ' Son aranan: $_aranan.'
            : '';
        _soyle('${_mod.ad} açık.$ek');
      case Komut.anlasilmadi:
        _soyle('$metin dediğini duydum ama bu komutu bilmiyorum. '
            'Kayıp eşya, para ya da market diyebilirsin.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(
          children: [
            Expanded(flex: 5, child: _konusmaAlani()),
            _mesajAlani(),
            Expanded(
              flex: 4,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final mod in Mod.values)
                    Expanded(
                      child: _ModDugmesi(
                        mod: mod,
                        secili: mod == _mod,
                        onTap: () => _modSec(mod),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Uygulamanın son söylediği cümle. Görenlere yazı, TalkBack'e canlı bölge.
  Widget _mesajAlani() {
    return Semantics(
      liveRegion: true,
      child: Container(
        width: double.infinity,
        color: const Color(0xFF111111),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Text(
          _sonMesaj,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 18, color: _sari),
        ),
      ),
    );
  }

  Widget _konusmaAlani() {
    final kamera = _kamera;
    final onizleme = kamera?.value.previewSize;
    final arama = _arama;
    final yazi = arama != null
        ? 'Aranıyor: ${arama.ad}'
        : (_dinliyor ? 'Dinliyorum...' : 'Konuşmak için dokun');

    return Semantics(
      button: true,
      label: arama != null
          ? 'Aranıyor: ${arama.ad}. Durdur'
          : (_dinliyor ? 'Dinliyorum. İptal et' : 'Konuş'),
      excludeSemantics: true,
      onTap: _konus,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _konus,
        child: Container(
          foregroundDecoration: BoxDecoration(
            border: Border.all(
              color: _dinliyor ? _sari : Colors.transparent,
              width: 8,
            ),
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (kamera != null && onizleme != null)
                FittedBox(
                  fit: BoxFit.cover,
                  clipBehavior: Clip.hardEdge,
                  child: SizedBox(
                    // Kamera boyutu yatay gelir, dikey ekran için çeviriyoruz.
                    width: onizleme.height,
                    height: onizleme.width,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        CameraPreview(kamera),
                        // Kutu önizlemeyle aynı kutuda, böylece kırpma ikisine de aynı uygulanır.
                        CustomPaint(
                          painter: _KutuCizer(_arama?.sonHedef),
                        ),
                      ],
                    ),
                  ),
                )
              else
                Center(
                  child: Text(
                    _kameraHatasi ?? 'Kamera açılıyor...',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 20),
                  ),
                ),
              Align(
                alignment: Alignment.bottomCenter,
                child: Container(
                  width: double.infinity,
                  color: Colors.black87,
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        arama != null
                            ? Icons.search
                            : (_dinliyor ? Icons.hearing : Icons.mic),
                        size: 48,
                        color: _sari,
                      ),
                      Text(
                        yazi,
                        style: const TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      if (arama != null && _gorulen.isNotEmpty)
                        Text(
                          'Görülen: $_gorulen',
                          style: const TextStyle(fontSize: 16),
                        )
                      else if (_sonDuyulan.isNotEmpty)
                        Text(
                          'Duyulan: $_sonDuyulan',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 16),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ModDugmesi extends StatelessWidget {
  const _ModDugmesi({
    required this.mod,
    required this.secili,
    required this.onTap,
  });

  final Mod mod;
  final bool secili;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final renk = secili ? Colors.black : Colors.white;
    return Semantics(
      button: true,
      selected: secili,
      label: mod.ad,
      excludeSemantics: true,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        child: Material(
          color: secili ? _sari : const Color(0xFF242424),
          borderRadius: BorderRadius.circular(18),
          child: InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  Icon(mod.ikon, size: 40, color: renk),
                  const SizedBox(width: 18),
                  Expanded(
                    child: Text(
                      mod.ad,
                      maxLines: 2,
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.bold,
                        color: renk,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Aranan eşyanın kutusunu kameranın üstüne çizer.
class _KutuCizer extends CustomPainter {
  _KutuCizer(this.hedef);

  final Tespit? hedef;

  @override
  void paint(Canvas canvas, Size size) {
    final t = hedef;
    if (t == null) return;
    final kutu = Rect.fromLTRB(
      t.sol * size.width,
      t.ust * size.height,
      t.sag * size.width,
      t.alt * size.height,
    );
    canvas.drawRect(
      kutu,
      Paint()
        ..color = _sari
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6,
    );
  }

  @override
  bool shouldRepaint(_KutuCizer eski) => eski.hedef != hedef;
}
