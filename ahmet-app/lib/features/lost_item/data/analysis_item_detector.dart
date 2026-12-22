import '../../../core/engines/lost_item_catalog.dart';
import '../../../core/models/detection_result.dart';
import '../../../services/vision/frame_source.dart';
import '../../../services/vision/yolo_service.dart';
import '../domain/item_detector.dart';
import '../domain/item_lexicon.dart';

/// Cihaz içi katman: görüntü hattının (YOLO) son karedeki tespitlerinden
/// hedefle eşleşenleri seçer. Modeli kendisi çalıştırmaz; kareyi
/// `VisionPipelineService` zaten işler.
///
/// Eşleşme iki yoldan: (1) şu an yüklü BV40 modelinin etiketleri
/// ([LostItemCatalog]), (2) COCO modeli yüklüyse `labels.txt` etiketlerinin
/// sözlükteki sınıf numarası ([ItemLexicon]).
class AnalysisItemDetector implements ItemDetector {
  AnalysisItemDetector({required this.displayLabel, this.cocoModelLoaded = false});

  /// Ham model etiketi → Türkçe görünen ad (`DecisionEngine.getDisplayLabel`).
  final String? Function(String rawLabel) displayLabel;

  /// Kayıp Eşya modunda COCO (yolo11n) modeli yüklü mü?
  bool cocoModelLoaded;

  FrameAnalysisResult? _latest;

  /// Hattan gelen son kare analizi.
  set latest(FrameAnalysisResult? value) => _latest = value;

  @override
  DetectorLayer get layer => DetectorLayer.onDevice;

  @override
  DetectorAvailability get availability => DetectorAvailability.ready;

  @override
  bool canHandle(ItemQuery query) =>
      LostItemCatalog.isSupported(query.target) || (cocoModelLoaded && query.inModelVocabulary);

  @override
  Future<ItemDetectionResult> detect(ItemQuery query, VisionFrame frame) async =>
      ItemDetectionResult(layer: DetectorLayer.onDevice, detections: match(query, _latest?.detections ?? const []));

  /// Hedefle eşleşen kutular, büyükten küçüğe (büyük = yakın).
  List<ItemDetection> match(ItemQuery query, List<DetectionResult> detections) {
    final catalogLabels = LostItemCatalog.supportedItems[query.target];
    final out = <ItemDetection>[];
    for (final d in detections) {
      final shown = displayLabel(d.label) ?? d.label;
      var ok = catalogLabels != null && catalogLabels.contains(shown);
      int? classIndex;
      if (!ok && cocoModelLoaded && query.cocoClasses.isNotEmpty) {
        final entry = ItemLexicon.matchRaw(d.label)?.entry ?? ItemLexicon.matchRaw(shown)?.entry;
        final hit = entry?.cocoClasses.where(query.cocoClasses.contains);
        if (hit != null && hit.isNotEmpty) {
          ok = true;
          classIndex = hit.first;
        }
      }
      if (!ok) continue;
      out.add(ItemDetection(
        label: shown,
        confidence: d.confidence,
        left: d.left,
        top: d.top,
        right: d.right,
        bottom: d.bottom,
        layer: DetectorLayer.onDevice,
        classIndex: classIndex,
      ));
    }
    out.sort((a, b) => b.area.compareTo(a.area));
    return out;
  }

  @override
  Future<void> dispose() async {}
}
