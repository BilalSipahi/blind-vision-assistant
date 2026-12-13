import 'dart:async';

import 'package:flutter/services.dart';

class BluetoothSensorState {
  const BluetoothSensorState({
    required this.distanceCm,
    required this.connected,
    required this.status,
  });

  static const BluetoothSensorState disconnected = BluetoothSensorState(
    distanceCm: -1,
    connected: false,
    status: 'Sensör bağlı değil',
  );

  final int distanceCm;
  final bool connected;
  final String status;

  bool get hasValidDistance => connected && distanceCm > 0;
}

class BluetoothSppService {
  static const EventChannel _eventChannel =
      EventChannel('com.example.blind_vision/bluetooth_distance');
  static const MethodChannel _methodChannel =
      MethodChannel('com.example.blind_vision/bluetooth_control');

  StreamSubscription<dynamic>? _subscription;
  final StreamController<BluetoothSensorState> _controller =
      StreamController<BluetoothSensorState>.broadcast();

  BluetoothSensorState _latest = BluetoothSensorState.disconnected;

  Stream<BluetoothSensorState> get stream => _controller.stream;
  BluetoothSensorState get latest => _latest;

  void startListening({String deviceName = 'BlindVision_ESP32'}) {
    _subscription?.cancel();
    _subscription = _eventChannel.receiveBroadcastStream(deviceName).listen(
      (dynamic event) {
        if (event is Map) {
          final state = BluetoothSensorState(
            distanceCm: (event['distanceCm'] as num?)?.toInt() ?? -1,
            connected: event['connected'] == true,
            status: (event['status'] as String?) ?? 'Sensör durumu bilinmiyor',
          );
          _latest = state;
          if (!_controller.isClosed) {
            _controller.add(state);
          }
        }
      },
      onError: (_) {
        _latest = const BluetoothSensorState(
          distanceCm: -1,
          connected: false,
          status: 'Bluetooth kanalı hatası',
        );
        if (!_controller.isClosed) {
          _controller.add(_latest);
        }
      },
    );
  }

  Future<void> stopListening() async {
    await _subscription?.cancel();
    _subscription = null;
    try {
      await _methodChannel.invokeMethod<bool>('stop');
    } catch (_) {}
  }

  Future<void> dispose() async {
    await stopListening();
    await _controller.close();
  }
}

