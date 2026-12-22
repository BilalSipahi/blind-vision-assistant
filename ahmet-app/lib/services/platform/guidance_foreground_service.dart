import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../logging/app_logger.dart';

/// Android kamera + mikrofon tipli ön plan servisinin Dart tarafı.
///
/// Servis açıkken ekran kilitlense veya başka uygulamaya geçilse de kamera,
/// engel uyarıları ve sesler sürer; bildirimde "Durdur" düğmesi vardır.
/// Android 14+ kuralı gereği yalnızca uygulama görünürken başlatılır.
/// iOS'ta karşılığı yoktur (iOS kilitliyken kamerayı kullandırmaz): her şey
/// sessizce `false` döner.
class GuidanceForegroundService {
  GuidanceForegroundService({MethodChannel? channel, bool? supported})
    : _channel =
          channel ?? const MethodChannel('com.blindvision/foreground_service'),
      isSupported = supported ?? Platform.isAndroid {
    if (isSupported) {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'onStoppedByUser') {
          _isRunning = false;
          log.info(_tag, 'Kullanıcı bildirimden durdurdu');
          if (!_stoppedByUser.isClosed) _stoppedByUser.add(null);
        }
      });
    }
  }

  static const String _tag = 'ÖnPlanServisi';

  final MethodChannel _channel;
  final bool isSupported;
  final StreamController<void> _stoppedByUser =
      StreamController<void>.broadcast();
  bool _isRunning = false;

  /// Son bilinen durum ([refreshRunning] ile platformdan yenilenir).
  bool get isRunning => _isRunning;

  /// Kullanıcı bildirimdeki "Durdur" düğmesine bastı.
  Stream<void> get stoppedByUser => _stoppedByUser.stream;

  /// Yalnızca izni verilmiş türlerle başlatır. İstek gönderildiyse `true`.
  Future<bool> start({required bool camera, required bool microphone}) async {
    if (!isSupported || (!camera && !microphone)) return false;
    try {
      final ok =
          await _channel.invokeMethod<bool>('start', <String, dynamic>{
            'camera': camera,
            'microphone': microphone,
          }) ??
          false;
      if (!ok) log.warning(_tag, 'Ön plan servisi başlatılamadı');
      return ok;
    } catch (e, st) {
      log.warning(_tag, 'Ön plan servisi başlatılamadı', e, st);
      return false;
    }
  }

  /// Servis gerçekten ön planda mı? (`startForeground` reddedilmiş olabilir.)
  Future<bool> refreshRunning() async {
    if (!isSupported) return false;
    try {
      _isRunning = await _channel.invokeMethod<bool>('isRunning') ?? false;
    } catch (e, st) {
      log.warning(_tag, 'Servis durumu okunamadı', e, st);
      _isRunning = false;
    }
    return _isRunning;
  }

  Future<void> stop() async {
    if (!isSupported) return;
    _isRunning = false;
    try {
      await _channel.invokeMethod<void>('stop');
    } catch (e, st) {
      log.warning(_tag, 'Ön plan servisi durdurulamadı', e, st);
    }
  }

  Future<void> dispose() async {
    await stop();
    await _stoppedByUser.close();
  }
}
