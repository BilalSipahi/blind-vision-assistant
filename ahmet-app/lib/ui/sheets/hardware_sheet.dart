import 'package:material_ui/material_ui.dart';

import '../../services/audio/spatial_audio_service.dart';
import '../../services/sensor/sensor_connection_manager.dart';
import '../../services/sensor/sensor_connection_state.dart';

/// 3B Mekansal Ses Testi, Kulaklık/Hoparlör Durumu ve
/// ESP32 (USB Kablolu + Bluetooth SPP ayrı ayrı + Simülasyon) kontrol paneli.
class HardwareSettingsSheet extends StatefulWidget {
  const HardwareSettingsSheet({
    super.key,
    required this.sensorManager,
    required this.spatialAudio,
    required this.volumeTriggerEnabled,
    required this.onVolumeTriggerChanged,
    this.onBeforeTestCue,
  });

  final SensorConnectionManager sensorManager;
  final SpatialAudioService spatialAudio;
  final bool volumeTriggerEnabled;
  final ValueChanged<bool> onVolumeTriggerChanged;
  final Future<void> Function()? onBeforeTestCue;

  @override
  State<HardwareSettingsSheet> createState() => _HardwareSettingsSheetState();
}

class _HardwareSettingsSheetState extends State<HardwareSettingsSheet> {
  late bool _sonarEnabled;
  late bool _volumeTrigger;

  @override
  void initState() {
    super.initState();
    _sonarEnabled = widget.spatialAudio.sonarEnabled;
    _volumeTrigger = widget.volumeTriggerEnabled;
  }

  Future<void> _playExclusiveTestCue(double azimuth) async {
    await widget.onBeforeTestCue?.call();
    await widget.spatialAudio.playTestCue(azimuth: azimuth);
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SingleChildScrollView(
        child: Container(
          color: Colors.black,
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
          child: StreamBuilder<SensorConnectionState>(
            stream: widget.sensorManager.stateStream,
            initialData: widget.sensorManager.state,
            builder: (context, sensorSnap) {
              final sensorState =
                  sensorSnap.data ?? const SensorConnectionState();
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      const Icon(Icons.tune, color: Color(0xFFFFD600), size: 28),
                      const SizedBox(width: 10),
                      const Expanded(
                        child: Text(
                          '3B Ses ve ESP32 Bağlantı Paneli',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Paneli kapat',
                        icon: const Icon(Icons.close, color: Colors.white),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),

                  // 1. Kulaklık ve 3B Mekansal Ses Testi
                  StreamBuilder<AudioOutputMode>(
                    stream: widget.spatialAudio.outputModeStream,
                    initialData: widget.spatialAudio.outputMode,
                    builder: (context, audioSnap) {
                      final mode = audioSnap.data ?? widget.spatialAudio.outputMode;
                      return _SectionCard(
                        title: 'Ses Çıkışı: ${mode.label}',
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              activeThumbColor: const Color(0xFFFFD600),
                              title: const Text(
                                '3B Mekansal Sonar Sesi',
                                style: TextStyle(color: Colors.white),
                              ),
                              subtitle: const Text(
                                'Kablolu kulaklıkta sağ/sol yönlü ve mesafeye duyarlı sonar',
                                style: TextStyle(color: Colors.white60, fontSize: 12),
                              ),
                              value: _sonarEnabled,
                              onChanged: (val) {
                                setState(() => _sonarEnabled = val);
                                widget.spatialAudio.setSonarEnabled(val);
                              },
                            ),
                            const SizedBox(height: 6),
                            const Text(
                              'Kulaklık 3B Yön Testi (Tıkla ve Dinle):',
                              style: TextStyle(
                                color: Color(0xFFFFD600),
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Row(
                              children: <Widget>[
                                Expanded(
                                  child: OutlinedButton(
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: Colors.white,
                                      side: const BorderSide(color: Color(0xFFFFD600)),
                                    ),
                                    onPressed: () => _playExclusiveTestCue(-0.95),
                                    child: const Text('◀ SOL'),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: OutlinedButton(
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: Colors.white,
                                      side: const BorderSide(color: Color(0xFFFFD600)),
                                    ),
                                    onPressed: () => _playExclusiveTestCue(0.0),
                                    child: const Text('▲ ORTA'),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: OutlinedButton(
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: Colors.white,
                                      side: const BorderSide(color: Color(0xFFFFD600)),
                                    ),
                                    onPressed: () => _playExclusiveTestCue(0.95),
                                    child: const Text('SAĞ ▶'),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              activeThumbColor: const Color(0xFFFFD600),
                              title: const Text(
                                'Ses Kısma / Kulaklık Tuşu → Bas-Konuş',
                                style: TextStyle(color: Colors.white),
                              ),
                              value: _volumeTrigger,
                              onChanged: (val) {
                                setState(() => _volumeTrigger = val);
                                widget.onVolumeTriggerChanged(val);
                              },
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 10),

                  // 2. ESP32 Çift Bağlantı (USB Kablo + Bluetooth SPP ayrı ayrı)
                  _SectionCard(
                    title: 'ESP32 Mesafe Sensörü (${sensorState.shortSummary})',
                    child: Column(
                      children: <Widget>[
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          activeThumbColor: const Color(0xFFFFD600),
                          title: const Text(
                            'USB-OTG Kablolu Bağlantı (Serial)',
                            style: TextStyle(color: Colors.white),
                          ),
                          subtitle: Text(
                            sensorState.usbStatus,
                            style: TextStyle(
                              color: sensorState.usbConnected
                                  ? const Color(0xFF00E676)
                                  : Colors.white60,
                              fontSize: 12,
                            ),
                          ),
                          value: sensorState.usbEnabled,
                          onChanged: (val) =>
                              widget.sensorManager.setUsbEnabled(val),
                        ),
                        const Divider(color: Colors.white24),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          activeThumbColor: const Color(0xFFFFD600),
                          title: Text(
                            'Bluetooth SPP (${sensorState.bluetoothDeviceName})',
                            style: const TextStyle(color: Colors.white),
                          ),
                          subtitle: Text(
                            sensorState.bluetoothStatus,
                            style: TextStyle(
                              color: sensorState.bluetoothConnected
                                  ? const Color(0xFF00E676)
                                  : Colors.white60,
                              fontSize: 12,
                            ),
                          ),
                          value: sensorState.bluetoothEnabled,
                          onChanged: (val) =>
                              widget.sensorManager.setBluetoothEnabled(val),
                        ),
                        const Divider(color: Colors.white24),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          activeThumbColor: const Color(0xFFFFD600),
                          title: const Text(
                            'Sensörsüz Test: Simülasyon Modu (Mock)',
                            style: TextStyle(color: Colors.white),
                          ),
                          subtitle: const Text(
                            'ESP32 olmadan cam kapı (<120 cm) ve acil (<100 cm) test et',
                            style: TextStyle(color: Colors.white60, fontSize: 12),
                          ),
                          value: sensorState.simulationEnabled,
                          onChanged: (val) =>
                              widget.sensorManager.setSimulationEnabled(val),
                        ),
                        if (sensorState.simulationEnabled) ...<Widget>[
                          const SizedBox(height: 4),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: <Widget>[
                              const Text(
                                'Simüle Mesafe (JSN-SR04T):',
                                style: TextStyle(color: Colors.white70),
                              ),
                              Text(
                                '${sensorState.simulatedCm} cm',
                                style: const TextStyle(
                                  color: Color(0xFFFFD600),
                                  fontWeight: FontWeight.w800,
                                  fontSize: 16,
                                ),
                              ),
                            ],
                          ),
                          Slider(
                            activeColor: const Color(0xFFFFD600),
                            min: 25,
                            max: 450,
                            divisions: 85,
                            value: sensorState.simulatedCm.toDouble(),
                            onChanged: (v) => widget.sensorManager
                                .setSimulatedDistanceCm(v.round()),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.title,
    required this.child,
  });

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFF141414),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: Colors.white24),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              title,
              style: const TextStyle(
                color: Color(0xFFFFD600),
                fontWeight: FontWeight.w800,
                fontSize: 14,
              ),
            ),
            const SizedBox(height: 6),
            child,
          ],
        ),
      ),
    );
  }
}
