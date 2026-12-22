import 'dart:math' as math;

import 'package:image/image.dart' as img;

import '../domain/item_detector.dart';

/// Kutu içi renk ölçümü sonucu.
class ColorScore {
  const ColorScore({required this.targetShare, required this.dominant, required this.shares});

  /// Kutu ortasındaki piksellerin istenen renk ailesine düşen oranı (0–1).
  final double targetShare;

  /// En baskın renk.
  final ItemColor? dominant;
  final Map<ItemColor, double> shares;
}

/// Cihaz içi tespit kutusunu hafif HSV analiziyle renge göre süzer
/// ("mavi bardak": masadaki beyaz bardağı eler). Kutunun kenarları arka plan
/// içerdiği için yalnızca ortadaki %60'lık bölge ölçülür.
class ColorFilter {
  const ColorFilter({this.minShare = 0.25, this.innerFraction = 0.6});

  /// Bu oranın altında renk "uyuşmuyor" sayılır.
  final double minShare;
  final double innerFraction;

  /// Renk ailesi: lacivert mavidir, gümüş gridir, altın sarıdır…
  static const Map<ItemColor, Set<ItemColor>> _family = <ItemColor, Set<ItemColor>>{
    ItemColor.blue: {ItemColor.blue, ItemColor.navy},
    ItemColor.navy: {ItemColor.navy, ItemColor.blue, ItemColor.black},
    ItemColor.gray: {ItemColor.gray, ItemColor.silver},
    ItemColor.silver: {ItemColor.silver, ItemColor.gray, ItemColor.white},
    ItemColor.gold: {ItemColor.gold, ItemColor.yellow, ItemColor.orange},
    ItemColor.yellow: {ItemColor.yellow, ItemColor.gold},
    ItemColor.beige: {ItemColor.beige, ItemColor.white, ItemColor.brown},
    ItemColor.brown: {ItemColor.brown, ItemColor.orange},
    ItemColor.pink: {ItemColor.pink, ItemColor.red},
    ItemColor.red: {ItemColor.red, ItemColor.pink},
  };

  ColorScore score(img.Image image, ItemDetection box, ItemColor target) {
    final bw = box.right - box.left, bh = box.bottom - box.top;
    final pad = (1 - innerFraction) / 2;
    final x0 = ((box.left + bw * pad) * image.width).floor().clamp(0, image.width - 1);
    final x1 = ((box.right - bw * pad) * image.width).ceil().clamp(x0 + 1, image.width);
    final y0 = ((box.top + bh * pad) * image.height).floor().clamp(0, image.height - 1);
    final y1 = ((box.bottom - bh * pad) * image.height).ceil().clamp(y0 + 1, image.height);

    final counts = <ItemColor, int>{};
    var total = 0;
    // En fazla ~2500 piksel örneklenir.
    final step = math.max(1, math.sqrt((x1 - x0) * (y1 - y0) / 2500).floor());
    for (var y = y0; y < y1; y += step) {
      for (var x = x0; x < x1; x += step) {
        final p = image.getPixel(x, y);
        final c = classify(p.r.toDouble(), p.g.toDouble(), p.b.toDouble());
        counts[c] = (counts[c] ?? 0) + 1;
        total++;
      }
    }
    if (total == 0) return const ColorScore(targetShare: 0, dominant: null, shares: {});
    final shares = {for (final e in counts.entries) e.key: e.value / total};
    final family = _family[target] ?? {target};
    final targetShare = family.fold<double>(0, (a, c) => a + (shares[c] ?? 0));
    ItemColor? dominant;
    var best = 0.0;
    shares.forEach((c, s) {
      if (s > best) {
        best = s;
        dominant = c;
      }
    });
    return ColorScore(targetShare: targetShare.clamp(0.0, 1.0), dominant: dominant, shares: shares);
  }

  bool matches(img.Image image, ItemDetection box, ItemColor target) =>
      score(image, box, target).targetShare >= minShare;

  /// Tek pikseli renk adına çevirir (0–255 RGB).
  static ItemColor classify(double r, double g, double b) {
    final maxC = math.max(r, math.max(g, b)) / 255;
    final minC = math.min(r, math.min(g, b)) / 255;
    final v = maxC;
    final delta = maxC - minC;
    final s = maxC == 0 ? 0.0 : delta / maxC;
    if (v < 0.2) return ItemColor.black;
    if (s < 0.18) {
      if (v > 0.82) return ItemColor.white;
      return ItemColor.gray;
    }
    double h;
    final rn = r / 255, gn = g / 255, bn = b / 255;
    if (maxC == rn) {
      h = 60 * (((gn - bn) / delta) % 6);
    } else if (maxC == gn) {
      h = 60 * (((bn - rn) / delta) + 2);
    } else {
      h = 60 * (((rn - gn) / delta) + 4);
    }
    if (h < 0) h += 360;

    if (h >= 20 && h < 50 && s < 0.4 && v > 0.7) return ItemColor.beige;
    if (h >= 10 && h < 45 && v < 0.6) return ItemColor.brown;
    if (h < 12 || h >= 345) return (s < 0.5 && v > 0.75) ? ItemColor.pink : ItemColor.red;
    if (h < 40) return ItemColor.orange;
    if (h < 70) return ItemColor.yellow;
    if (h < 165) return ItemColor.green;
    if (h < 255) return v < 0.45 ? ItemColor.navy : ItemColor.blue;
    if (h < 290) return ItemColor.purple;
    return ItemColor.pink;
  }
}
