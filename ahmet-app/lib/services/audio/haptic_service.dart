import 'package:flutter/services.dart';
import 'package:vibration/vibration.dart';

/// Harici titreşim motoru yerine telefonun kendi haptik motorunu yöneten servis.
/// Acil (< 1 m) çarpışma uyarısı, mod değişimi ve Bas-Konuş geri bildirimi sağlar.
class HapticService {
  bool? _hasVibrator;
  DateTime? _lastCriticalAt;

  Future<bool> _canVibrate() async {
    if (_hasVibrator != null) return _hasVibrator!;
    try {
      _hasVibrator = await Vibration.hasVibrator();
    } catch (_) {
      _hasVibrator = false;
    }
    return _hasVibrator!;
  }

  /// < 100 cm acil engel uyarısı: iki keskin darbeli titreşim.
  Future<void> triggerCriticalObstacle({
    Duration minInterval = const Duration(milliseconds: 650),
  }) async {
    final now = DateTime.now();
    if (_lastCriticalAt != null && now.difference(_lastCriticalAt!) < minInterval) {
      return;
    }
    _lastCriticalAt = now;

    if (await _canVibrate()) {
      try {
        await Vibration.vibrate(
          pattern: <int>[0, 120, 60, 180],
          intensities: <int>[0, 220, 0, 255],
        );
        return;
      } catch (_) {
        // Fallback to Flutter HapticFeedback below.
      }
    }
    await HapticFeedback.heavyImpact();
  }

  /// Mod değişiminde kısa, belirgin dokunsal onay.
  Future<void> triggerModeSwitch() async {
    if (await _canVibrate()) {
      try {
        await Vibration.vibrate(duration: 45);
        return;
      } catch (_) {}
    }
    await HapticFeedback.mediumImpact();
  }

  /// Bas-Konuş dinleme başladığında çift yumuşak tik.
  Future<void> triggerListeningStart() async {
    if (await _canVibrate()) {
      try {
        await Vibration.vibrate(pattern: <int>[0, 35, 45, 35]);
        return;
      } catch (_) {}
    }
    await HapticFeedback.selectionClick();
  }

  /// TTS çalışmadığında sesli mesajın yerine geçen titreşim.
  /// Normal bilgi: iki kısa darbe. Acil uyarı: üç uzun, güçlü darbe.
  Future<void> triggerSpeechFallback({required bool critical}) async {
    if (await _canVibrate()) {
      try {
        if (critical) {
          await Vibration.vibrate(
            pattern: <int>[0, 200, 80, 200, 80, 200],
            intensities: <int>[0, 255, 0, 255, 0, 255],
          );
        } else {
          await Vibration.vibrate(pattern: <int>[0, 80, 80, 80]);
        }
        return;
      } catch (_) {}
    }
    await (critical
        ? HapticFeedback.heavyImpact()
        : HapticFeedback.mediumImpact());
  }

  /// Bas-Konuş dinleme bittiğinde tek onay titreşimi.
  Future<void> triggerListeningStop() async {
    if (await _canVibrate()) {
      try {
        await Vibration.vibrate(duration: 60);
        return;
      } catch (_) {}
    }
    await HapticFeedback.lightImpact();
  }
}
