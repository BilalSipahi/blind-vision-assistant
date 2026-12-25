import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dartcv4/dartcv.dart' as cv;
import 'package:tflite_flutter/tflite_flutter.dart';

/// Kutu: x1,y1,x2,y2 (piksel), güven ve sınıf.
class Det {
  Det(this.x1, this.y1, this.x2, this.y2, this.conf, this.cls);
  final double x1, y1, x2, y2, conf;
  final int cls;

  double get w => x2 - x1;
  double get h => y2 - y1;

  double _inter(Det o) =>
      math.max(0.0, math.min(x2, o.x2) - math.max(x1, o.x1)) * math.max(0.0, math.min(y2, o.y2) - math.max(y1, o.y1));

  double iou(Det o) {
    final i = _inter(o);
    return i / math.max(w * h + o.w * o.h - i, 1e-6);
  }

  /// Bu kutunun ne kadarı [o] içinde kalıyor?
  double inside(Det o) => _inter(o) / math.max(w * h, 1e-6);
}

/// Görüntü alan (NHWC, RGB 0..1) TFLite modeli; istenirse yanında birkaç sayı daha alır.
class TfliteModel {
  TfliteModel(Uint8List bytes, int threads) : _it = _open(bytes, threads) {
    _it.allocateTensors();
    final shapes = <List<int>>[for (final t in _it.getInputTensors()) t.shape];
    _image = shapes.indexWhere((s) => s.length == 4);
    _extra = shapes.indexWhere((s) => s.length == 2);
    height = shapes[_image][1];
    width = shapes[_image][2];
  }

  // XNNPACK burada elle eklenmez: tflite_flutter 0.12.1 eksik bir ayar yapısı gönderir ve uygulama çöker.
  // TFLite hızlandırıcıyı zaten kendisi devreye alır.
  static Interpreter _open(Uint8List bytes, int threads) =>
      Interpreter.fromBuffer(bytes, options: InterpreterOptions()..threads = threads);

  final Interpreter _it;
  late final int width, height, _image, _extra;

  List<int> get outShape => _it.getOutputTensor(0).shape;

  /// [bgr] tam olarak width×height boyutunda, 3 kanallı olmalıdır. [turned] görüntüyü baş aşağı verir.
  Float32List run(cv.Mat bgr, {List<double>? extra, bool turned = false}) {
    final src = bgr.data, x = Float32List(width * height * 3);
    for (var i = 0; i < x.length; i += 3) {
      final j = turned ? x.length - 3 - i : i;
      x[j] = src[i + 2] / 255;
      x[j + 1] = src[i + 1] / 255;
      x[j + 2] = src[i] / 255;
    }
    _it.getInputTensor(_image).data = x.buffer.asUint8List();
    if (_extra >= 0 && extra != null) {
      _it.getInputTensor(_extra).data = Float32List.fromList(extra).buffer.asUint8List();
    }
    _it.invoke();
    final o = Uint8List.fromList(_it.getOutputTensor(0).data);
    return o.buffer.asFloat32List();
  }

  void close() => _it.close();
}

/// YOLOv8 çıktısını çözer; [toImage] model pikselini kare pikseline çevirir.
List<Det> decodeYolo(
  Float32List o,
  List<int> shape,
  int inW,
  int inH,
  double conf,
  double iou,
  int fw,
  int fh,
  (double, double) Function(double x, double y) toImage,
) {
  final a = shape[1], b = shape[2];
  final colsFirst = a < b; // [1, 4+sınıf, kutu]
  final cols = colsFirst ? a : b, n = colsFirst ? b : a;
  double at(int i, int c) => colsFirst ? o[c * n + i] : o[i * cols + c];
  final raw = <(double, double, double, double, double, int)>[];
  var big = 0.0;
  for (var i = 0; i < n; i++) {
    var best = 0.0, k = -1;
    for (var c = 4; c < cols; c++) {
      final v = at(i, c);
      if (v > best) {
        best = v;
        k = c - 4;
      }
    }
    if (best < conf || k < 0) continue;
    final w = at(i, 2), h = at(i, 3);
    big = math.max(big, math.max(w, h));
    raw.add((at(i, 0), at(i, 1), w, h, best, k));
  }
  if (raw.isEmpty) return <Det>[];
  final sx = big <= 2 ? inW.toDouble() : 1.0, sy = big <= 2 ? inH.toDouble() : 1.0;
  double cx(double v) => v.clamp(0.0, fw - 1.0);
  double cy(double v) => v.clamp(0.0, fh - 1.0);
  final d = <Det>[
    for (final (x, y, w, h, s, k) in raw)
      () {
        final (x1, y1) = toImage((x - w / 2) * sx, (y - h / 2) * sy);
        final (x2, y2) = toImage((x + w / 2) * sx, (y + h / 2) * sy);
        return Det(cx(x1), cy(y1), cx(x2), cy(y2), s, k);
      }()
  ]..sort((p, q) => q.conf.compareTo(p.conf));
  final keep = <Det>[];
  for (final c in d) {
    if (keep.every((k) => c.iou(k) <= iou)) keep.add(c);
  }
  return keep;
}
