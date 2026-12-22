import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../../../services/vision/frame_source.dart';

/// Kamera karesini küçük, dik (döndürülmüş) bir RGB görüntüye çevirir.
///
/// VLM'e gidecek JPEG, kalite ölçümü ve renk süzgeci bunu kullanır. Küçültme
/// dönüşüm sırasında yapılır (her pikseli dönüştürmez), bu yüzden ucuzdur.
class FrameImageConverter {
  const FrameImageConverter._();

  /// Uzun kenarı en fazla [maxSide] olan RGB görüntü; desteklenmeyen biçimde `null`.
  static img.Image? toRgb(VisionFrame frame, {int maxSide = 512}) {
    if (frame.isJpeg) {
      final bytes = frame.jpegBytes!;
      if (bytes.isEmpty) return null;
      final decoded = img.decodeJpg(bytes);
      if (decoded == null) return null;
      return _rotate(_fit(decoded, maxSide), frame.rotation);
    }
    final planes = frame.yuvPlanes;
    if (planes == null || planes.isEmpty || frame.width <= 0 || frame.height <= 0) return null;
    final step = math.max(1, (math.max(frame.width, frame.height) / maxSide).ceil());
    final outW = frame.width ~/ step;
    final outH = frame.height ~/ step;
    if (outW <= 0 || outH <= 0) return null;
    final out = img.Image(width: outW, height: outH);

    if (frame.isYuv420) {
      final y = planes[0], u = planes[1], v = planes[2];
      final uvPixel = u.bytesPerPixel ?? 1;
      for (var oy = 0; oy < outH; oy++) {
        final sy = oy * step;
        for (var ox = 0; ox < outW; ox++) {
          final sx = ox * step;
          final yi = sy * y.bytesPerRow + sx;
          final uvi = (sy >> 1) * u.bytesPerRow + (sx >> 1) * uvPixel;
          if (yi >= y.bytes.length || uvi >= u.bytes.length || uvi >= v.bytes.length) continue;
          final yy = y.bytes[yi].toDouble();
          final uu = u.bytes[uvi] - 128.0;
          final vv = v.bytes[uvi] - 128.0;
          out.setPixelRgb(
            ox,
            oy,
            (yy + 1.402 * vv).round().clamp(0, 255),
            (yy - 0.344136 * uu - 0.714136 * vv).round().clamp(0, 255),
            (yy + 1.772 * uu).round().clamp(0, 255),
          );
        }
      }
    } else {
      // Tek düzlem: iOS BGRA8888.
      final p = planes[0];
      for (var oy = 0; oy < outH; oy++) {
        for (var ox = 0; ox < outW; ox++) {
          final i = (oy * step) * p.bytesPerRow + (ox * step) * 4;
          if (i + 2 >= p.bytes.length) continue;
          out.setPixelRgb(ox, oy, p.bytes[i + 2], p.bytes[i + 1], p.bytes[i]);
        }
      }
    }
    return _rotate(out, frame.rotation);
  }

  /// [toRgb]'yi ayrı bir isolate'te çalıştırır (arayüz takılmaz).
  static Future<img.Image?> toRgbInBackground(VisionFrame frame, {int maxSide = 512}) =>
      Isolate.run(() => toRgb(frame, maxSide: maxSide));

  /// VLM'e gidecek JPEG.
  static Uint8List encodeJpeg(img.Image image, {int quality = 80}) =>
      img.encodeJpg(image, quality: quality);

  static img.Image _fit(img.Image image, int maxSide) {
    final longest = math.max(image.width, image.height);
    if (longest <= maxSide) return image;
    return image.width >= image.height
        ? img.copyResize(image, width: maxSide)
        : img.copyResize(image, height: maxSide);
  }

  static img.Image _rotate(img.Image image, int rotation) {
    final r = ((rotation % 360) + 360) % 360;
    return r == 0 ? image : img.copyRotate(image, angle: r);
  }
}
