import 'dart:typed_data';

import '../../../services/vision/frame_source.dart';

/// Android YUV_420_888 karesini (3 düzlem, satır ve piksel adımlı) sıkışık
/// NV21 baytlarına çevirir: önce `width*height` Y, sonra V/U sırayla.
///
/// Bilal'in `para_tanima` paketi kareyi bu biçimde ister. Kare YUV değilse
/// veya düzlemler eksikse `null` döner.
Uint8List? yuv420ToNv21(VisionFrame frame) {
  final planes = frame.yuvPlanes;
  final w = frame.width, h = frame.height;
  if (planes == null || planes.length < 3 || w <= 0 || h <= 0) return null;
  final y = planes[0], u = planes[1], v = planes[2];
  final cw = w ~/ 2, ch = h ~/ 2;
  final out = Uint8List(w * h + 2 * cw * ch);

  // Y düzlemi: satır adımı genişlikten büyük olabilir.
  if (y.bytesPerRow == w && y.bytes.length >= w * h) {
    out.setRange(0, w * h, y.bytes);
  } else {
    for (var r = 0; r < h; r++) {
      final start = r * y.bytesPerRow;
      if (start + w > y.bytes.length) return null;
      out.setRange(r * w, r * w + w, y.bytes, start);
    }
  }

  // UV: NV21 = V,U,V,U...
  final ups = u.bytesPerPixel ?? 1, vps = v.bytesPerPixel ?? 1;
  var o = w * h;
  for (var r = 0; r < ch; r++) {
    final ur = r * u.bytesPerRow, vr = r * v.bytesPerRow;
    for (var c = 0; c < cw; c++) {
      final vi = vr + c * vps, ui = ur + c * ups;
      if (vi >= v.bytes.length || ui >= u.bytes.length) return null;
      out[o++] = v.bytes[vi];
      out[o++] = u.bytes[ui];
    }
  }
  return out;
}
