import 'package:flutter_tts/flutter_tts.dart';

class TtsService {
  final FlutterTts _tts = FlutterTts();
  bool _initialized = false;
  bool _isSpeaking = false;
  bool _isMuted = false;

  bool get isMuted => _isMuted;
  bool get isSpeaking => _isSpeaking;

  Future<void> initialize() async {
    if (_initialized) return;

    await _tts.setLanguage('tr-TR');
    await _tts.setSpeechRate(0.52);
    await _tts.setPitch(1.0);
    await _tts.setVolume(1.0);

    _tts.setStartHandler(() {
      _isSpeaking = true;
    });
    _tts.setCompletionHandler(() {
      _isSpeaking = false;
    });
    _tts.setCancelHandler(() {
      _isSpeaking = false;
    });
    _tts.setErrorHandler((_) {
      _isSpeaking = false;
    });

    _initialized = true;
  }

  void toggleMute() {
    _isMuted = !_isMuted;
    if (_isMuted) {
      _tts.stop();
      _isSpeaking = false;
    }
  }

  Future<void> speak(String text, {bool force = false}) async {
    if (!_initialized || _isMuted || text.trim().isEmpty) return;

    if (force) {
      await _tts.stop();
      _isSpeaking = true;
      await _tts.speak(text);
    } else if (!_isSpeaking) {
      _isSpeaking = true;
      await _tts.speak(text);
    }
  }

  Future<void> stop() async {
    _isSpeaking = false;
    await _tts.stop();
  }

  Future<void> dispose() async {
    await stop();
  }
}

