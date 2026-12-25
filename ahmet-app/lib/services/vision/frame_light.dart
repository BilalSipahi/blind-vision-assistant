import 'dart:math' as math;

import '../../core/models/depth_zone_summary.dart';
import 'frame_source.dart';

/// Engel modeli çalışmayan modlarda (Para, Market) karanlık ve kapalı kamera
/// denetimi: parlaklık doğrudan kareden, seyrek örneklerle ölçülür.
abstract final class FrameLight {
  static const int _samples = 1200;

  /// Yalnızca ışık alanları dolu özet; kare YUV değilse `null`.
  static DepthZoneSummary? measure(VisionFrame frame) {
    final luma = frame.isYuv420 ? frame.yuvPlanes!.first.bytes : null;
    if (luma == null || luma.isEmpty) return null;
    final step = math.max(1, luma.length ~/ _samples);
    var n = 0, sum = 0, squares = 0;
    for (var i = 0; i < luma.length; i += step) {
      final v = luma[i];
      n++;
      sum += v;
      squares += v * v;
    }
    final mean = sum / n;
    return DepthZoneSummary(
      leftProximity: 0,
      centerProximity: 0,
      rightProximity: 0,
      hasCloseLeft: false,
      hasCloseCenter: false,
      hasCloseRight: false,
      avgLuma: mean,
      lumaStd: math.sqrt(math.max(0, squares / n - mean * mean)),
    );
  }
}
