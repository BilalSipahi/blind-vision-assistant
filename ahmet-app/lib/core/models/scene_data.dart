import 'depth_zone_summary.dart';
import 'detection_result.dart';

/// Son kamera karelerinden biriken sahne verisi (görüntü hattı uygular).
abstract interface class SceneData {
  List<DetectionResult> get latestDetections;
  DepthZoneSummary? get latestDepthSummary;
  String get latestOcrRawText;
}
