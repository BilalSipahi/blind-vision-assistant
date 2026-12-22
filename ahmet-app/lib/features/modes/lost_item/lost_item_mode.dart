import 'dart:async';

import '../../../core/engines/lost_item_catalog.dart';
import '../../../core/models/app_mode.dart';
import '../../../core/models/obstacle_alert.dart';
import '../../../services/audio/audio_coordinator.dart';
import '../../../services/audio/binaural_synthesizer.dart' show Earcon;
import '../../../services/vision/yolo_service.dart';
import '../mode_controller.dart';

/// Kayıp Eşya (iskelet): çanta, şişe, bardak ve kutu aranabilir.
///
/// Güvenlik için yalnızca ACİL engeller konuşulur. Aranan eşya kadraja
/// girince yön ve mesafe söylenir; konuşmalar arasında 3B ses ipucu çalar.
class LostItemMode extends ModeController {
  LostItemMode(super.services, super.host);

  @override
  AppMode get mode => AppMode.lostItem;

  @override
  Earcon get earcon => Earcon.modeLostItem;

  String? get activeTarget => services.objectFinder.activeTarget;

  /// Desteklenen eşya için aramayı başlatır ve söylenecek cümleyi döner.
  String beginSearch(String item) {
    services.objectFinder.setTarget(
      item,
      matchLabels: LostItemCatalog.supportedItems[item],
    );
    final msg = '$item arıyorum. Telefonu yavaşça sağa sola çevir.';
    return msg[0].toUpperCase() + msg.substring(1);
  }

  @override
  void onExit() => services.objectFinder.clearTarget();

  @override
  void onFrameAnalysis(FrameAnalysisResult analysis, DateTime now) {
    final audio = services.audio;
    final alert = services.decisionEngine.evaluate(
      detections: analysis.detections,
      sensorReading: services.latestSensorReading(),
      depthSummary: analysis.depthSummary,
      now: now,
      speechChannelBusy: audio.isSpeechBusy,
      criticalSpeechChannelBusy: audio.isCriticalSpeechBusy,
    );
    final criticalAlert =
        alert != null && alert.urgency == AlertUrgency.critical ? alert : null;
    final feedback = services.objectFinder.evaluate(
      detections: analysis.detections,
      sensorReading: services.latestSensorReading(),
      now: now,
    );

    host.showDetections(analysis.detections, depth: analysis.depthSummary);
    host.showAlert(criticalAlert);
    if (criticalAlert?.spokenMessage != null) {
      host.showStatus(criticalAlert!.spokenMessage!);
    } else if (feedback?.spokenHint != null) {
      host.showStatus(feedback!.spokenHint!);
    }

    if (criticalAlert != null) {
      host.dispatchAlert(criticalAlert);
      return;
    }
    // Acil olmayan uyarının konuşma hakkı yakılmasın; kanal boşalınca yine söylenebilsin.
    if (alert != null && alert.shouldSpeak) {
      services.decisionEngine.rollbackSpoken(alert);
    }

    if (feedbackSuppressed || feedback == null || !feedback.found) return;
    final hint = feedback.spokenHint;
    if (hint != null) {
      unawaited(audio.speak(hint, priority: AudioPriority.normalAnnouncement));
    } else if (feedback.distanceCm != null) {
      // Konuşmalar arasında eşyanın yönünü 3B ses ipucuyla takip ettir.
      unawaited(
        audio.playDirectionalCueIfSilent(
          azimuthDeg: feedback.azimuth * 90.0,
          distanceM: feedback.distanceCm! / 100.0,
          urgency: feedback.sonarUrgency,
        ),
      );
    }
  }

  /// Aranan eşya veya kadrajdaki tanınabilir eşyalar.
  @override
  String buildSummary() {
    final visible = <String>{};
    for (final det in services.scene.latestDetections) {
      final label = services.decisionEngine.getDisplayLabel(det.label);
      if (label == null) continue;
      for (final entry in LostItemCatalog.supportedItems.entries) {
        if (entry.value.contains(label)) visible.add(entry.key);
      }
    }
    final target = activeTarget;
    if (target != null) {
      return visible.contains(target)
          ? '$target kadrajda. Yönü birazdan söyleyeceğim.'
          : 'Aradığın eşya: $target. Henüz görünmüyor, telefonu yavaşça çevir.';
    }
    if (visible.isEmpty) {
      return 'Kadrajda aranabilir eşya yok. ${LostItemCatalog.supportedListText} arayabilirim; ne aradığını söylemek için uzun bas.';
    }
    return 'Kadrajda görünen eşyalar: ${visible.join(', ')}.';
  }
}
