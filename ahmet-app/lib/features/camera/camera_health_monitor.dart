import '../../core/models/depth_zone_summary.dart';

enum CameraHealthIssue { lensBlocked, darkEnvironment }

class CameraHealthPrompt {
  const CameraHealthPrompt(this.issue, this.message);

  final CameraHealthIssue issue;
  final String message;
}

/// Kamera önü kapalı uyarısı ve sesli onaylı düşük ışık fener önerisi.
///
/// Habire uyarmaz: durum [persistFor] boyunca kesintisiz sürmeli ve son
/// uyarıdan bu yana bekleme süresi dolmuş olmalı. Konuşma kanalı doluysa susar.
class CameraHealthMonitor {
  CameraHealthMonitor({
    this.persistFor = const Duration(milliseconds: 2500),
    this.blockedLensCooldown = const Duration(seconds: 20),
    this.darkPromptCooldown = const Duration(seconds: 35),
  });

  static const String blockedLensMessage =
      'Kamera önü kapalı görünüyor, elini veya kılıfı kontrol et.';
  static const String darkMessage =
      'Ortam oldukça karanlık, çevreyi net göremiyorum. Feneri açmamı ister misin? Açmak için ekrana üç kez dokun veya feneri aç de.';

  final Duration persistFor;
  final Duration blockedLensCooldown;
  final Duration darkPromptCooldown;

  DateTime? _blockedSince;
  DateTime? _darkSince;
  DateTime _lastBlockedAlertAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastDarkPromptAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// Söylenmesi gereken uyarı varsa döner.
  CameraHealthPrompt? evaluate(
    DepthZoneSummary depth,
    DateTime now, {
    required bool torchOn,
    required bool speechBusy,
  }) {
    if (depth.isLensLikelyBlocked) {
      _blockedSince ??= now;
      _darkSince = null;
      if (now.difference(_blockedSince!) >= persistFor &&
          now.difference(_lastBlockedAlertAt) >= blockedLensCooldown &&
          !speechBusy) {
        _lastBlockedAlertAt = now;
        return const CameraHealthPrompt(
          CameraHealthIssue.lensBlocked,
          blockedLensMessage,
        );
      }
      return null;
    }
    _blockedSince = null;

    if (!torchOn && depth.isDarkEnvironment) {
      _darkSince ??= now;
      if (now.difference(_darkSince!) >= persistFor &&
          now.difference(_lastDarkPromptAt) >= darkPromptCooldown &&
          !speechBusy) {
        _lastDarkPromptAt = now;
        return const CameraHealthPrompt(
          CameraHealthIssue.darkEnvironment,
          darkMessage,
        );
      }
    } else {
      _darkSince = null;
    }
    return null;
  }
}
