import 'package:material_ui/material_ui.dart';

import '../../core/models/app_mode.dart';
import '../../features/home/eyes_free_actions.dart';
import '../../features/home/home_ui_state.dart';
import 'mode_tab_bar.dart';

/// Alt panel: canlı durum kartı, "Şimdi Oku" ve "Sesli Asistan" düğmeleri,
/// 4 büyük mod sekmesi.
class BottomPanel extends StatelessWidget {
  const BottomPanel({
    super.key,
    required this.mode,
    required this.ui,
    required this.onReadNow,
    required this.onVoiceAssistant,
    required this.onModeSelected,
  });

  final AppMode mode;
  final HomeUiState ui;
  final VoidCallback onReadNow;
  final VoidCallback onVoiceAssistant;
  final ValueChanged<AppMode> onModeSelected;

  @override
  Widget build(BuildContext context) {
    final accent = mode.accentColor;
    final isCritical = ui.isCritical;
    final borderAccent = isCritical ? const Color(0xFFFF1744) : accent;
    final screenReader = screenReaderSpeaks(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      decoration: const BoxDecoration(
        color: Color(0xFF0E1116),
        border: Border(top: BorderSide(color: Color(0xFF232A36), width: 1.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          // Canlı Durum / Uyarı Kartı (Bilal Flutter stili)
          // TalkBack açıkken canlı bölge yalnızca uygulamanın söylediği cümleyi
          // taşır; görünen yazı değişince aynı cümle bir daha okunmaz.
          Semantics(
            liveRegion: true,
            label: screenReader ? ui.screenReaderText : null,
            excludeSemantics: screenReader,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              decoration: BoxDecoration(
                color: const Color(0xFF171C24),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: borderAccent.withValues(alpha: 0.75),
                  width: 1.6,
                ),
              ),
              child: Text(
                ui.bannerText,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  height: 1.28,
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),

          // Bilal Compose Hızlı Erişim Butonları: 'Şimdi Oku' + 'Sesli Asistan'
          Row(
            children: <Widget>[
              Expanded(
                child: SizedBox(
                  height: 56,
                  child: Semantics(
                    button: true,
                    label: 'Şimdi Oku. Bekleme süresi olmadan önünüzdeki sahneyi veya parayı hemen özetler.',
                    child: ElevatedButton.icon(
                      key: const Key('btn_read_now'),
                      onPressed: onReadNow,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFFFD600),
                        foregroundColor: Colors.black,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                          side: const BorderSide(
                            color: Colors.white,
                            width: 1.5,
                          ),
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                      ),
                      icon: const Icon(
                        Icons.record_voice_over_rounded,
                        size: 20,
                      ),
                      label: const Text(
                        'Şimdi Oku',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: SizedBox(
                  height: 56,
                  child: Semantics(
                    button: true,
                    label: 'Sesli Asistan. Rota, konum, fener, sensör veya çevre sorusu sormak için dokunun.',
                    child: ElevatedButton.icon(
                      key: const Key('btn_voice_assistant'),
                      onPressed: onVoiceAssistant,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: ui.isListening
                            ? const Color(0xFFFF1744)
                            : const Color(0xFF1A202B),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                          side: BorderSide(
                            color: ui.isListening ? Colors.white : accent,
                            width: 1.6,
                          ),
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                      ),
                      icon: Icon(
                        ui.isListening ? Icons.stop_rounded : Icons.mic_rounded,
                        size: 20,
                        color: ui.isListening ? Colors.white : accent,
                      ),
                      label: Text(
                        ui.isListening ? 'Dinleniyor' : 'Sesli Asistan',
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),

          // Alt 4 Mod Sekmesi (Yürüyüş | Eşya | Para | Market)
          ModeTabBar(activeMode: mode, onSelected: onModeSelected),
        ],
      ),
    );
  }
}
