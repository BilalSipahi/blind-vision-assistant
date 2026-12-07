import 'dart:async';

import 'package:flutter_tts/flutter_tts.dart';
import 'package:speech_to_text/speech_to_text.dart';

/// Türkçe Metinden Sese (TTS) ve Bas-Konuş Sesten Metne (STT) servisi.
///
/// Tek-ses güvenilirliği için:
/// - Android `QUEUE_FLUSH` (0) modunda çalışır, eski cümleleri arkaya dizip çakıştırmaz.
/// - Her konuşmanın bitimini hem yerel `completionHandler` hem de emniyet zamanlayıcısı
///   ile izler; böylece `_isSpeaking` durumu asla kilitli kalmaz.
class VoiceAssistantService {
  VoiceAssistantService({
    FlutterTts? tts,
    SpeechToText? stt,
    this.onSpeechFinished,
  })  : _tts = tts ?? FlutterTts(),
        _stt = stt ?? SpeechToText();

  final FlutterTts _tts;
  final SpeechToText _stt;

  /// Konuşma tamamlandığında veya kesildiğinde [AudioCoordinator]'ı bilgilendirir.
  void Function()? onSpeechFinished;

  bool _ttsInitialized = false;
  bool _sttAvailable = false;
  bool _isSpeaking = false;
  bool _isListening = false;
  Timer? _speechWatchdog;

  bool get isSpeaking => _isSpeaking;
  bool get isListening => _isListening;
  bool get isSttAvailable => _sttAvailable;

  Future<void> initialize() async {
    try {
      await _tts.setLanguage('tr-TR');
      await _tts.setSpeechRate(0.54);
      await _tts.setVolume(1.0);
      await _tts.setPitch(1.0);
      try {
        await _tts.setQueueMode(0); // QUEUE_FLUSH: asla eski cümleyi arkaya dizme
      } catch (_) {}
      try {
        await _tts.awaitSpeakCompletion(false);
      } catch (_) {}

      _tts.setStartHandler(() {
        _isSpeaking = true;
      });
      _tts.setCompletionHandler(_markSpeechDone);
      _tts.setCancelHandler(_markSpeechDone);
      _tts.setErrorHandler((_) => _markSpeechDone());

      _ttsInitialized = true;
    } catch (_) {
      _ttsInitialized = false;
    }

    try {
      _sttAvailable = await _stt.initialize(
        onStatus: (status) {
          if (status == 'done' || status == 'notListening') {
            _isListening = false;
          }
        },
        onError: (_) {
          _isListening = false;
        },
      );
    } catch (_) {
      _sttAvailable = false;
    }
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
  Future<void> speak(String text, {bool force = false}) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty || !_ttsInitialized) return;

    if (_isListening && !force) return;

    if (force) {
      await stopSpeaking();
    } else if (_isSpeaking) {
      return;
    }

    try {
      _isSpeaking = true;
      _speechWatchdog?.cancel();
      // Emniyet zamanlayıcısı: OEM Android TTS bitiş olayı düşerse kilidi aç (kelime uzunluğuna göre 1.8s–6.5s)
      final estMs = (trimmed.length * 75 + 900).clamp(1800, 6500);
      _speechWatchdog = Timer(Duration(milliseconds: estMs), _markSpeechDone);
      await _tts.speak(trimmed);
    } catch (_) {
      _markSpeechDone();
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
    } catch (_) {}
    _isSpeaking = false;
  }

  /// Bas-Konuş Türkçe sesli dinlemeyi başlatır.
  Future<bool> startListening({
    required void Function(String recognizedText) onFinalResult,
    void Function(String partialText)? onPartialResult,
  }) async {
    if (!_sttAvailable) {
      try {
        _sttAvailable = await _stt.initialize();
      } catch (_) {
        _sttAvailable = false;
      }
    }
    if (!_sttAvailable) return false;

    await stopSpeaking();
    _isListening = true;

    try {
      await _stt.listen(
        listenOptions: SpeechListenOptions(
          listenMode: ListenMode.confirmation,
          partialResults: true,
        ),
        // ignore: deprecated_member_use
        localeId: 'tr_TR',
        // ignore: deprecated_member_use
        listenFor: const Duration(seconds: 8),
        // ignore: deprecated_member_use
        pauseFor: const Duration(seconds: 2),
        onResult: (result) {
          final words = result.recognizedWords.trim();
          if (result.finalResult) {
            _isListening = false;
            onFinalResult(words);
          } else if (onPartialResult != null && words.isNotEmpty) {
            onPartialResult(words);
          }
        },
      );
      return true;
    } catch (_) {
      _isListening = false;
      return false;
    }
  }

  Future<void> stopListening() async {
    if (!_isListening) return;
    try {
      await _stt.stop();
    } catch (_) {}
    _isListening = false;
  }

  Future<void> dispose() async {
    _speechWatchdog?.cancel();
    await stopListening();
    await stopSpeaking();
  }
}
