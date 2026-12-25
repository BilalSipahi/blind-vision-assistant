import 'dart:async';

import '../../../core/engines/text_cleaner.dart';
import '../../../core/models/app_mode.dart';
import '../../../core/models/depth_zone_summary.dart';
import '../../../core/text/turkish_text.dart';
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

  /// Kamera aynı etikete bakmaya devam ederken metnin yeniden okunma aralığı.
  static const Duration repeatAfter = Duration(seconds: 12);

  /// Bu kadar benzer iki okuma aynı etiket sayılır (OCR her karede birkaç
  /// harfi farklı okur).
  static const double sameTextSimilarity = 0.6;

  Set<String> _lastReadWords = const <String>{};
  DateTime _lastReadAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _speechInFlight = false;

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
  static String? spokenTextFor(OcrScanResult result, {DateTime? now}) {
    final date = result.expirationDate;
    final spoken = date != null
        ? '${TextCleaner.describeExpiration(result.rawFullText, now: now) ?? 'Son kullanma tarihi $date.'} '
            '${result.centralCleanText ?? ''}'
        : result.centralCleanText;
    if (spoken == null || spoken.trim().isEmpty) return null;
    return spoken.trim();
  }

  @override
  void onOcrResult(OcrScanResult result, DateTime now) {
    if (feedbackSuppressed) return;
    final spoken = spokenTextFor(result, now: now);
    if (spoken == null) return;
    host.showStatus('Metin: $spoken');
    if (_speechInFlight || _alreadyRead(spoken, now)) return;
    unawaited(_read(spoken, now));
  }

  Future<void> _read(String text, DateTime now) async {
    _speechInFlight = true;
    try {
      final spoken = await services.audio.speak(
        text,
        priority: AudioPriority.normalAnnouncement,
      );
      // Kanal meşguldüyse okunmuş sayılmaz; sonraki karede yeniden denenir.
      if (!spoken) return;
      _lastReadWords = _wordsOf(text);
      _lastReadAt = now;
    } finally {
      _speechInFlight = false;
    }
  }

  bool _alreadyRead(String text, DateTime now) {
    if (_lastReadWords.isEmpty || now.difference(_lastReadAt) >= repeatAfter) {
      return false;
    }
    final words = _wordsOf(text);
    final common = words.intersection(_lastReadWords).length;
    final total = words.union(_lastReadWords).length;
    return total > 0 && common / total >= sameTextSimilarity;
  }

  static Set<String> _wordsOf(String text) =>
      normalizeTurkish(text).split(' ').where((w) => w.isNotEmpty).toSet();

  @override
  void onExit() {
    _lastReadWords = const <String>{};
    super.onExit();
  }

  @override
  String buildSummary() {
    final raw = services.scene.latestOcrRawText.trim();
    return raw.isNotEmpty
        ? 'Okunan metin: $raw'
        : 'Henüz okunabilir metin algılanmadı.';
  }
}
