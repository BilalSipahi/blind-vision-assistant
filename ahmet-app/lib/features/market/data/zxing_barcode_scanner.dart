import 'package:flutter_zxing/core.dart';

import '../../../services/logging/app_logger.dart';
import '../../../services/vision/frame_source.dart';
import '../domain/barcode.dart';

/// Karede ürün barkodu arayan okuyucu.
abstract interface class BarcodeScanner {
  /// Barkod yoksa, okuyucu meşgulse ya da kod bir ürüne ait değilse `null`.
  Future<ProductBarcode?> scan(VisionFrame frame);
}

/// Cihaz içi barkod okuyucu (zxing-cpp). İnternet ve Google hizmeti kullanmaz;
/// çözme işi kütüphanenin kendi arka plan isolate'inde yapılır.
class ZxingBarcodeScanner implements BarcodeScanner {
  ZxingBarcodeScanner({this.minInterval = const Duration(milliseconds: 180), DateTime Function()? clock})
      : _clock = clock ?? DateTime.now;

  static const BarcodeReader _reader = BarcodeReader(
    formats: <BarcodeFormat>{
      BarcodeFormat.ean13,
      BarcodeFormat.ean8,
      BarcodeFormat.upcA,
      BarcodeFormat.upcE,
      BarcodeFormat.dataBar,
      BarcodeFormat.qrCode,
      BarcodeFormat.dataMatrix,
    },
    options: ReaderOptions.camera(),
  );

  final Duration minInterval;
  final DateTime Function() _clock;
  bool _busy = false;
  bool _failed = false;
  DateTime? _lastAt;

  @override
  Future<ProductBarcode?> scan(VisionFrame frame) async {
    final now = _clock();
    final last = _lastAt;
    if (_busy || (last != null && now.difference(last) < minInterval)) return null;
    _busy = true;
    _lastAt = now;
    try {
      for (final code in await _read(frame)) {
        final product = ProductBarcode.tryParse(code.text, isUpcE: code.format == BarcodeFormat.upcE);
        if (product != null) return product;
      }
      _failed = false;
      return null;
    } catch (e, st) {
      // Her karede aynı hatayı yazmasın.
      if (!_failed) log.warning('Barkod', 'Kare çözülemedi', e, st);
      _failed = true;
      return null;
    } finally {
      _busy = false;
    }
  }

  Future<List<Barcode>> _read(VisionFrame frame) {
    if (frame.isJpeg) return _reader.readAll(frame.jpegBytes!, maxBarcodes: 3);
    final planes = frame.yuvPlanes;
    if (planes == null || planes.isEmpty) return Future<List<Barcode>>.value(const <Barcode>[]);
    return _reader.readAllPixels(
      PixelBuffer(
        planes.first.bytes,
        width: frame.width,
        height: frame.height,
        // YUV420'nin ilk düzlemi zaten gri görüntüdür; iOS karesi BGRA'dır.
        layout: frame.isYuv420 ? PixelLayout.luminance : PixelLayout.bgra,
        rowStride: planes.first.bytesPerRow,
      ),
      maxBarcodes: 3,
    );
  }
}
