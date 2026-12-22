import 'package:flutter/foundation.dart';

/// Isolate'e gönderilen YUV420 dönüşüm girdisi (yalnızca basit tipler içerir).
class Yuv420Input {
  const Yuv420Input({
    required this.width,
    required this.height,
    required this.y,
    required this.u,
    required this.v,
    required this.yRowStride,
    required this.uvRowStride,
    required this.uvPixelStride,
  });

  final int width;
  final int height;
  final Uint8List y;
  final Uint8List u;
  final Uint8List v;
  final int yRowStride;
  final int uvRowStride;
  final int uvPixelStride;
}

/// Android Camera2 YUV_420_888 (3 düzlem) → NV21 (ML Kit standardı).
///
/// Saf fonksiyondur; [convertYuv420ToNv21InBackground] ile arayüz iş parçacığı
/// dışında çalıştırılır. Satır adımı (row stride) ve piksel adımı (pixel stride)
/// dolgu baytlarını doğru atlar.
Uint8List convertYuv420ToNv21(Yuv420Input input) {
  final width = input.width;
  final height = input.height;
  final ySize = width * height;
  final halfH = height ~/ 2;
  final halfW = width ~/ 2;
  final nv21 = Uint8List(ySize + halfW * halfH * 2);

  var dst = 0;
  for (var row = 0; row < height; row++) {
    final srcOffset = row * input.yRowStride;
    final end = srcOffset + width;
    if (end <= input.y.length) {
      nv21.setRange(dst, dst + width, input.y, srcOffset);
    } else {
      // Son satır kısa gelirse eksik pikselleri siyah bırak.
      for (var col = 0; col < width; col++) {
        final i = srcOffset + col;
        nv21[dst + col] = i < input.y.length ? input.y[i] : 0;
      }
    }
    dst += width;
  }

  final u = input.u;
  final v = input.v;
  for (var row = 0; row < halfH; row++) {
    final rowOffset = row * input.uvRowStride;
    for (var col = 0; col < halfW; col++) {
      final uvIndex = rowOffset + col * input.uvPixelStride;
      // NV21 düzeni: V önce, U sonra
      nv21[dst++] = uvIndex < v.length ? v[uvIndex] : 128;
      nv21[dst++] = uvIndex < u.length ? u[uvIndex] : 128;
    }
  }
  return nv21;
}

/// [convertYuv420ToNv21] fonksiyonunu ayrı bir Isolate'te çalıştırır.
Future<Uint8List> convertYuv420ToNv21InBackground(Yuv420Input input) =>
    compute(convertYuv420ToNv21, input, debugLabel: 'yuv420ToNv21');
