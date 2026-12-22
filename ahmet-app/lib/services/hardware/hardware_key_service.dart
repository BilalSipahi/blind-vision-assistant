import 'dart:async';

import 'package:flutter/services.dart';
import '../logging/app_logger.dart';

/// Ekrana bakmadan (eyes-free) kullanım için Android donanım tuşu dinleyicisi.
///
/// Göğüs askısındaki telefonun **Ses Kısma (Volume Down)** veya kulaklık
/// medya tuşuna basıldığında Flutter tarafına `push_to_talk` olayı gönderir.
class HardwareKeyService {
  static const MethodChannel _channel =
      MethodChannel('com.blindvision/hardware_keys');

  final StreamController<String> _eventsController =
      StreamController<String>.broadcast();

  Stream<String> get events => _eventsController.stream;
  bool _initialized = false;

  void initialize() {
    if (_initialized) return;
    _initialized = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onHardwareTrigger') {
        final action = call.arguments?.toString() ?? 'push_to_talk';
        if (!_eventsController.isClosed) {
          _eventsController.add(action);
        }
      }
    });
  }

  /// Donanım ses tuşu yakalamayı açar/kapatır (kullanıcı isterse normal ses
  /// ayarına dönebilmesi için).
  Future<void> setVolumeKeyTriggerEnabled(bool enabled) async {
    try {
      await _channel.invokeMethod<void>(
        'setVolumeTriggerEnabled',
        <String, dynamic>{'enabled': enabled},
      );
    } catch (e, st) {
      log.warning('DonanımTuş', 'setVolumeKeyTriggerEnabled başarısız', e, st);
    }
  }

  Future<void> dispose() async {
    await _eventsController.close();
  }
}
