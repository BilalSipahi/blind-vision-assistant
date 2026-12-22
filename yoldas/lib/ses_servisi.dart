import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:speech_to_text/speech_to_text.dart';

/// Konuşma, dinleme ve titreşim tek yerde.
class SesServisi {
  final _tts = FlutterTts();
  final _stt = SpeechToText();

  /// Android'de MainActivity.kt içindeki gerçek titreşim kanalı.
  static const _titresim = MethodChannel('yoldas/titresim');

  bool _sttHazir = false;
  Completer<void>? _dinleme;
  String _duyulan = '';

  /// Telefonda Türkçe ses yüklü mü? hazirla() sonrası doğru değeri taşır.
  bool turkceSesVar = true;

  Future<void> hazirla() async {
    try {
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        await _tts.setSharedInstance(true);
      }
      // speak() konuşma bitince dönsün. Aşama 1'de "söyle, sonra dinle" sırası için gerekli.
      await _tts.awaitSpeakCompletion(true);
      final varMi = await _tts.isLanguageAvailable('tr-TR');
      // Bazı ses motorları "var mı" sorusuna yanlışlıkla hayır der,
      // bu yüzden dili ayarlamayı da deniyoruz (başarılıysa 1 döner).
      final ayarlandi = await _tts.setLanguage('tr-TR');
      turkceSesVar = varMi == true || ayarlandi == 1;
      // Türkçe yoksa en azından uyarıyı anlaşılır bir dilde söyleyebilelim.
      if (!turkceSesVar) await _tts.setLanguage('en-US');
      await _tts.setSpeechRate(0.5);
    } catch (e) {
      debugPrint('TTS hazırlanamadı: $e');
    }
  }

  /// Konuşur ve konuşma bitince döner.
  /// Bazı cihazlarda "bitti" bilgisi gelmeyebilir, bu yüzden metnin
  /// uzunluğuna göre bir üst süre koyuyoruz; uygulama asla takılı kalmaz.
  Future<void> soyle(String metin) async {
    try {
      await _tts.stop();
      final ustSure = Duration(milliseconds: 4000 + metin.length * 120);
      await _tts.speak(metin).timeout(ustSure, onTimeout: () => null);
    } catch (e) {
      debugPrint('Konuşulamadı: $e');
    }
  }

  /// [kez] kadar ayrı ayrı sayılabilen titreşim.
  Future<void> titret(int kez) async {
    for (var i = 0; i < kez; i++) {
      if (i > 0) await Future<void>.delayed(const Duration(milliseconds: 350));
      await _tekTitresim();
    }
  }

  /// Eşya ararken kullanılan kısa "tık" titreşimi. Beklemeden döner.
  Future<void> nabiz() => _tekTitresim(sure: 50, bekle: false);

  Future<void> _tekTitresim({int sure = 200, bool bekle = true}) async {
    try {
      final oldu = await _titresim.invokeMethod<bool>('titret', {'sure': sure});
      if (oldu == true) {
        // Titreşim bitene kadar bekle ki aralar eşit olsun ve sayılabilsin.
        if (bekle) await Future<void>.delayed(Duration(milliseconds: sure));
        return;
      }
    } on MissingPluginException {
      // iOS'ta bu kanal yok, aşağıdaki yedeğe geçiyoruz.
    } on PlatformException catch (e) {
      debugPrint('Titreşim: ${e.message}');
    }
    await HapticFeedback.heavyImpact();
  }

  /// Bir cümle dinler.
  /// Dönen değer: duyulan metin, hiçbir şey duyulmadıysa '',
  /// mikrofon ya da konuşma tanıma kullanılamıyorsa null.
  Future<String?> dinle() async {
    if (_dinleme != null) return '';
    final oturum = _dinleme = Completer<void>();
    _duyulan = '';

    try {
      await _tts.stop();
      if (!_sttHazir) {
        _sttHazir = await _stt.initialize(
          onStatus: (durum) {
            if (durum == SpeechToText.doneStatus) _gecikmeliBitir();
          },
          onError: (hata) {
            debugPrint('Konuşma tanıma: ${hata.errorMsg}');
            _bitir();
          },
        );
        if (!_sttHazir) return null;
      }
      if (oturum.isCompleted) return ''; // izin beklerken iptal edildi

      await titret(1);
      await _stt.listen(
        listenOptions: SpeechListenOptions(
          localeId: 'tr_TR',
          listenFor: const Duration(seconds: 8),
          pauseFor: const Duration(seconds: 3),
        ),
        onResult: (sonuc) {
          if (oturum.isCompleted) return;
          _duyulan = sonuc.recognizedWords;
          if (sonuc.finalResult) _bitir();
        },
      );
      await oturum.future.timeout(
        const Duration(seconds: 12),
        onTimeout: () {},
      );
      return _duyulan;
    } catch (e) {
      debugPrint('Dinlenemedi: $e');
      return null;
    } finally {
      if (_stt.isListening) await _stt.cancel();
      _dinleme = null;
    }
  }

  /// Platform bazen "bitti" bilgisini son sonuçtan hemen önce verir.
  /// Kısa bekleyip, yalnızca o anki oturumu bitiriyoruz.
  void _gecikmeliBitir() {
    final oturum = _dinleme;
    if (oturum == null) return;
    Future<void>.delayed(const Duration(milliseconds: 400), () {
      if (!oturum.isCompleted) oturum.complete();
    });
  }

  void _bitir() {
    final oturum = _dinleme;
    if (oturum != null && !oturum.isCompleted) oturum.complete();
  }

  Future<void> dinlemeyiIptalEt() async {
    _duyulan = '';
    _bitir();
    if (_stt.isListening) await _stt.cancel();
  }

  Future<void> sustur() => _tts.stop();
}
