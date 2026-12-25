/// Modların paylaştığı arayüzler tek yerden.
///
/// Tanımlar uygulamalarının yanında durur; yeni bir kamera, sensör, düğme ya da
/// yazı okuyucu eklerken yalnızca buradaki arayüzü uygulamak yeterlidir.
library;

/// Kamera kareleri: telefon kamerası, ESP32-CAM.
export '../../services/vision/frame_source.dart' show FrameSource, VisionFrame;

/// Mesafe: ultrasonik, VL53L1X taslağı, kutu alanından tahmin.
export '../../features/lost_item/domain/distance_source.dart' show DistanceSource, DistanceEstimate;

/// Donanım düğmesi: ses tuşu, BLE düğme iskeleti, benzetim.
export '../../services/hardware/hardware_trigger_source.dart' show HardwareTriggerSource, HardwareTrigger;

/// Kare kalite kapısı: karanlık, bulanık, parlak, kadraj dışı.
export 'frame_quality_gate.dart';

/// Yerel ağdaki görsel dil modeli (OpenAI uyumlu; Google bağımlılığı yok).
export '../../features/lost_item/data/openai_compatible_vlm_detector.dart' show OpenAiCompatibleVlmDetector, VlmTextResult;

/// Çevrimdışı yazı okuma: ambalaj, raf etiketi, fiş, POS ekranı.
export '../../features/market/domain/packaging_text.dart' show PackagingTextReader, PackagingText, PackagingLine;
