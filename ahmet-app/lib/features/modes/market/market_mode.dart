import 'dart:async';

import '../../../core/models/app_mode.dart';
import '../../../core/models/depth_zone_summary.dart';
import '../../../services/audio/audio_coordinator.dart';
import '../../../services/audio/binaural_synthesizer.dart' show Earcon;
import '../../../services/vision/ocr_vision_service.dart';
import '../../../services/vision/yolo_service.dart';
import '../mode_controller.dart';

/// Market: etiket ve metin okuma, ilaç son kullanma tarihi (OCR).
///
/// Ek mod açmadan trafik ışığı rengi ve yaya geçidi de kontrol edilir.
class MarketMode extends ModeController {
  MarketMode(super.services, super.host);

  static const Set<String> _pedestrianLightLabels = <String>{
    'kırmızı yaya ışığı',
    'yeşil yaya ışığı',
  };

  @override
  AppMode get mode => AppMode.market;

  @override
  Earcon get earcon => Earcon.modeMarket;

  @override
  void onFrameAnalysis(FrameAnalysisResult analysis, DateTime now) {
    final engine = services.decisionEngine;
    final depth = analysis.depthSummary;
    final trafficOrCrosswalk = analysis.detections.where((d) {
      final mapped = engine.getDisplayLabel(d.label);
      return _pedestrianLightLabels.contains(mapped) ||
          (mapped == 'trafik ışığı' && d.trafficLightColor != null);
    }).toList();
    final hasCrosswalk =
        depth.crosswalkConfidence >= engine.crosswalkConfidenceThreshold;
    if (trafficOrCrosswalk.isEmpty && !hasCrosswalk) return;

    // Market modunda engel uyarısı yok: derinlik yalnızca yaya geçidi için kullanılır.
    final alert = engine.evaluate(
      detections: trafficOrCrosswalk,
      depthSummary: DepthZoneSummary(
        leftProximity: 0,
        centerProximity: 0,
        rightProximity: 0,
        hasCloseLeft: false,
        hasCloseCenter: false,
        hasCloseRight: false,
        crosswalkConfidence: depth.crosswalkConfidence,
      ),
      now: now,
      speechChannelBusy: services.audio.isSpeechBusy,
      criticalSpeechChannelBusy: services.audio.isCriticalSpeechBusy,
    );
    if (alert == null || !alert.shouldSpeak) return;
    host.showAlert(alert);
    if (alert.spokenMessage != null) host.showStatus(alert.spokenMessage!);
    host.dispatchAlert(alert);
  }

  /// OCR sonucunda söylenecek metin (son kullanma tarihi önce gelir).
  static String? spokenTextFor(OcrScanResult result) {
    final spoken = result.expirationDate != null
        ? 'Son kullanma tarihi ${result.expirationDate}. ${result.centralCleanText ?? ''}'
        : result.centralCleanText;
    if (spoken == null || spoken.trim().isEmpty) return null;
    return spoken;
  }

  @override
  void onOcrResult(OcrScanResult result, DateTime now) {
    if (feedbackSuppressed) return;
    final spoken = spokenTextFor(result);
    if (spoken == null) return;
    host.showStatus('Metin: $spoken');
    unawaited(
      services.audio.speak(spoken, priority: AudioPriority.normalAnnouncement),
    );
  }

  @override
  String buildSummary() {
    final raw = services.scene.latestOcrRawText.trim();
    return raw.isNotEmpty
        ? 'Okunan metin: $raw'
        : 'Henüz okunabilir metin algılanmadı.';
  }
}
