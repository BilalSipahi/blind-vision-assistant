import '../../../core/models/app_mode.dart';
import '../../../core/models/depth_zone_summary.dart';
import '../../../services/audio/binaural_synthesizer.dart' show Earcon;
import '../../../services/vision/yolo_service.dart';
import '../../market/application/market_session.dart';
import '../../market/domain/barcode.dart';
import '../../market/domain/market_command.dart';
import '../../market/domain/packaging_text.dart';
import '../mode_controller.dart';

/// Market: ürün tarama, ambalaj ve fiyat etiketi okuma, sepet ve liste.
///
/// İş mantığı [MarketSession]'dadır; burada mod olayları ona aktarılır. Ek mod
/// açmadan trafik ışığı rengi ve yaya geçidi de kontrol edilir.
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

  @override
  void onBarcode(ProductBarcode code, DateTime now) =>
      services.market?.onBarcode(code, now);

  @override
  void onPackagingText(PackagingText text, DateTime now) =>
      services.market?.onPackagingText(text, now);

  /// Sesli market komutu; ürünle ilgili değilse `null`.
  Future<String?> handle(MarketCommand command) async => services.market?.handle(command);

  @override
  void onExit() {
    services.market?.exit();
    super.onExit();
  }

  @override
  String buildSummary() =>
      services.market?.summary() ?? 'Ürün görünmüyor. Barkodu kameraya tutun.';
}
