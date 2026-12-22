import 'dart:async';

import 'package:flutter/services.dart';
import '../logging/app_logger.dart';

/// Dahili telefon ivmeölçerinden gelen olaylar (Düşme Bulucu & Eline Alma).
enum DeviceSensorEventType {
  dropDetected,
  pickedUp,
}

class DeviceSensorEvent {
  const DeviceSensorEvent({
    required this.type,
    this.impactG = 0.0,
  });

  final DeviceSensorEventType type;
  final double impactG;
}

/// Android `NativeDeviceSensorsBridge` üzerinden düşme algılama akışını dinler.
class DeviceSensorsService {
  static const EventChannel _streamChannel =
      EventChannel('com.blindvision/device_sensors');
  static const MethodChannel _controlChannel =
      MethodChannel('com.blindvision/device_sensors_control');

  final StreamController<DeviceSensorEvent> _eventController =
      StreamController<DeviceSensorEvent>.broadcast();

  StreamSubscription<dynamic>? _sub;

  Stream<DeviceSensorEvent> get events => _eventController.stream;

  void start() {
    if (_sub != null) return;
    try {
      _sub = _streamChannel.receiveBroadcastStream().listen(
        (dynamic raw) {
          if (raw is! Map) return;
          final type = raw['type']?.toString();
          if (type == 'drop_detected') {
            final impactG = (raw['impactG'] as num?)?.toDouble() ?? 0.0;
            if (!_eventController.isClosed) {
              _eventController.add(
                DeviceSensorEvent(
                  type: DeviceSensorEventType.dropDetected,
                  impactG: impactG,
                ),
              );
            }
          } else if (type == 'picked_up') {
            if (!_eventController.isClosed) {
              _eventController.add(
                const DeviceSensorEvent(type: DeviceSensorEventType.pickedUp),
              );
            }
          }
        },
        onError: (_) {},
      );
    } catch (e, st) {
      log.warning('CihazSensör', 'start başarısız', e, st);
    }
  }

  Future<void> acknowledgePickup() async {
    try {
      await _controlChannel.invokeMethod<void>('acknowledgePickup');
    } catch (e, st) {
      log.warning('CihazSensör', 'acknowledgePickup başarısız', e, st);
    }
  }

  Future<void> dispose() async {
    await _sub?.cancel();
    _sub = null;
    try {
      await _controlChannel.invokeMethod<void>('stop');
    } catch (e, st) {
      log.warning('CihazSensör', 'dispose başarısız', e, st);
    }
    await _eventController.close();
  }
}
