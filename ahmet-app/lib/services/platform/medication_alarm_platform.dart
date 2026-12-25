import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../logging/app_logger.dart';

/// Telefonun alarmı gerçekten duyurup duyuramayacağı.
class AlarmHealth {
  const AlarmHealth({
    this.supported = true,
    this.volumePercent = 100,
    this.exactAlarms = true,
    this.notifications = true,
  });

  final bool supported;
  final int volumePercent;
  final bool exactAlarms;
  final bool notifications;
}

/// İlaç kaydının ve alarmın Android tarafı. Kayıt orada tutulur, çünkü alarm
/// uygulama kapalıyken veya telefon yeniden başladıktan sonra da çalmalıdır.
abstract interface class MedicationAlarmPlatform {
  /// Kayıtlı plan (JSON) ve o an çalan alarmın vakti (`morning` gibi).
  Future<({String? plan, String? ringingSlot})> load();

  /// Planı kaydeder ve alarmları yeniden kurar. Kaydedemezse hata fırlatır.
  Future<AlarmHealth> save(String planJson);

  /// Çalan alarmı susturur; içilmediyse 10 dakika sonra yeniden çalar.
  Future<void> silence();

  /// Yakın engel uyarısı duyulsun diye alarmı 1 dakika erteler.
  Future<void> defer();

  /// Alarm çalmaya başladı (`true`) / sustu (`false`).
  Stream<bool> get ringing;

  Future<void> dispose();
}

class MethodChannelMedicationAlarm implements MedicationAlarmPlatform {
  MethodChannelMedicationAlarm({MethodChannel? channel, bool? supported})
    : _channel = channel ?? const MethodChannel('com.blindvision/medication'),
      _supported = supported ?? Platform.isAndroid {
    if (_supported) {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'onRinging' && !_ringing.isClosed) {
          _ringing.add(call.arguments == true);
        }
      });
    }
  }

  static const String _tag = 'İlaçAlarmı';

  final MethodChannel _channel;
  final bool _supported;
  final StreamController<bool> _ringing = StreamController<bool>.broadcast();
  String? _unsupportedPlan;

  @override
  Stream<bool> get ringing => _ringing.stream;

  @override
  Future<({String? plan, String? ringingSlot})> load() async {
    if (!_supported) return (plan: _unsupportedPlan, ringingSlot: null);
    final map = await _channel.invokeMapMethod<String, Object?>('load');
    return (
      plan: map?['plan'] as String?,
      ringingSlot: map?['ringingSlot'] as String?,
    );
  }

  @override
  Future<AlarmHealth> save(String planJson) async {
    if (!_supported) {
      _unsupportedPlan = planJson;
      return const AlarmHealth(supported: false);
    }
    final map = await _channel.invokeMapMethod<String, Object?>(
      'save',
      <String, Object?>{'plan': planJson},
    );
    return AlarmHealth(
      volumePercent: map?['volumePercent'] as int? ?? 100,
      exactAlarms: map?['exactAlarms'] as bool? ?? true,
      notifications: map?['notifications'] as bool? ?? true,
    );
  }

  @override
  Future<void> silence() => _quietly('silence');

  @override
  Future<void> defer() => _quietly('defer');

  Future<void> _quietly(String method) async {
    if (!_supported) return;
    try {
      await _channel.invokeMethod<void>(method);
    } catch (e, st) {
      log.warning(_tag, '$method başarısız', e, st);
    }
  }

  @override
  Future<void> dispose() => _ringing.close();
}
