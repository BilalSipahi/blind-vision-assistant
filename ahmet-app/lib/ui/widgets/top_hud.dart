import 'package:material_ui/material_ui.dart';

import '../../core/models/app_mode.dart';
import '../../features/home/home_ui_state.dart';
import '../../services/sensor/sensor_connection_manager.dart';
import '../../services/sensor/sensor_connection_state.dart';

/// Üst çubuk: aktif mod ikonu ve adı, sensör durumu, fener, Tekrarla ve Sustur.
class TopHud extends StatelessWidget {
  const TopHud({
    super.key,
    required this.mode,
    required this.ui,
    required this.sensorManager,
    required this.onReplay,
    required this.onToggleMute,
    this.onFinishStudyTask,
  });

  final AppMode mode;
  final HomeUiState ui;
  final SensorConnectionManager sensorManager;
  final VoidCallback onReplay;
  final VoidCallback onToggleMute;

  /// Test Modu'nda görev sürerken: görevi bitirme düğmesi. Dokunma alanının
  /// dışındadır, katılımcı mod değiştirirken yanlışlıkla basmaz.
  final VoidCallback? onFinishStudyTask;

  @override
  Widget build(BuildContext context) {
    final accent = mode.accentColor;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: const BoxDecoration(
        color: Color(0xFF0E1116),
        border: Border(
          bottom: BorderSide(color: Color(0xFF232A36), width: 1.2),
        ),
      ),
      child: StreamBuilder<SensorConnectionState>(
        stream: sensorManager.stateStream,
        initialData: sensorManager.state,
        builder: (context, sensorSnap) {
          final reading = sensorSnap.data?.latestReading;
          final bool sensorConnected = reading != null && reading.isValid;
          final String sensorText = sensorConnected
              ? 'Ultrasonik: ${reading.filteredCm} cm'
              : (sensorSnap.data?.shortSummary ?? 'Kamera Modu');

          return Row(
            children: <Widget>[
              Expanded(
                // Canlı bölge değil: sensör mesafesi her ölçümde değişir ve
                // TalkBack bunu durmadan okurdu. Konuşulan cümleyi durum kartı taşır.
                child: Semantics(
                  label: 'Aktif mod: ${mode.title}. $sensorText',
                  child: Row(
                    children: <Widget>[
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: accent, width: 1.5),
                        ),
                        child: Icon(mode.icon, color: accent, size: 22),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              mode.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: accent,
                                fontSize: 18,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Row(
                              children: <Widget>[
                                Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: sensorConnected
                                        ? const Color(0xFF00E676)
                                        : Colors.amberAccent,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    ui.isMuted
                                        ? 'SESSİZ • $sensorText'
                                        : sensorText,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white70,
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (ui.isTorchOn)
                const Padding(
                  padding: EdgeInsets.only(right: 4),
                  child: Icon(
                    Icons.flashlight_on_rounded,
                    color: Color(0xFFFFD600),
                    size: 20,
                  ),
                ),
              if (onFinishStudyTask != null)
                IconButton(
                  key: const Key('btn_study_finish'),
                  tooltip: 'Test görevini bitir',
                  onPressed: onFinishStudyTask,
                  icon: const Icon(Icons.stop_circle_rounded, color: Color(0xFFFFD600)),
                ),
              IconButton(
                key: const Key('btn_replay_announcement'),
                tooltip: 'Son anonsu tekrarla',
                onPressed: onReplay,
                icon: const Icon(Icons.replay_rounded, color: Colors.white),
              ),
              IconButton(
                key: const Key('btn_toggle_mute'),
                tooltip: ui.isMuted ? 'Sesi aç' : 'Sesi kapat',
                onPressed: onToggleMute,
                icon: Icon(
                  ui.isMuted
                      ? Icons.volume_off_rounded
                      : Icons.volume_up_rounded,
                  color: ui.isMuted ? Colors.redAccent : accent,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
