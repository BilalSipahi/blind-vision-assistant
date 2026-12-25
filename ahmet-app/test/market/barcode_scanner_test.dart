import 'dart:typed_data';

import 'package:blindvision/features/market/data/zxing_barcode_scanner.dart';
import 'package:blindvision/services/vision/frame_source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_zxing/core.dart';

/// Gerçek çözücü (zxing-cpp) ile: barkodu çizip kamera karesi gibi okutur.
Future<VisionFrame> _frameWith(String digits, BarcodeFormat format, {int stride = 704}) async {
  const width = 640, height = 480;
  final image = await BarcodeWriter(format).toImage(digits, size: 360);
  final y = Uint8List(stride * height)..fillRange(0, stride * height, 200);
  for (var r = 0; r < image.height && r + 60 < height; r++) {
    for (var c = 0; c < image.width && c + 120 < width; c++) {
      y[(r + 60) * stride + c + 120] = image.pixels[r * image.width + c] == 0 ? 40 : 210;
    }
  }
  final uv = Uint8List(stride * height ~/ 2)..fillRange(0, stride * height ~/ 2, 128);
  return VisionFrame.yuv420(
    width: width,
    height: height,
    rotation: 90,
    planes: <FramePlane>[
      FramePlane(bytes: y, bytesPerRow: stride, bytesPerPixel: 1),
      FramePlane(bytes: uv, bytesPerRow: stride, bytesPerPixel: 2),
      FramePlane(bytes: uv, bytesPerRow: stride, bytesPerPixel: 2),
    ],
  );
}

void main() {
  final scanner = ZxingBarcodeScanner(minInterval: Duration.zero);

  test('EAN-13, EAN-8 ve UPC-A kamera karesinden okunur', () async {
    expect((await scanner.scan(await _frameWith('8690504158912', BarcodeFormat.ean13)))?.value, '8690504158912');
    expect((await scanner.scan(await _frameWith('96385074', BarcodeFormat.ean8)))?.value, '96385074');
    expect((await scanner.scan(await _frameWith('036000291452', BarcodeFormat.upcA)))?.value, '0036000291452');
  });

  test('ürün olmayan karekod ve boş kare ürün sayılmaz', () async {
    expect(await scanner.scan(await _frameWith('https://ornek.com/kampanya', BarcodeFormat.qrCode)), isNull);
    expect(
      (await scanner.scan(await _frameWith('https://id.gs1.org/01/08690504158912', BarcodeFormat.qrCode)))?.value,
      '8690504158912',
    );
    final blank = Uint8List(640 * 480)..fillRange(0, 640 * 480, 200);
    final uv = Uint8List(640 * 240)..fillRange(0, 640 * 240, 128);
    expect(
      await scanner.scan(VisionFrame.yuv420(width: 640, height: 480, rotation: 90, planes: <FramePlane>[
        FramePlane(bytes: blank, bytesPerRow: 640),
        FramePlane(bytes: uv, bytesPerRow: 640, bytesPerPixel: 2),
        FramePlane(bytes: uv, bytesPerRow: 640, bytesPerPixel: 2),
      ])),
      isNull,
    );
  });
}
