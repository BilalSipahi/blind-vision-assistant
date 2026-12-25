import 'dart:io';

import 'package:flutter/services.dart';

import '../logging/app_logger.dart';

/// Türkçe konuşma telefonun içinde tanınabiliyor mu?
enum OnDeviceSpeech {
  ready,

  /// Tanıyıcı telefonda ama Türkçe olup olmadığı ancak denenince belli olur.
  unknown,

  /// Yalnızca internetteki hizmetle çalışır.
  unavailable,
}

/// Konuşma eklentisi, telefonda tanıma yoksa "yalnızca cihazda" ayarına rağmen
/// sessizce internetli tanıyıcıya döner. Bu yüzden dinlemeden önce sorulur.
class OnDeviceSpeechChecker {
  const OnDeviceSpeechChecker({this._channel = const MethodChannel('com.blindvision/speech')});

  final MethodChannel _channel;

  Future<OnDeviceSpeech> check() async {
    // iOS tanıyıcısı "yalnızca cihazda" ayarına uyar, uyamazsa hata verir.
    if (Platform.isIOS) return OnDeviceSpeech.unknown;
    try {
      final status = await _channel.invokeMethod<String>('onDeviceStatus').timeout(const Duration(seconds: 3));
      log.info('Konuşma', 'Telefonda Türkçe tanıma: $status');
      return switch (status) {
        'installed' => OnDeviceSpeech.ready,
        'unknown' => OnDeviceSpeech.unknown,
        _ => OnDeviceSpeech.unavailable,
      };
    } catch (e) {
      log.warning('Konuşma', 'Telefonda tanıma durumu öğrenilemedi', e);
      return OnDeviceSpeech.unavailable;
    }
  }
}
