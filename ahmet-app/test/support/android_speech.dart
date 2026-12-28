import 'dart:async';
import 'dart:convert';

import 'package:blindvision/services/audio/on_device_speech.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tts/flutter_tts.dart';

/// `speech_to_text` eklentisinin Android tarafını olay sırasıyla taklit eder
/// (SpeechToTextPlugin.kt): hata, "bitti" bildiriminden SONRA gelir ve motor
/// nihai sonuçtan sonra da "dinliyor" kalır.
class AndroidSpeech {
  AndroidSpeech(this._messenger) {
    _messenger.setMockMethodCallHandler(_channel, _onCall);
  }

  static const MethodChannel _channel = MethodChannel('plugin.csdcorp.com/speech_to_text');
  final TestDefaultBinaryMessenger _messenger;

  bool listening = false;
  bool _resultSent = false;
  int micOpened = 0;
  Object? initializeOptions;

  Future<Object?> _onCall(MethodCall call) async {
    switch (call.method) {
      case 'initialize':
        initializeOptions = call.arguments;
        return true;
      case 'listen':
        if (listening) return false;
        micOpened++;
        _resultSent = false;
        await _setListening(true);
        return true;
      case 'stop' || 'cancel':
        if (!listening) return false;
        await _setListening(false);
        return true;
    }
    return null;
  }

  Future<void> _send(String method, Object? arguments) => _messenger.handlePlatformMessage(
    _channel.name,
    _channel.codec.encodeMethodCall(MethodCall(method, arguments)),
    (_) {},
  );

  Future<void> _setListening(bool value) async {
    if (listening == value) return;
    listening = value;
    await _send('notifyStatus', value ? 'listening' : 'notListening');
    if (!value) await _send('notifyStatus', _resultSent ? 'done' : 'doneNoResult');
  }

  /// `onError`: önce durum, hata bir sonraki sırada.
  Future<void> error(String code) async {
    await _setListening(false);
    await _send('notifyError', jsonEncode(<String, Object>{'errorMsg': code, 'permanent': true}));
  }

  Future<void> result(String words, {bool isFinal = true}) {
    _resultSent = true;
    return _send(
      'textRecognition',
      jsonEncode(<String, Object>{
        'resultType': isFinal ? 2 : 0,
        'alternates': <Object>[
          <String, Object>{'recognizedWords': words, 'confidence': 0.9},
        ],
      }),
    );
  }
}

class FakeTts implements FlutterTts {
  bool stopHangs = false;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #stop && stopHangs) return Completer<dynamic>().future;
    return invocation.isMethod && !invocation.memberName.toString().contains('Handler')
        ? Future<dynamic>.value(1)
        : null;
  }
}

class FakeOnDeviceChecker extends OnDeviceSpeechChecker {
  FakeOnDeviceChecker(this.status);

  OnDeviceSpeech status;
  @override
  Future<OnDeviceSpeech> check() async => status;
}
