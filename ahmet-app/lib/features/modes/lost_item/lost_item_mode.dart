import 'dart:async';
import 'dart:typed_data';

import '../../../core/engines/lost_item_catalog.dart';
import '../../../core/models/app_mode.dart';
import '../../../core/models/obstacle_alert.dart';
import '../../../services/audio/binaural_synthesizer.dart' show Earcon;
import '../../../services/vision/frame_source.dart';
import '../../../services/vision/yolo_service.dart';
import '../../lost_item/application/lost_item_controller.dart';
import '../../lost_item/data/analysis_item_detector.dart';
import '../../lost_item/data/frame_image.dart';
import '../../lost_item/data/frame_quality.dart';
import '../../lost_item/data/hybrid_item_detector.dart';
import '../../lost_item/domain/distance_source.dart';
import '../../lost_item/domain/item_detector.dart';
import '../../lost_item/domain/item_lexicon.dart';
import '../../lost_item/domain/lost_item_guidance.dart';
import '../../lost_item/evaluation/trial_log_controller.dart';
import '../mode_controller.dart';

/// Kayıp Eşya modu: görüntü hattını, katmanlı algılamayı
/// ([HybridItemDetector]) ve yönlendirmeyi ([LostItemGuidance]) birleştirir.
///
/// - Sürekli geri bildirim (3B bip, titreşim) doğrudan servislerden çalar.
/// - Söylenecek cümleler ve özet durum [ModeHost.reportLostItem] /
///   [ModeHost.announceLostItem] ile Riverpod denetleyicisine gider; ses
///   orada `ref.listen` ile çalınır.
/// - Güvenlik: acil engel varsa yalnızca önemli cümleler söylenir, bip ve
///   titreşim susar.
class LostItemMode extends ModeController {
  LostItemMode(
    super.services,
    super.host, {
    this.tickInterval = const Duration(milliseconds: 100),
  }) {
    localDetector = AnalysisItemDetector(displayLabel: services.decisionEngine.getDisplayLabel);
    detector = HybridItemDetector(onDevice: localDetector, vlm: services.vlmDetector, onNotice: _onNotice);
    distance = CompositeDistanceSource(<DistanceSource>[
      ?services.tofSensor,
      UltrasonicDistanceSource(services.latestSensorReading),
      const BoxAreaDistanceEstimator(),
    ]);
  }

  /// Kare gelmese de titreşim, "kayboldu" ve zaman aşımı kararları için.
  final Duration tickInterval;

  late final AnalysisItemDetector localDetector;
  late final HybridItemDetector detector;
  late final DistanceSource distance;

  LostItemGuidance? _search;
  ItemQuery? _lastQuery;
  Timer? _ticker;
  Future<void> _chain = Future<void>.value();
  String? _notice;
  DateTime? _lastFrameAt;

  LostItemTrialSink? get _trials => services.trialSink;

  static final VisionFrame _noFrame = VisionFrame.jpeg(bytes: Uint8List(0));

  /// Süren arama (yoksa `null`).
  LostItemGuidance? get search => _search;

  /// Son aranan eşya ("aramaya devam" için).
  ItemQuery? get lastQuery => _lastQuery;

  @override
  AppMode get mode => AppMode.lostItem;

  @override
  Earcon get earcon => Earcon.modeLostItem;

  String? get activeTarget => _search?.targetName;

  /// Sorgu şu an hangi katmanla aranabilir?
  LayerPlan planFor(ItemQuery query) {
    final available = services.householdModelAvailable?.call();
    if (available != null) localDetector.cocoModelLoaded = available;
    return detector.plan(query);
  }

  /// Aranamıyorsa söylenecek cümle (aranabiliyorsa `null`).
  String? unavailableMessage(ItemQuery query) {
    final plan = planFor(query);
    if (plan.primary != null) return null;
    if (query.inModelVocabulary && !localDetector.cocoModelLoaded) {
      return '${LostItemGuidance.capitalize(query.spokenName)} için gereken model henüz yüklenmedi. '
          'Yerel sunucu bağlanınca akıllı taramayla arayabilirim.';
    }
    return (plan.notice ?? HybridNotice.offlineUnsupported).message;
  }

  /// Aramayı başlatır ve söylenecek ilk cümleyi döner.
  String beginSearch(ItemQuery query, {DateTime? now}) {
    final start = now ?? DateTime.now();
    _search?.cancel();
    _endSearch(start, report: false);
    // "Kutu" yalnızca yürüyüş modelinde var; geri kalan her eşya COCO'da.
    services.selectItemModel?.call(
      !query.inModelVocabulary && LostItemCatalog.isSupported(query.target) ? YoloModel.walking : YoloModel.household,
    );
    detector.reset();
    _notice = null;
    _lastQuery = query;
    final s = LostItemGuidance(query: query, startedAt: start, distance: distance);
    _search = s;
    _ticker = Timer.periodic(tickInterval, (_) => tick(DateTime.now()));
    final trials = _trials;
    if (trials != null && trials.isRecording) {
      trials.searchStarted(query, plannedLayer: planFor(query).primary, at: start, light: _ambientLight());
    }
    _report();
    return s.startMessage;
  }

  /// "Aramayı durdur": süren aramayı bitirir. Arama varsa `true`.
  bool cancelSearch({DateTime? now}) {
    final had = _search != null;
    _search?.cancel();
    _report();
    _endSearch(now ?? DateTime.now(), report: false);
    host.clearLostItem();
    return had;
  }

  @override
  String? stopActive() => cancelSearch() ? 'Arama durduruldu.' : null;

  /// "Tekrar et": aramanın güncel durumu (arama yoksa `null`).
  String? repeat(DateTime now) => _search?.repeat(now).text;

  /// Zamanlayıcıdan (veya testten) çağrılır.
  void tick(DateTime now) {
    final s = _search;
    if (s == null) return;
    _handle(s.tick(now), now);
    _report();
  }

  void _endSearch(DateTime now, {bool report = true}) {
    _ticker?.cancel();
    _ticker = null;
    if (report) _report();
    final s = _search;
    if (s != null) _trials?.searchEnded(s, at: now);
    _search = null;
  }

  /// Deneme kaydı için ortam ışığı (küçük kareden, yalnızca kayıt açıkken).
  AmbientLight? _ambientLight() {
    final frame = services.latestFrame();
    if (frame == null) return null;
    final image = FrameImageConverter.toRgb(frame, maxSide: 64);
    return image == null ? null : const FrameQualityAnalyzer().analyze(image).ambientLight;
  }

  void _report() {
    final s = _search;
    if (s == null) return;
    host.reportLostItem(LostItemSnapshot(
      target: s.targetName,
      status: s.status,
      instruction: s.lastInstruction,
      distanceMeters: s.distanceMeters,
      layer: s.layer ?? detector.activeLayer,
      error: s.qualityIssue?.message ?? _notice,
    ));
  }

  void _onNotice(HybridNotice notice) {
    if (_search == null) return;
    _notice = switch (notice) {
      HybridNotice.vlmRestored || HybridNotice.switchedToVlm => null,
      _ => notice.message,
    };
    host.showStatus(notice.message);
    // VLM koptuysa ve eşya yalnızca VLM ile aranabiliyorsa arama bağlantıyı
    // bekler; zaman aşımı yine çalışır.
    host.announceLostItem(notice.message, important: notice != HybridNotice.switchedToVlm);
  }

  void _handle(List<GuidanceEvent> events, DateTime now, {bool critical = false}) {
    for (final event in events) {
      switch (event) {
        case GuidanceSpeak(:final text, :final important):
          if (critical && !important) continue;
          host.showStatus(text);
          host.announceLostItem(text, important: important);
        case GuidancePulse():
          if (critical || feedbackSuppressed) continue;
          unawaited(services.haptics.triggerSearchPulse());
        case GuidanceCue(:final azimuthDeg, :final distanceM, :final urgency):
          if (critical || feedbackSuppressed) continue;
          unawaited(services.audio.playDirectionalCueIfSilent(
            azimuthDeg: azimuthDeg,
            distanceM: distanceM,
            urgency: urgency,
          ));
        case GuidanceEnded():
          _endSearch(now);
      }
    }
  }

  @override
  void onExit() {
    _search?.cancel();
    _endSearch(DateTime.now(), report: false);
    host.clearLostItem();
  }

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
    final criticalAlert = alert != null && alert.urgency == AlertUrgency.critical ? alert : null;

    host.showDetections(analysis.detections, depth: analysis.depthSummary);
    host.showAlert(criticalAlert);
    if (criticalAlert?.spokenMessage != null) {
      host.showStatus(criticalAlert!.spokenMessage!);
    }

    final s = _search;
    final interval = _lastFrameAt == null ? null : now.difference(_lastFrameAt!).inMilliseconds.toDouble();
    _lastFrameAt = now;
    if (s != null) {
      localDetector.latest = analysis;
      final frame = services.latestFrame() ?? _noFrame;
      final critical = criticalAlert != null;
      // Kareler sırayla işlenir; VLM arka planda çalıştığı için zincir beklemez.
      _chain = _chain.then((_) async {
        if (!identical(_search, s) || s.isEnded) return;
        final result = await detector.detect(s.query, frame);
        if (!identical(_search, s)) return;
        _trials?.detectionResult(result, frameIntervalMs: interval);
        _handle(s.onResult(result, now), now, critical: critical);
        _report();
      }).catchError((Object _) {});
    }

    if (criticalAlert != null) {
      host.dispatchAlert(criticalAlert);
      return;
    }
    // Acil olmayan uyarının konuşma hakkı yakılmasın; kanal boşalınca yine söylenebilsin.
    if (alert != null && alert.shouldSpeak) {
      services.decisionEngine.rollbackSpoken(alert);
    }
  }

  /// Testler için: kuyruktaki kareler işlenene kadar bekle.
  Future<void> get settled => _chain;

  /// Aranan eşya veya kadrajdaki aranabilir eşyalar.
  @override
  String buildSummary() {
    final s = _search;
    if (s != null) {
      return s.isVisible
          ? '${LostItemGuidance.capitalize(s.targetName)} kadrajda: ${s.lastInstruction ?? 'tam önünde'}.'
          : 'Aradığın eşya: ${s.targetName}. Henüz görünmüyor, telefonu yavaşça çevir.';
    }
    final visible = <String>{};
    for (final det in services.scene.latestDetections) {
      final shown = services.decisionEngine.getDisplayLabel(det.label) ?? det.label;
      final entry = ItemLexicon.matchRaw(shown)?.entry;
      if (entry != null && entry.searchable) visible.add(entry.display);
    }
    if (visible.isEmpty) {
      return 'Kadrajda aranabilir eşya görmüyorum. Ne aradığını söylemek için uzun bas.';
    }
    return 'Kadrajda görünen eşyalar: ${visible.take(5).join(', ')}.';
  }
}
