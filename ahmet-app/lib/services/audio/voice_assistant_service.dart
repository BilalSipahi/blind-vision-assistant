import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_tts/flutter_tts.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../logging/app_logger.dart';
import 'audio_types.dart';
import 'on_device_speech.dart';

/// Dinleme bitti: [words] en olası metin, [alternatives] tanıyıcının diğer
/// tahminleri (olasılık sırasıyla).
typedef ListeningEndedCallback =
    void Function(
      ListeningEndReason reason,
      String words,
      List<String> alternatives,
    );

/// Türkçe Metinden Sese (TTS) ve Bas-Konuş Sesten Metne (STT) servisi.
///
/// Tek-ses güvenilirliği için:
/// - Android `QUEUE_FLUSH` (0) modunda çalışır, eski cümleleri arkaya dizip çakıştırmaz.
/// - Her konuşmanın bitimini hem yerel `completionHandler` hem de emniyet zamanlayıcısı
///   ile izler; böylece `_isSpeaking` durumu asla kilitli kalmaz.
/// - Her dinleme oturumu (sonuç, sessizlik, hata, iptal, zaman aşımı) tek bir
///   noktadan ve yalnızca bir kez kapanır; `onEnded` tam olarak bir kez çağrılır.
class VoiceAssistantService {
  VoiceAssistantService({
    FlutterTts? tts,
    SpeechToText? stt,
    this.onSpeechFinished,
    this.ttsRetryInterval = const Duration(seconds: 10),
    this._onDeviceChecker = const OnDeviceSpeechChecker(),
  })  : _tts = tts ?? FlutterTts(),
        _stt = stt ?? SpeechToText();

  static const String _tag = 'Konuşma';

  final FlutterTts _tts;
  final SpeechToText _stt;

  /// Fısıltı modunda sesin gücü; yanındaki değil, telefonu tutan duysun.
  static const double quietVolume = 0.25;
  bool _isQuiet = false;
  final OnDeviceSpeechChecker _onDeviceChecker;

  /// Son öğrenilen durum; `null` = henüz sorulmadı.
  OnDeviceSpeech? _onDevice;
  OnDeviceSpeech? get onDeviceSpeech => _onDevice;

  /// Kullanıcı, sesinin internetteki konuşma hizmetine gitmesine izin verdi mi?
  /// Telefon kendi içinde tanıyabiliyorsa izin verilmiş olsa da kullanılmaz.
  bool allowOnlineSpeech = false;

  /// Dinlemek için önce kullanıcının izni gerekiyor.
  bool get needsOnlineConsent =>
      !allowOnlineSpeech && _onDevice == OnDeviceSpeech.unavailable;

  /// Durumu yeniden sorar (dil paketi sonradan yüklenmiş olabilir).
  Future<OnDeviceSpeech> refreshOnDeviceSpeech() async =>
      _onDevice = await _onDeviceChecker.check();

  /// STT motorunun bir oturumda en fazla dinleyeceği süre.
  static const Duration listenFor = Duration(seconds: 9);

  /// Kullanıcı konuşmaya başlayana kadar tanınan süre. Eklenti sessizliği
  /// dinleme başından saydığı için kısa tutulursa geç başlayan kesilir.
  static const Duration pauseBeforeSpeech = Duration(seconds: 5);

  /// Konuşma başladıktan sonra cümlenin bittiği sayılan sessizlik.
  static const Duration pauseAfterSpeech = Duration(seconds: 2);

  /// Motor hiçbir bitiş olayı göndermezse oturumu kapatan emniyet payı.
  static const Duration _listenWatchdogMargin = Duration(seconds: 3);

  /// `notListening` veya kullanıcı durdurması sonrası nihai sonucu bekleme süresi.
  static const Duration _finalResultGrace = Duration(milliseconds: 2000);

  /// Konuşma tamamlandığında veya kesildiğinde [AudioCoordinator]'ı bilgilendirir.
  void Function()? onSpeechFinished;

  bool _ttsInitialized = false;
  bool _sttAvailable = false;
  bool _isSpeaking = false;
  bool _isListening = false;
  Timer? _speechWatchdog;

  // Dinleme oturumu durumu (tek kapanış noktası: [_finishListening]).
  bool _listenSessionOpen = false;
  bool _userStoppedListening = false;
  String _lastHeardWords = '';
  List<String> _lastAlternatives = const <String>[];
  Timer? _listenWatchdog;
  ListeningEndedCallback? _onListeningEnded;

  bool get isSpeaking => _isSpeaking;
  bool get isListening => _isListening;
  bool get isSttAvailable => _sttAvailable;
  bool get isTtsAvailable => _ttsInitialized;

  /// Başlatılamayan TTS en sık bu aralıkla yeniden denenir.
  final Duration ttsRetryInterval;
  DateTime? _lastTtsInitAt;

  /// Bitiş olayını kaçıran cihazlarda konuşmanın bitmiş sayılacağı süre.
  /// Metinle orantılıdır: sabit bir üst sınır, uzun cümle sürerken kanalı boş
  /// gösterir ve sıradaki anons cümleyi yarıda keserdi.
  static Duration estimateSpeechDuration(String text) =>
      Duration(milliseconds: math.max(1800, text.length * 75 + 900));

  Future<void> initialize() async {
    await _initializeTts();
    try {
      _sttAvailable = await _initializeStt();
    } catch (e) {
      log.warning(_tag, 'Konuşma tanıma başlatılamadı', e);
      _sttAvailable = false;
    }
  }

  Future<void> _initializeTts() async {
    _lastTtsInitAt = DateTime.now();
    try {
      final language = await _tts.setLanguage('tr-TR');
      if (language == 0) {
        log.warning(_tag, 'Telefonda Türkçe ses paketi yok');
      }
      await _tts.setSpeechRate(0.58);
      await _tts.setVolume(1.0);
      await _tts.setPitch(1.0);
      try {
        await _tts.setQueueMode(0); // QUEUE_FLUSH: asla eski cümleyi arkaya dizme
      } catch (e) {
        log.warning(_tag, 'TTS kuyruk modu ayarlanamadı', e);
      }
      try {
        await _tts.awaitSpeakCompletion(false);
      } catch (e) {
        log.warning(_tag, 'TTS bekleme modu ayarlanamadı', e);
      }

      _tts.setStartHandler(() {
        _isSpeaking = true;
      });
      _tts.setCompletionHandler(_markSpeechDone);
      // İptal olayı yalnızca bizim stop() çağrımızdan veya QUEUE_FLUSH ile
      // yeni cümlenin eskisini silmesinden gelir. Bu olay eşzamansız geldiği için
      // yeni başlayan cümleyi yanlışlıkla "bitti" saymasın diye yok sayılır;
      // durumu [stopSpeaking] zaten sıfırlar.
      _tts.setCancelHandler(() {});
      _tts.setErrorHandler((message) {
        log.warning(_tag, 'TTS hata verdi', message);
        _markSpeechDone();
      });

      _ttsInitialized = true;
    } catch (e) {
      log.warning(_tag, 'TTS başlatılamadı', e);
      _ttsInitialized = false;
    }
  }

  /// Açılışta hazır olmayan TTS motoru sonradan gelebilir; uygulama yeniden
  /// başlatılana kadar sessiz kalmasın.
  Future<void> _retryTtsIfNeeded() async {
    final last = _lastTtsInitAt;
    if (_ttsInitialized || last == null) return;
    if (DateTime.now().difference(last) < ttsRetryInterval) return;
    await _initializeTts();
  }

  Future<bool> _initializeStt() {
    return _stt.initialize(
      onStatus: _handleSttStatus,
      onError: _handleSttError,
    );
  }

  void _markSpeechDone() {
    _speechWatchdog?.cancel();
    _speechWatchdog = null;
    if (_isSpeaking) {
      _isSpeaking = false;
      onSpeechFinished?.call();
    }
  }

  /// Türkçe metni seslendirir.
  /// [force] true ise mevcut konuşmayı anında durdurup yalnızca bu metni okur.
  ///
  /// TTS motoru yoksa veya metni reddederse [SpeakOutcome.unavailable] döner;
  /// çağıran taraf bu durumda bip + titreşim yedeğini çalmalıdır.
  ///
  /// [quiet] cümleyi kısık sesle söyler (fısıltı modunda para tutarı).
  Future<SpeakOutcome> speak(String text, {bool force = false, bool quiet = false}) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return SpeakOutcome.skippedBusy;
    await _retryTtsIfNeeded();
    if (!_ttsInitialized) return SpeakOutcome.unavailable;

    if (_isListening && !force) return SpeakOutcome.skippedBusy;

    if (force) {
      await stopSpeaking();
    } else if (_isSpeaking) {
      return SpeakOutcome.skippedBusy;
    }

    try {
      _isSpeaking = true;
      _speechWatchdog?.cancel();
      // Emniyet zamanlayıcısı: OEM Android TTS bitiş olayı düşerse kilidi aç.
      _speechWatchdog = Timer(estimateSpeechDuration(trimmed), _markSpeechDone);
      if (quiet != _isQuiet) {
        await _tts.setVolume(quiet ? quietVolume : 1.0);
        _isQuiet = quiet;
      }
      final result = await _tts.speak(trimmed);
      // flutter_tts başarıda 1 döner; 0 metnin motor tarafından reddedildiği anlamına gelir.
      if (result == 0) {
        log.warning(_tag, 'TTS metni reddetti (${trimmed.length} karakter)');
        _markSpeechDone();
        return SpeakOutcome.unavailable;
      }
      return SpeakOutcome.started;
    } catch (e) {
      log.warning(_tag, 'TTS konuşamadı', e);
      _markSpeechDone();
      return SpeakOutcome.unavailable;
    }
  }

  Future<void> stopSpeaking() async {
    _speechWatchdog?.cancel();
    _speechWatchdog = null;
    if (!_ttsInitialized) {
      _isSpeaking = false;
      return;
    }
    try {
      await _tts.stop();
    } catch (e) {
      log.warning(_tag, 'TTS durdurulamadı', e);
    }
    _isSpeaking = false;
  }

  /// Bas-Konuş Türkçe sesli dinlemeyi başlatır.
  ///
  /// `true` dönerse oturum açılmıştır ve [onEnded] **tam olarak bir kez**
  /// çağrılacaktır. `false` dönerse oturum hiç açılmamıştır ve [onEnded]
  /// çağrılmaz; çağıran taraf bunu [ListeningEndReason.startFailed] olarak ele alır.
  Future<bool> startListening({
    required ListeningEndedCallback onEnded,
    void Function(String partialText)? onPartialResult,
  }) async {
    if (_listenSessionOpen) {
      await cancelListening();
    }

    if (!_sttAvailable) {
      try {
        _sttAvailable = await _initializeStt();
      } catch (e) {
        log.warning(_tag, 'Konuşma tanıma yeniden başlatılamadı', e);
        _sttAvailable = false;
      }
    }
    if (!_sttAvailable) return false;
    if (_onDevice == null || needsOnlineConsent) await refreshOnDeviceSpeech();
    if (needsOnlineConsent) return false;

    await stopSpeaking();
    _isListening = true;
    _listenSessionOpen = true;
    _userStoppedListening = false;
    _lastHeardWords = '';
    _lastAlternatives = const <String>[];
    _onListeningEnded = onEnded;
    _armListenWatchdog(listenFor + _listenWatchdogMargin);

    try {
      await _stt.listen(
        listenOptions: SpeechListenOptions(
          listenMode: ListenMode.confirmation,
          partialResults: true,
          onDevice: _onDevice != OnDeviceSpeech.unavailable,
        ),
        // ignore: deprecated_member_use
        localeId: 'tr_TR',
        // ignore: deprecated_member_use
        listenFor: listenFor,
        // ignore: deprecated_member_use
        pauseFor: pauseBeforeSpeech,
        onResult: (result) {
          if (!_listenSessionOpen) return;
          final words = result.recognizedWords.trim();
          if (words.isNotEmpty) {
            if (_lastHeardWords.isEmpty && !result.finalResult) {
              _shortenPauseAfterSpeechStarted();
            }
            _lastHeardWords = words;
            _lastAlternatives = <String>[
              for (final a in result.alternates.skip(1))
                if (a.recognizedWords.trim().isNotEmpty)
                  a.recognizedWords.trim(),
            ];
          }
          if (result.finalResult) {
            _finishListening(_reasonForWords(_lastHeardWords));
          } else if (onPartialResult != null && words.isNotEmpty) {
            onPartialResult(words);
          }
        },
      );
      return true;
    } catch (e) {
      log.warning(_tag, 'Dinleme başlatılamadı', e);
      _closeListeningSession();
      return false;
    }
  }

  void _shortenPauseAfterSpeechStarted() {
    try {
      _stt.changePauseFor(pauseAfterSpeech);
    } catch (e) {
      log.warning(_tag, 'Sessizlik süresi değiştirilemedi', e);
    }
  }

  /// Kullanıcı dinlemeyi bitirdi ("bitti, işle"): söylenen varsa işlenir,
  /// hiçbir şey söylenmediyse oturum [ListeningEndReason.cancelled] ile kapanır.
  ///
  /// Açık bir oturum yoksa `false` döner.
  Future<bool> stopListening() async {
    if (!_listenSessionOpen) return false;
    _userStoppedListening = true;
    try {
      await _stt.stop();
    } catch (e) {
      log.warning(_tag, 'Dinleme durdurulamadı', e);
      _finishListening(_reasonForWords(_lastHeardWords));
      return true;
    }
    // stop() nihai sonucu gönderir; gelmezse kısa süre sonra oturumu kendimiz kapatırız.
    if (_listenSessionOpen) _armListenWatchdog(_finalResultGrace);
    return true;
  }

  /// Dinlemeyi sonuç beklemeden iptal eder ([ListeningEndReason.cancelled]).
  Future<void> cancelListening() async {
    if (!_listenSessionOpen) return;
    _finishListening(ListeningEndReason.cancelled);
    try {
      await _stt.cancel();
    } catch (e) {
      log.warning(_tag, 'Dinleme iptal edilemedi', e);
    }
  }

  void _handleSttStatus(String status) {
    if (!_listenSessionOpen) return;
    if (status == SpeechToText.doneStatus) {
      _finishListening(_reasonForWords(_lastHeardWords));
    } else if (status == SpeechToText.notListeningStatus) {
      // Mikrofon kapandı; nihai sonuç birazdan gelebilir. Gelmezse oturumu kapat.
      _armListenWatchdog(_finalResultGrace);
    }
  }

  void _handleSttError(SpeechRecognitionError error) {
    if (!_listenSessionOpen) return;
    log.warning(_tag, 'Konuşma tanıma hatası: ${error.errorMsg} (kalıcı: ${error.permanent})');
    if (error.errorMsg.startsWith('error_language_') &&
        _onDevice != OnDeviceSpeech.unavailable) {
      // Tanıyıcı telefonda ama Türkçesi yok: internete sessizce geçilmez.
      _onDevice = OnDeviceSpeech.unavailable;
      _finishListening(
        needsOnlineConsent
            ? ListeningEndReason.onDeviceUnavailable
            : ListeningEndReason.error,
      );
      return;
    }
    final isSilence = error.errorMsg == 'error_no_match' ||
        error.errorMsg == 'error_speech_timeout';
    if (_lastHeardWords.isNotEmpty) {
      _finishListening(ListeningEndReason.result);
    } else if (isSilence) {
      _finishListening(
        _userStoppedListening
            ? ListeningEndReason.cancelled
            : ListeningEndReason.noSpeech,
      );
    } else {
      _finishListening(ListeningEndReason.error);
    }
  }

  ListeningEndReason _reasonForWords(String words) {
    if (words.isNotEmpty) return ListeningEndReason.result;
    return _userStoppedListening
        ? ListeningEndReason.cancelled
        : ListeningEndReason.noSpeech;
  }

  void _armListenWatchdog(Duration after) {
    _listenWatchdog?.cancel();
    _listenWatchdog = Timer(after, () {
      if (!_listenSessionOpen) return;
      final reason = _lastHeardWords.isNotEmpty
          ? ListeningEndReason.result
          : (_userStoppedListening
              ? ListeningEndReason.cancelled
              : ListeningEndReason.timeout);
      _finishListening(reason);
      unawaited(_stt.cancel().catchError((Object e) {
        log.warning(_tag, 'Zaman aşımında dinleme iptal edilemedi', e);
      }));
    });
  }

  /// Dinleme oturumunun TEK kapanış noktası. Birden çok kez çağrılsa da
  /// [_onListeningEnded] yalnızca ilk çağrıda tetiklenir.
  void _finishListening(ListeningEndReason reason) {
    if (!_listenSessionOpen) return;
    final hasResult = reason == ListeningEndReason.result;
    final words = hasResult ? _lastHeardWords : '';
    final alternatives = hasResult ? _lastAlternatives : const <String>[];
    final callback = _onListeningEnded;
    _closeListeningSession();
    callback?.call(reason, words, alternatives);
  }

  void _closeListeningSession() {
    _listenSessionOpen = false;
    _isListening = false;
    _onListeningEnded = null;
    _listenWatchdog?.cancel();
    _listenWatchdog = null;
  }

  Future<void> dispose() async {
    _speechWatchdog?.cancel();
    await cancelListening();
    await stopSpeaking();
  }
}
