import 'dart:async';

import '../../../core/engines/currency_parser.dart';
import '../../../core/models/app_mode.dart';
import '../../../core/models/detection_result.dart';
import '../../../services/audio/audio_coordinator.dart';
import '../../../services/audio/binaural_synthesizer.dart' show Earcon;
import '../../../services/vision/ocr_vision_service.dart';
import '../mode_controller.dart';

/// Para ve Ödeme: madeni para + banknot modelleri, OCR ile tamamlanır.
///
/// Doğrulanmamış banknot tutarı ne söylenir ne ekrana yazılır ("tekrar et"
/// ekrandaki yazıyı okur); kural [CurrencyVisionEngine] içindedir.
class MoneyMode extends ModeController {
  MoneyMode(super.services, super.host);

  /// Para modeli bu süre içinde para bulduysa OCR aynı şeyi tekrar söylemez.
  static const Duration ocrQuietAfterVisionHit = Duration(milliseconds: 2500);

  /// Para görünmüyorsa "taranıyor" yazısı için beklenecek süre.
  static const Duration scanningBannerDelay = Duration(milliseconds: 2200);

  DateTime _lastVisionHitAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// Son karenin sonucu. Özet bunu okur; aynı kareyi yeniden değerlendirmek
  /// onu ikinci kare sayıp tutarı erken doğrulardı.
  CurrencyEvaluation? _lastEvaluation;

  @override
  AppMode get mode => AppMode.money;

  @override
  Earcon get earcon => Earcon.modeMoney;

  @override
  void onCurrencyDetections(List<DetectionResult> detections, DateTime now) {
    final eval = services.currencyEngine.evaluate(
      detections: detections,
      ocrRawText: services.scene.latestOcrRawText,
      now: now,
      speechChannelBusy: services.audio.isSpeechBusy,
    );
    _lastEvaluation = eval;
    // Reddedilen banknot da sayılır: OCR, kuralın söylemediği tutarı söylemesin.
    if (eval.items.isNotEmpty) _lastVisionHitAt = now;

    host.showDetections(eval.items.map((e) => e.detection).toList());
    host.showAlert(null);
    if (eval.items.isNotEmpty) {
      host.showStatus(eval.safeText);
    } else if (!host.isListening &&
        !host.isDropBeaconActive &&
        now.difference(_lastVisionHitAt) >= scanningBannerDelay) {
      host.showStatus('TL Madeni Para ve Banknot taranıyor...');
    }

    if (!feedbackSuppressed && eval.shouldSpeak) {
      unawaited(services.haptics.triggerModeSwitch());
      unawaited(
        services.audio.speak(
          eval.summaryText,
          priority: AudioPriority.normalAnnouncement,
        ),
      );
    }
  }

  @override
  void onOcrResult(OcrScanResult result, DateTime now) {
    if (feedbackSuppressed) return;
    if (now.difference(_lastVisionHitAt) < ocrQuietAfterVisionHit) return;
    final currency = result.currencyText;
    if (currency == null) return;
    host.showStatus('Para: $currency');
    unawaited(
      services.audio.speak(
        currency,
        priority: AudioPriority.normalAnnouncement,
      ),
    );
  }

  @override
  void onExit() => _lastEvaluation = null;

  @override
  String buildSummary() {
    final eval = _lastEvaluation;
    return eval != null && eval.items.isNotEmpty
        ? eval.safeText
        : 'Kamera önünde henüz Türk lirası algılanmadı. Paraları kameraya yaklaştır.';
  }
}
