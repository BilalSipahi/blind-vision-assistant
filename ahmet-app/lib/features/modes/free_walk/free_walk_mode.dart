import '../../../core/engines/decision_engine.dart';
import '../../../core/models/app_mode.dart';
import '../../../services/audio/binaural_synthesizer.dart' show Earcon;
import '../../../services/vision/yolo_service.dart';
import '../mode_controller.dart';

/// Serbest Yürüyüş: engel, merdiven ve derinlik uyarıları.
///
/// Detaylı çevre tarifi kendiliğinden okunmaz; çift dokunma veya
/// "detaylı anlat" ile [buildSummary] istenir.
class FreeWalkMode extends ModeController {
  FreeWalkMode(super.services, super.host);

  /// Uyarı yokken "önün açık" yazısı için son uyarıdan sonra beklenecek süre.
  static const Duration clearBannerDelay = Duration(milliseconds: 2200);

  DateTime _lastAlertAt = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  AppMode get mode => AppMode.freeWalk;

  @override
  Earcon get earcon => Earcon.modeFreeWalk;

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

    host.showDetections(analysis.detections, depth: analysis.depthSummary);
    host.showAlert(alert);
    if (alert != null) {
      _lastAlertAt = now;
      host.showStatus(
        alert.spokenMessage ??
            '${alert.directionText} ${alert.objectLabel}, '
                '${DecisionEngine.formatTurkishDistance(alert.distanceCm)}',
      );
      if (!host.isDropBeaconActive) host.dispatchAlert(alert);
    } else if (!host.isListening &&
        !host.isDropBeaconActive &&
        now.difference(_lastAlertAt) >= clearBannerDelay) {
      host.showStatus('Önün açık — çevre taranıyor.');
    }
  }

  @override
  String buildSummary() {
    final scene = services.scene;
    return services.decisionEngine.buildDetailedSceneDescription(
      detections: scene.latestDetections,
      depthSummary: scene.latestDepthSummary,
      sensorReading: services.latestSensorReading(),
      ocrRawText: scene.latestOcrRawText,
      currentAddress: services.currentAddress(),
      includeAddress: false,
    );
  }
}
