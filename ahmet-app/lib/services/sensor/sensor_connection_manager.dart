import 'dart:async';

import 'package:flutter/services.dart';

import '../../core/engines/ultrasonic_filter.dart';
import '../../core/models/sensor_reading.dart';
import 'sensor_connection_state.dart';

/// ESP32 + JSN-SR04T sensörü için USB-OTG Kablolu Serial, Klasik Bluetooth SPP
/// ve Simülasyon (Sensörsüz Telefon) kanallarını birbirinden bağımsız yöneten servis.
///
/// - Sensör alınmadan önce varsayılan olarak "Yalnızca Telefon Kamerası" modunda
///   hatasız çalışır; istenirse Simülasyon sürgüsüyle 25–450 cm arası canlı test edilir.
/// - Donanım eklendiğinde USB Kablo ve Bluetooth SPP **ayrı ayrı** açılıp kapatılabilir.
/// - İkisi birden açıksa öncelik sıfır gecikmeli USB kablodadır; kablo çıkarsa
///   otomatik olarak Bluetooth kanalına geçer.
class SensorConnectionManager {
  SensorConnectionManager({
    UltrasonicFilter? usbFilter,
    UltrasonicFilter? bluetoothFilter,
    this.enablePlatformChannels = true,
  })  : _usbFilter = usbFilter ?? UltrasonicFilter(),
        _bluetoothFilter = bluetoothFilter ?? UltrasonicFilter();

  static const MethodChannel _controlChannel =
      MethodChannel('com.blindvision/sensor_control');
  static const EventChannel _streamChannel =
      EventChannel('com.blindvision/sensor_stream');

  final UltrasonicFilter _usbFilter;
  final UltrasonicFilter _bluetoothFilter;
  final bool enablePlatformChannels;

  final StreamController<SensorReading> _readingController =
      StreamController<SensorReading>.broadcast();
  final StreamController<SensorConnectionState> _stateController =
      StreamController<SensorConnectionState>.broadcast();

  StreamSubscription<dynamic>? _nativeSub;
  Timer? _simulationTimer;

  SensorConnectionState _state = const SensorConnectionState();
  DateTime? _lastUsbPacketAt;

  SensorConnectionState get state => _state;
  SensorReading? get latestReading => _state.latestReading;
  Stream<SensorReading> get readingStream => _readingController.stream;
  Stream<SensorConnectionState> get stateStream => _stateController.stream;

  void initialize() {
    if (!enablePlatformChannels) return;
    _nativeSub?.cancel();
    _nativeSub = _streamChannel.receiveBroadcastStream().listen(
      (dynamic event) {
        if (event is Map) {
          handleNativeEvent(Map<String, dynamic>.from(event));
        }
      },
      onError: (_) {},
    );
  }

  /// USB-OTG Kablolu bağlantıyı Bluetooth'tan bağımsız açar/kapatır.
  Future<void> setUsbEnabled(bool enabled) async {
    _usbFilter.reset();
    _updateState(
      _state.copyWith(
        usbEnabled: enabled,
        usbConnected: enabled ? _state.usbConnected : false,
        usbStatus: enabled
            ? 'USB kablo bekleniyor...'
            : 'USB kablolu bağlantı kapalı',
        activeSource: _resolveActiveSource(usbEnabled: enabled),
        clearReading: !enabled && _state.activeSource == SensorSource.usbSerial,
      ),
    );

    if (!enablePlatformChannels) return;
    try {
      await _controlChannel.invokeMethod<void>(
        enabled ? 'startUsb' : 'stopUsb',
      );
    } catch (_) {}
  }

  /// Klasik Bluetooth SPP bağlantısını USB kablodan bağımsız açar/kapatır.
  Future<void> setBluetoothEnabled(
    bool enabled, {
    String? deviceName,
  }) async {
    _bluetoothFilter.reset();
    final targetName = deviceName ?? _state.bluetoothDeviceName;
    _updateState(
      _state.copyWith(
        bluetoothEnabled: enabled,
        bluetoothConnected: enabled ? _state.bluetoothConnected : false,
        bluetoothDeviceName: targetName,
        bluetoothStatus: enabled
            ? "'$targetName' aranıyor..."
            : 'Bluetooth SPP kapalı',
        activeSource: _resolveActiveSource(bluetoothEnabled: enabled),
        clearReading:
            !enabled && _state.activeSource == SensorSource.bluetoothSpp,
      ),
    );

    if (!enablePlatformChannels) return;
    try {
      await _controlChannel.invokeMethod<void>(
        enabled ? 'startBluetooth' : 'stopBluetooth',
        enabled ? <String, dynamic>{'deviceName': targetName} : null,
      );
    } catch (_) {}
  }

  /// Donanım olmadan telefon üzerinde JSN-SR04T mesafe testi için Simülasyon modu.
  void setSimulationEnabled(bool enabled) {
    _simulationTimer?.cancel();
    _simulationTimer = null;

    if (!enabled) {
      _updateState(
        _state.copyWith(
          simulationEnabled: false,
          activeSource: _resolveActiveSource(simulationEnabled: false),
          clearReading: _state.activeSource == SensorSource.simulation,
        ),
      );
      return;
    }

    _updateState(
      _state.copyWith(
        simulationEnabled: true,
        activeSource: _resolveActiveSource(simulationEnabled: true),
      ),
    );
    _emitSimulatedSample();
    _simulationTimer = Timer.periodic(
      const Duration(milliseconds: 350),
      (_) => _emitSimulatedSample(),
    );
  }

  void setSimulatedDistanceCm(int cm) {
    final clamped = cm.clamp(25, 450);
    _updateState(_state.copyWith(simulatedCm: clamped));
    if (_state.simulationEnabled) {
      _emitSimulatedSample();
    }
  }

  void _emitSimulatedSample() {
    // Gerçek USB veya Bluetooth bağlıysa simülasyon onları ezmez.
    if (_state.usbConnected || _state.bluetoothConnected) return;
    final reading = SensorReading(
      rawCm: _state.simulatedCm,
      filteredCm: _state.simulatedCm,
      source: SensorSource.simulation,
      timestamp: DateTime.now(),
      isValid: true,
    );
    _publishReading(reading);
  }

  /// Android Native EventChannel'dan (veya birim testlerinden) gelen paketi işler.
  void handleNativeEvent(Map<String, dynamic> event, {DateTime? now}) {
    final type = event['type']?.toString();
    final channel = event['channel']?.toString();
    final currentTime = now ?? DateTime.now();

    if (type == 'status') {
      final connected = event['connected'] == true;
      final message = event['message']?.toString() ?? '';
      if (channel == 'usb') {
        _updateState(
          _state.copyWith(
            usbConnected: connected,
            usbStatus: message,
            activeSource: _resolveActiveSource(usbConnected: connected),
          ),
        );
      } else if (channel == 'bluetooth') {
        _updateState(
          _state.copyWith(
            bluetoothConnected: connected,
            bluetoothStatus: message,
            activeSource: _resolveActiveSource(bluetoothConnected: connected),
          ),
        );
      }
      return;
    }

    if (type == 'line') {
      final line = event['line']?.toString();
      if (line == null || line.isEmpty) return;

      if (channel == 'usb' && _state.usbEnabled) {
        final reading = _usbFilter.processLine(
          line,
          source: SensorSource.usbSerial,
          timestamp: currentTime,
        );
        if (reading != null && reading.isValid) {
          _lastUsbPacketAt = currentTime;
          _publishReading(reading);
        }
      } else if (channel == 'bluetooth' && _state.bluetoothEnabled) {
        final reading = _bluetoothFilter.processLine(
          line,
          source: SensorSource.bluetoothSpp,
          timestamp: currentTime,
        );
        if (reading == null || !reading.isValid) return;

        // Çift kanal aktifken USB son 1.2 sn içinde taze veri gönderiyorsa
        // kablolu kanala öncelik ver; USB kesilirse otomatik Bluetooth devralır.
        final usbFresh = _state.usbEnabled &&
            _lastUsbPacketAt != null &&
            currentTime.difference(_lastUsbPacketAt!) <
                const Duration(milliseconds: 1200);
        if (!usbFresh) {
          _publishReading(reading);
        }
      }
    }
  }

  Future<List<String>> listPairedBluetoothDevices() async {
    if (!enablePlatformChannels) return const <String>[];
    try {
      final list = await _controlChannel
          .invokeMethod<List<dynamic>>('listPairedBluetooth');
      return list?.map((e) => e.toString()).toList() ?? const <String>[];
    } catch (_) {
      return const <String>[];
    }
  }

  Future<List<String>> listConnectedUsbDevices() async {
    if (!enablePlatformChannels) return const <String>[];
    try {
      final list =
          await _controlChannel.invokeMethod<List<dynamic>>('listUsbDevices');
      return list?.map((e) => e.toString()).toList() ?? const <String>[];
    } catch (_) {
      return const <String>[];
    }
  }

  void _publishReading(SensorReading reading) {
    _updateState(
      _state.copyWith(
        activeSource: reading.source,
        latestReading: reading,
      ),
    );
    if (!_readingController.isClosed) {
      _readingController.add(reading);
    }
  }

  SensorSource _resolveActiveSource({
    bool? usbEnabled,
    bool? usbConnected,
    bool? bluetoothEnabled,
    bool? bluetoothConnected,
    bool? simulationEnabled,
  }) {
    final uEn = usbEnabled ?? _state.usbEnabled;
    final uCon = usbConnected ?? _state.usbConnected;
    final bEn = bluetoothEnabled ?? _state.bluetoothEnabled;
    final bCon = bluetoothConnected ?? _state.bluetoothConnected;
    final sEn = simulationEnabled ?? _state.simulationEnabled;

    if (uEn && uCon) return SensorSource.usbSerial;
    if (bEn && bCon) return SensorSource.bluetoothSpp;
    if (sEn) return SensorSource.simulation;
    return SensorSource.none;
  }

  void _updateState(SensorConnectionState next) {
    _state = next;
    if (!_stateController.isClosed) {
      _stateController.add(_state);
    }
  }

  Future<void> dispose() async {
    _simulationTimer?.cancel();
    await _nativeSub?.cancel();
    if (enablePlatformChannels) {
      try {
        await _controlChannel.invokeMethod<void>('stopUsb');
        await _controlChannel.invokeMethod<void>('stopBluetooth');
      } catch (_) {}
    }
    await _readingController.close();
    await _stateController.close();
  }
}
