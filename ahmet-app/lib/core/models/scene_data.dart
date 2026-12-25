import 'depth_zone_summary.dart';
import 'detection_result.dart';

/// Son kamera karelerinden biriken sahne verisi (görüntü hattı uygular).
///
/// Değerler bayatlayınca boş döner: eski bir karenin engeli veya metni "şu an
/// görünen" diye okunmamalı.
abstract interface class SceneData {
  /// Çevre analizi (YOLO) şu an güncel mi? `false` iken boş [latestDetections]
  /// "engel yok" anlamına GELMEZ.
  bool get hasFreshScene;
  List<DetectionResult> get latestDetections;
  DepthZoneSummary? get latestDepthSummary;
  String get latestOcrRawText;
}
