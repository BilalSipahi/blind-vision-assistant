import 'dart:math' as math;

import 'package:image/image.dart' as img;

import '../domain/item_detector.dart';

/// Ortam ışığı (test kaydındaki `ortam_isigi` alanı).
enum AmbientLight {
  dark('karanlik'),
  dim('los'),
  bright('aydinlik');

  const AmbientLight(this.logName);
  final String logName;
}

/// Bir karenin parlaklık ve netlik ölçümü.
class FrameQualityReport {
  const FrameQualityReport({
    required this.meanLuma,
    required this.lumaStdDev,
    required this.sharpness,
    this.issue,
  });

  /// Ortalama parlaklık (0–255).
  final double meanLuma;

  /// Parlaklık dağılımı; çok düşükse kare tek düze (mercek kapalı).
  final double lumaStdDev;

  /// Laplace varyansı; düşükse kare bulanık.
  final double sharpness;

  /// `null` ise kare VLM'e gönderilebilir.
  final FrameQualityIssue? issue;

  AmbientLight get ambientLight => meanLuma < 50
      ? AmbientLight.dark
      : meanLuma < 100
          ? AmbientLight.dim
          : AmbientLight.bright;
}

/// Kare karanlık, bulanık ya da kapalıysa VLM'e sorulmaz: görüntü kötüyken
/// model "var" uydurabilir. Eşikler 256–512 piksellik kareler içindir.
class FrameQualityAnalyzer {
  const FrameQualityAnalyzer({
    this.darkBelow = 35,
    this.occludedBelow = 25,
    this.occludedStdDevBelow = 8,
    this.blurryBelow = 40,
  });

  final double darkBelow;
  final double occludedBelow;
  final double occludedStdDevBelow;
  final double blurryBelow;

  FrameQualityReport analyze(img.Image image) {
    final w = image.width, h = image.height;
    if (w < 3 || h < 3) {
      return const FrameQualityReport(meanLuma: 0, lumaStdDev: 0, sharpness: 0, issue: FrameQualityIssue.occluded);
    }
    final luma = List<double>.filled(w * h, 0);
    var sum = 0.0;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final p = image.getPixel(x, y);
        final l = 0.299 * p.r + 0.587 * p.g + 0.114 * p.b;
        luma[y * w + x] = l.toDouble();
        sum += l;
      }
    }
    final mean = sum / luma.length;
    var varSum = 0.0;
    for (final l in luma) {
      varSum += (l - mean) * (l - mean);
    }
    final std = math.sqrt(varSum / luma.length);

    var lapSum = 0.0, lapSq = 0.0, n = 0;
    for (var y = 1; y < h - 1; y++) {
      for (var x = 1; x < w - 1; x++) {
        final i = y * w + x;
        final lap = luma[i - 1] + luma[i + 1] + luma[i - w] + luma[i + w] - 4 * luma[i];
        lapSum += lap;
        lapSq += lap * lap;
        n++;
      }
    }
    final lapMean = lapSum / n;
    final sharpness = lapSq / n - lapMean * lapMean;

    FrameQualityIssue? issue;
    if (mean < occludedBelow && std < occludedStdDevBelow) {
      issue = FrameQualityIssue.occluded;
    } else if (mean < darkBelow) {
      issue = FrameQualityIssue.dark;
    } else if (sharpness < blurryBelow) {
      issue = FrameQualityIssue.blurry;
    }
    return FrameQualityReport(meanLuma: mean, lumaStdDev: std, sharpness: sharpness, issue: issue);
  }
}
