import 'dart:isolate';

import 'package:image/image.dart' as img;

import '../../../core/contracts/frame_quality_gate.dart';
import '../../../services/vision/frame_source.dart';
import '../../lost_item/data/frame_image.dart';
import '../../lost_item/data/frame_quality.dart';
import '../../lost_item/domain/item_detector.dart';
import '../domain/market_quality.dart';
import '../domain/packaging_text.dart';

/// Karanlık/bulanık ölçümüne parlama ve kadraj denetimini ekler.
///
/// Parlama: kare 16×16 bölgeye ayrılır; pikselleri neredeyse tamamen patlamış
/// (bembeyaz) bölgeler sayılır. Beyaz ambalaj normal pozlamada bu kadar
/// parlamaz. Eşikler gerçek ambalajlarla telefonda ayarlanmalıdır.
class MarketQualityAnalyzer implements FrameQualityGate {
  const MarketQualityAnalyzer({
    this.base = const FrameQualityAnalyzer(),
    this.glareAbove = 0.03,
    this.whiteLevel = 250,
  });

  final FrameQualityAnalyzer base;
  final double glareAbove;
  final int whiteLevel;

  static const int _grid = 16;

  MarketQualityReport analyze(img.Image image) {
    final b = base.analyze(image);
    var tiles = 0, glareTiles = 0;
    final byZone = <int>[0, 0, 0];
    final tw = image.width / _grid, th = image.height / _grid;
    if (tw >= 1 && th >= 1) {
      for (var ty = 0; ty < _grid; ty++) {
        for (var tx = 0; tx < _grid; tx++) {
          var n = 0, white = 0;
          for (var y = (ty * th).floor(); y < ((ty + 1) * th).floor(); y++) {
            for (var x = (tx * tw).floor(); x < ((tx + 1) * tw).floor(); x++) {
              final p = image.getPixel(x, y);
              n++;
              if (p.r >= whiteLevel && p.g >= whiteLevel && p.b >= whiteLevel) white++;
            }
          }
          tiles++;
          if (n > 0 && white * 10 >= n * 7) {
            glareTiles++;
            byZone[ty * 3 ~/ _grid]++;
          }
        }
      }
    }
    final ratio = tiles == 0 ? 0.0 : glareTiles / tiles;
    final issue = switch (b.issue) {
      FrameQualityIssue.occluded => MarketQualityIssue.covered,
      FrameQualityIssue.dark => MarketQualityIssue.dark,
      // Büyük parlama yazıyı silerek netlik ölçüsünü de düşürür: asıl neden odur.
      FrameQualityIssue.blurry => ratio >= glareAbove ? MarketQualityIssue.glare : MarketQualityIssue.blurry,
      null => ratio >= glareAbove ? MarketQualityIssue.glare : null,
    };
    var zone = 0;
    for (var i = 1; i < 3; i++) {
      if (byZone[i] > byZone[zone]) zone = i;
    }
    return MarketQualityReport(
      meanLuma: b.meanLuma,
      sharpness: b.sharpness,
      glareRatio: ratio,
      glareZone: glareTiles == 0 ? null : GlareZone.values[zone],
      issue: issue,
    );
  }

  /// Kareyi arka plan isolate'inde küçültüp ölçer; çözülemezse `null`.
  @override
  Future<MarketQualityReport?> analyzeFrame(VisionFrame frame) => Isolate.run(() {
        final image = FrameImageConverter.toRgb(frame, maxSide: 480);
        return image == null ? null : analyze(image);
      });

  /// Yazı satırları karenin kenarına dayanıyorsa ambalaj kadraja sığmamıştır.
  static bool isCropped(PackagingText text) {
    if (text.lines.length < 3) return false;
    final touching = text.lines.where((l) => l.left <= 0.01 || l.right >= 0.99).length;
    return touching * 3 >= text.lines.length;
  }
}
