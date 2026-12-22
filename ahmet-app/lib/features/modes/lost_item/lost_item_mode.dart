import 'dart:async';

import '../../../core/engines/lost_item_catalog.dart';
import '../../../core/models/app_mode.dart';
import '../../../core/models/obstacle_alert.dart';
import '../../../services/audio/audio_coordinator.dart';
import '../../../services/audio/binaural_synthesizer.dart' show Earcon;
import '../../../core/engines/decision_engine.dart';
import '../../../services/vision/yolo_service.dart';
import '../mode_controller.dart';
import 'lost_item_search.dart';

/// Kayıp Eşya: çanta, şişe, bardak ve kutu aranabilir.
///
/// Güvenlik için yalnızca ACİL engeller konuşulur. Arama sürerken
/// ([LostItemSearch]) eşya görününce yönü söylenir, görünürken yaklaştıkça
/// hızlanan titreşim çalar, konuşmalar arasında 3B ses ipucu yönü gösterir.
/// Eşya ortada ve çok yakınsa "elini uzat" denip arama biter; 30 saniye
/// görülmezse vazgeçilir.
class LostItemMode extends ModeController {
  LostItemMode(
    super.services,
    super.host, {
    this.tickInterval = const Duration(milliseconds: 100),
  });

  /// Kare gelmese de titreşim, "kayboldu" ve zaman aşımı kararları için.
  final Duration tickInterval;

  LostItemSearch? _search;
  Timer? _ticker;

  /// Süren arama (yoksa `null`).
  LostItemSearch? get search => _search;

  @override
  AppMode get mode => AppMode.lostItem;

  @override
  Earcon get earcon => Earcon.modeLostItem;

  String? get activeTarget => services.objectFinder.activeTarget;

  /// Desteklenen eşya için aramayı başlatır ve söylenecek cümleyi döner.
  String beginSearch(String item, {DateTime? now}) {
    _endSearch();
    services.objectFinder.setTarget(
      item,
      matchLabels: LostItemCatalog.supportedItems[item],
    );
    _search = LostItemSearch(item: item, startedAt: now ?? DateTime.now());
    _ticker = Timer.periodic(tickInterval, (_) => tick(DateTime.now()));
    return '${LostItemSearch.capitalize(item)} arıyorum. '
        'Telefonu göğsünün önünde dik tut, yavaşça sağa sola çevir.';
  }

  /// "Aramayı durdur": süren aramayı sessizce bitirir. Arama varsa `true`.
  bool cancelSearch() {
    final had = _search != null;
    _endSearch();
    return had;
  }

  /// Zamanlayıcıdan (veya testten) çağrılır.
  void tick(DateTime now) {
    final search = _search;
    if (search == null) return;
    _handle(search.tick(now));
  }

  void _endSearch() {
    _ticker?.cancel();
    _ticker = null;
    _search?.cancel();
    _search = null;
    services.objectFinder.clearTarget();
  }

  void _handle(List<LostItemSearchEvent> events, {bool critical = false}) {
    for (final event in events) {
      switch (event) {
        case SearchSpeak(:final text, :final important):
          if (critical && !important) continue;
          host.showStatus(text);
          if (feedbackSuppressed) continue;
          unawaited(
            services.audio.speak(
              text,
              priority: important
                  ? AudioPriority.userInteraction
                  : AudioPriority.normalAnnouncement,
            ),
          );
        case SearchPulse():
          // Acil uyarının titreşimiyle karışmasın.
          if (critical || feedbackSuppressed) continue;
          unawaited(services.haptics.triggerSearchPulse());
        case SearchEnded():
          _endSearch();
      }
    }
  }

  @override
  void onExit() => _endSearch();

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
    }

    final search = _search;
    var searchSpoke = false;
    if (search != null) {
      final distance = feedback?.distanceCm;
      final events = search.onFrame(
        feedback?.match,
        now,
        distanceText: distance == null
            ? null
            : DecisionEngine.formatTurkishDistance(distance),
      );
      searchSpoke = events.any((e) => e is SearchSpeak);
      _handle(events, critical: criticalAlert != null);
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
    // Yön cümlelerini arama oturumu söyler; aradaki karelerde 3B ses ipucu.
    if (!searchSpoke && feedback.distanceCm != null) {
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
