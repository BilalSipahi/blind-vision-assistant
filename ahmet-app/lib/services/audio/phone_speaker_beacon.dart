import 'package:flutter/services.dart';

import '../logging/app_logger.dart';

/// Düşen telefonun bulucu sesini, kulaklık bağlı olsa da telefonun kendi
/// hoparlöründen çalar (yalnızca Android).
class PhoneSpeakerBeacon {
  const PhoneSpeakerBeacon();

  static const MethodChannel channel = MethodChannel('com.blindvision/beacon');

  /// [wav] her [period]'da bir çalar. Çalınamazsa `false`: normal kanal kullanılır.
  Future<bool> start(Uint8List wav, Duration period) async {
    try {
      return await channel
              .invokeMethod<bool>('start', <String, Object>{'wav': wav, 'periodMs': period.inMilliseconds})
              .timeout(const Duration(seconds: 1)) ??
          false;
    } catch (e) {
      log.warning('3BSes', 'Bulucu ses telefon hoparlöründen çalınamadı', e);
      return false;
    }
  }

  Future<void> stop() async {
    try {
      await channel.invokeMethod<void>('stop');
    } catch (e) {
      log.warning('3BSes', 'Bulucu ses durdurulamadı', e);
    }
  }
}
