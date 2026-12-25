import 'package:flutter/services.dart';
import 'package:vibration/vibration.dart';

import '../../core/models/app_mode.dart';
import '../logging/app_logger.dart';

/// Harici titreşim motoru yerine telefonun kendi haptik motorunu yöneten servis.
/// Acil (< 1 m) çarpışma uyarısı, mod değişimi ve Bas-Konuş geri bildirimi sağlar.
class HapticService {
  bool? _hasVibrator;
  DateTime? _lastCriticalAt;

  Future<bool> _canVibrate() async {
    if (_hasVibrator != null) return _hasVibrator!;
    try {
      _hasVibrator = await Vibration.hasVibrator();
    } catch (e, st) {
      log.warning('Titreşim', '_canVibrate başarısız', e, st);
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
      } catch (e, st) {
        log.warning('Titreşim', 'triggerCriticalObstacle başarısız', e, st);
        // Fallback to Flutter HapticFeedback below.
      }
    }
    await HapticFeedback.heavyImpact();
  }

  /// Her moda ayrı titreşim örüntüsü: darbe sayısı = mod sırası + 1
  /// (Yürüyüş 1, Kayıp Eşya 2, Para 3, Market 4 kısa darbe).
  /// Kullanıcı ekrana bakmadan hangi modda olduğunu sayarak anlar.
  /// Mod titreşiminde tek darbenin süresi. Kısa darbeler (60 ms) birbirine
  /// karışıp sayılamıyordu; 0,2 s'lik darbeler 1, 2, 3, 4 diye sayılabilir.
  static const int modePulseMs = 200;

  /// Mod titreşiminde darbeler arası boşluk.
  static const int modeGapMs = 350;

  static List<int> patternForMode(AppMode mode) {
    final pattern = <int>[0];
    for (var i = 0; i <= mode.index; i++) {
      if (i > 0) pattern.add(modeGapMs);
      pattern.add(modePulseMs);
    }
    return pattern;
  }

  /// Hata örüntüsü: iki kısa + bir uzun darbe; mod örüntülerinden ayrılır.
  static const List<int> errorPattern = <int>[0, 40, 60, 40, 60, 320];

  /// Moda girildiğinde o moda özgü titreşimi çalar.
  Future<void> triggerModeEntered(AppMode mode) =>
      _vibratePattern(patternForMode(mode), HapticFeedback.mediumImpact);

  /// Kayıp eşya bulundu: iki kısa + bir uzun güçlü darbe (mod ve hata
  /// titreşimlerinden ayırt edilir: hata kısa-kısa-uzun ama zayıf ve kısa).
  static const List<int> foundPattern = <int>[0, 120, 80, 120, 80, 600];

  Future<void> triggerFound() =>
      _vibratePattern(foundPattern, HapticFeedback.heavyImpact);

  /// Alerjen uyarısı: art arda üç uzun darbe (başka hiçbir bildirimde yok).
  static const List<int> allergenPattern = <int>[0, 500, 150, 500, 150, 500];

  Future<void> triggerAllergenWarning() =>
      _vibratePattern(allergenPattern, HapticFeedback.heavyImpact);

  /// Banknot kodu (`.` kısa, `-` uzun). [leadMs] söylenen cümlenin bitmesi içindir.
  static List<int> codePattern(String code, {int leadMs = 0}) => <int>[
        for (final (i, c) in code.split('').indexed) ...<int>[
          i == 0 ? leadMs : 300,
          c == '-' ? 700 : modePulseMs,
        ],
      ];

  Future<void> triggerCode(String code, {int leadMs = 0}) =>
      _vibratePattern(codePattern(code, leadMs: leadMs), HapticFeedback.heavyImpact);

  /// Anlaşılmayan komut, desteklenmeyen eşya veya başarısız işlem titreşimi.
  Future<void> triggerError() =>
      _vibratePattern(errorPattern, HapticFeedback.heavyImpact);

  Future<void> _vibratePattern(
    List<int> pattern,
    Future<void> Function() fallback,
  ) async {
    if (await _canVibrate()) {
      try {
        await Vibration.vibrate(pattern: pattern);
        return;
      } catch (e, st) {
        log.warning('Titreşim', '_vibratePattern başarısız', e, st);
        // Aşağıdaki Flutter HapticFeedback yedeğine düş.
      }
    }
    await fallback();
  }

  /// Mod değişiminde kısa, belirgin dokunsal onay.
  Future<void> triggerModeSwitch() async {
    if (await _canVibrate()) {
      try {
        await Vibration.vibrate(duration: 45);
        return;
      } catch (e, st) {
        log.warning('Titreşim', 'triggerModeSwitch başarısız', e, st);
      }
    }
    await HapticFeedback.mediumImpact();
  }

  /// Kayıp eşya görünürken çalan kısa darbe; eşya yaklaştıkça sıklaşır.
  Future<void> triggerSearchPulse() async {
    if (await _canVibrate()) {
      try {
        await Vibration.vibrate(duration: 40);
        return;
      } catch (e, st) {
        log.warning('Titreşim', 'triggerSearchPulse başarısız', e, st);
      }
    }
    await HapticFeedback.lightImpact();
  }

  /// Bas-Konuş dinleme başladığında çift yumuşak tik.
  Future<void> triggerListeningStart() async {
    if (await _canVibrate()) {
      try {
        await Vibration.vibrate(pattern: <int>[0, 35, 45, 35]);
        return;
      } catch (e, st) {
        log.warning('Titreşim', 'triggerListeningStart başarısız', e, st);
      }
    }
    await HapticFeedback.selectionClick();
  }

  /// TTS çalışmadığında sesli mesajın yerine geçen titreşim.
  /// Normal bilgi: tek orta darbe. Acil uyarı: üç uzun, güçlü darbe.
  Future<void> triggerSpeechFallback({required bool critical}) async {
    if (await _canVibrate()) {
      try {
        if (critical) {
          await Vibration.vibrate(
            pattern: <int>[0, 200, 80, 200, 80, 200],
            intensities: <int>[0, 255, 0, 255, 0, 255],
          );
        } else {
          await Vibration.vibrate(duration: 150);
        }
        return;
      } catch (e, st) {
        log.warning('Titreşim', 'triggerSpeechFallback başarısız', e, st);
      }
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
      } catch (e, st) {
        log.warning('Titreşim', 'triggerListeningStop başarısız', e, st);
      }
    }
    await HapticFeedback.lightImpact();
  }
}
