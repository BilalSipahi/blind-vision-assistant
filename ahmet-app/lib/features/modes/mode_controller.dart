import '../../core/engines/currency_parser.dart';
import '../../core/engines/decision_engine.dart';
import '../../core/engines/object_finder_engine.dart';
import '../../core/models/app_mode.dart';
import '../../core/models/depth_zone_summary.dart';
import '../../core/models/detection_result.dart';
import '../../core/models/obstacle_alert.dart';
import '../../core/models/scene_data.dart';
import '../../core/models/sensor_reading.dart';
import '../../services/audio/audio_coordinator.dart';
import '../../services/audio/binaural_synthesizer.dart' show Earcon;
import '../../services/audio/haptic_service.dart';
import '../../services/vision/ocr_vision_service.dart';
import '../../services/vision/yolo_service.dart';

/// Mod denetleyicilerinin ekrana ve ortak geri bildirime eriştiği arayüz.
///
/// Ana ekran durumu bunu uygular; testlerde sahte bir uygulama kullanılır.
abstract interface class ModeHost {
  bool get isMuted;
  bool get isDropBeaconActive;
  bool get isListening;

  /// Ekranın alt kartındaki durum metni.
  void showStatus(String text);

  /// Kutu çizimi ve derinlik özeti (derinlik verilmezse eskisi korunur).
  void showDetections(
    List<DetectionResult> detections, {
    DepthZoneSummary? depth,
  });

  /// Radar çubuğu ve kırmızı çerçeve için etkin uyarı (`null` = temizle).
  void showAlert(ObstacleAlert? alert);

  /// Titreşim + konuşma/sonar; konuşamazsa uyarının bekleme süresini geri alır.
  Future<void> dispatchAlert(ObstacleAlert alert);
}

/// Mod denetleyicilerinin paylaştığı motorlar ve servisler.
class ModeServices {
  const ModeServices({
    required this.decisionEngine,
    required this.currencyEngine,
    required this.objectFinder,
    required this.audio,
    required this.haptics,
    required this.scene,
    required this.latestSensorReading,
    required this.currentAddress,
  });

  final DecisionEngine decisionEngine;
  final CurrencyVisionEngine currencyEngine;
  final ObjectFinderEngine objectFinder;
  final AudioCoordinator audio;
  final HapticService haptics;
  final SceneData scene;
  final SensorReading? Function() latestSensorReading;
  final String? Function() currentAddress;
}

/// Tek bir modun kare işleme ve özet davranışı.
///
/// Ortak işler (kamera sağlığı, ultrasonik şeffaf engel, mod geçişi, sesli
/// komutlar) ana ekranda kalır; moda özgü olan her şey alt sınıflardadır.
abstract class ModeController {
  ModeController(this.services, this.host);

  final ModeServices services;
  final ModeHost host;

  AppMode get mode;

  /// Moda girişte çalan kısa ses.
  Earcon get earcon;

  /// Çift dokunma / "Şimdi Oku": aktif modun kısa özeti.
  String buildSummary();

  /// YOLO + MiDaS karesi.
  void onFrameAnalysis(FrameAnalysisResult analysis, DateTime now) {}

  /// Para modelleri karesi.
  void onCurrencyDetections(List<DetectionResult> detections, DateTime now) {}

  /// OCR sonucu.
  void onOcrResult(OcrScanResult result, DateTime now) {}

  /// Başka moda geçilirken çağrılır.
  void onExit() {}

  /// Konuşma ve sonarın o an susturulmuş olup olmadığı.
  bool get feedbackSuppressed => host.isMuted || host.isDropBeaconActive;
}
