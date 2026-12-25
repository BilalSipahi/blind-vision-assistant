import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'package:dartcv4/dartcv.dart' as cv;

// Mat belleğine kopyasız bakışlar. Mat yok edildikten sonra kullanılmamalıdır.
Float32List floatsOf(cv.Mat m) => m.dataPtr.cast<ffi.Float>().asTypedList(m.total * m.channels);
Int32List intsOf(cv.Mat m) => m.dataPtr.cast<ffi.Int32>().asTypedList(m.total * m.channels);
Float64List doublesOf(cv.Mat m) => m.dataPtr.cast<ffi.Double>().asTypedList(m.total * m.channels);

/// Anahtar noktaların x,y konumları.
Float32List keyPointsXY(cv.VecKeyPoint kps, int n) {
  final o = Float32List(n * 2);
  for (var i = 0; i < n; i++) {
    final k = kps[i];
    o[2 * i] = k.x;
    o[2 * i + 1] = k.y;
    k.dispose();
  }
  return o;
}

cv.Mat pointsMat(List<double> xy) {
  final m = cv.Mat.zeros(xy.length ~/ 2, 1, cv.MatType.CV_32FC2);
  floatsOf(m).setAll(0, xy);
  return m;
}
