import 'dart:async';

import 'package:flutter_tts/flutter_tts.dart';
import 'package:speech_to_text/speech_to_text.dart';

/// Türkçe Metinden Sese (TTS) ve Bas-Konuş Sesten Metne (STT) servisi.
///
/// Öncelik yönetimi:
/// - Acil engel uyarıları (`force: true`) mevcut konuşmayı anında keser.
/// - Bas-Konuş başlatıldığında TTS susturulur, böylece mikrofon kendi sesini dinlemez.
class VoiceAssistantService {
  VoiceAssistantService({
    FlutterTts? tts,
    SpeechToText? stt,
  })  : _tts = tts ?? FlutterTts(),
        _stt = stt ?? SpeechToText();

  final FlutterTts _tts;
  final SpeechToText _stt;

  bool _ttsInitialized = false;
  bool _sttAvailable = false;
  bool _isSpeaking = false;
  bool _isListening = false;

  bool get isSpeaking => _isSpeaking;
  bool get isListening => _isListening;
  bool get isSttAvailable => _sttAvailable;

  Future<void> initialize() async {
    try {
      await _tts.setLanguage('tr-TR');
      await _tts.setSpeechRate(0.54);
      await _tts.setVolume(1.0);
      await _tts.setPitch(1.0);

      _tts.setStartHandler(() => _isSpeaking = true);
      _tts.setCompletionHandler(() => _isSpeaking = false);
      _tts.setCancelHandler(() => _isSpeaking = false);
      _tts.setErrorHandler((_) => _isSpeaking = false);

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

  /// Türkçe metni seslendirir.
  /// [force] true ise devam eden konuşmayı anında kesip bu mesajı okur.
  Future<void> speak(String text, {bool force = false}) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty || !_ttsInitialized) return;

    // Mikrofon dinlerken sadece acil (`force`) uyarılar konuşabilir.
    if (_isListening && !force) return;

    if (force) {
      await stopSpeaking();
    } else if (_isSpeaking) {
      return;
    }

    try {
      _isSpeaking = true;
      await _tts.speak(trimmed);
    } catch (_) {
      _isSpeaking = false;
    }
  }

  Future<void> stopSpeaking() async {
    if (!_ttsInitialized) return;
    try {
      await _tts.stop();
    } catch (_) {}
    _isSpeaking = false;
  }

  /// Bas-Konuş Türkçe sesli dinlemeyi başlatır.
  /// Kullanıcı konuşmayı bitirdiğinde [onFinalResult] tetiklenir.
  Future<bool> startListening({
    required void Function(String recognizedText) onFinalResult,
    void Function(String partialText)? onPartialResult,
  }) async {
    if (!_sttAvailable) {
      // İzin sonradan verilmiş olabilir; tekrar dene.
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
    await stopListening();
    await stopSpeaking();
  }
}
