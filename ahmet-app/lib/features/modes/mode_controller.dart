import 'package:para_tanima/para_tanima.dart' show MoneyResult;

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
import '../../services/vision/frame_source.dart';
import '../../services/vision/ocr_vision_service.dart';
import '../../services/vision/yolo_service.dart';
import '../lost_item/application/lost_item_controller.dart';
import '../lost_item/domain/distance_source.dart';
import '../lost_item/domain/item_detector.dart';
import '../lost_item/evaluation/trial_log_controller.dart';
import '../market/application/market_session.dart';
import '../market/domain/barcode.dart';
import '../market/domain/packaging_text.dart';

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

  /// Kayıp eşya aramasının seyreltilmiş özet durumu (Riverpod denetleyicisine).
  void reportLostItem(LostItemSnapshot snapshot);

  /// Kayıp eşya aramasının söyleyeceği tek seferlik cümle.
  void announceLostItem(String text, {bool important = false});

  /// Arama bitti / iptal: özet durum temizlenir.
  void clearLostItem();
}

VisionFrame? _noFrame() => null;
String _noMedication() => 'İlaç kaydı yok.';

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
    this.latestFrame = _noFrame,
    this.vlmDetector,
    this.tofSensor,
    this.trialSink,
    this.medicationSummary = _noMedication,
    this.market,
    this.selectItemModel,
    this.householdModelAvailable,
    this.setMoneyScanning,
  });

  final DecisionEngine decisionEngine;
  final CurrencyVisionEngine currencyEngine;
  final ObjectFinderEngine objectFinder;
  final AudioCoordinator audio;
  final HapticService haptics;
  final SceneData scene;
  final SensorReading? Function() latestSensorReading;
  final String? Function() currentAddress;

  /// Kameradan son gelen kare (VLM ve renk süzgeci için).
  final VisionFrame? Function() latestFrame;

  /// Yerel ağdaki VLM katmanı (yoksa yalnızca cihaz içi model).
  final ItemDetector? vlmDetector;

  /// VL53L1X lazer mesafe sensörü (UUID'ler kesinleşince).
  final DistanceSource? tofSensor;

  /// Kayıp eşya deneme kaydı (test ayarlarından açılır).
  final LostItemTrialSink? trialSink;

  /// Hatırlatıcı: üç vaktin bugünkü durumu.
  final String Function() medicationSummary;

  /// Market: barkod, ambalaj, alerjen, fiyat, sepet oturumu.
  final MarketSession? market;

  /// Kayıp Eşya: aranan eşyayı tanıyan modeli yükletir.
  final void Function(YoloModel model)? selectItemModel;

  /// 80 sınıflı ev eşyası modeli kullanılabilir mi?
  final bool Function()? householdModelAvailable;

  /// Para: fiş okunurken para motorunu durdurur.
  final void Function(bool enabled)? setMoneyScanning;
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

  /// Dikey kaydırmayla gezilen alt işlevlerin adları; yoksa boş.
  List<String> get subFunctions => const <String>[];
  int get subFunctionIndex => 0;

  /// Alt işleve geçer ve söylenecek cümleyi verir.
  Future<String> selectSubFunction(int index) async => subFunctions[index];

  /// "Dur": süren işi bitirir. Durduracak bir şey yoksa `null`.
  String? stopActive() => null;

  /// YOLO + MiDaS karesi.
  void onFrameAnalysis(FrameAnalysisResult analysis, DateTime now) {}

  /// Para modelleri karesi (eski Kotlin motoru).
  void onCurrencyDetections(List<DetectionResult> detections, DateTime now) {}

  /// Bilal'in `para_tanima` motorunun karesi (madeni para + banknot).
  void onMoneyResult(MoneyResult result, DateTime now) {}

  /// OCR sonucu.
  void onOcrResult(OcrScanResult result, DateTime now) {}

  /// Karede görülen ürün barkodu (market modu).
  void onBarcode(ProductBarcode code, DateTime now) {}

  /// Karede okunan ambalaj / etiket yazısı (market modu).
  void onPackagingText(PackagingText text, DateTime now) {}

  /// Başka moda geçilirken çağrılır.
  void onExit() {}

  /// Konuşma ve sonarın o an susturulmuş olup olmadığı.
  bool get feedbackSuppressed => host.isMuted || host.isDropBeaconActive;
}
