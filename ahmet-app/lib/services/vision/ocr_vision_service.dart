import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:camera/camera.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

import '../../core/engines/currency_parser.dart';
import '../../core/engines/text_cleaner.dart';
import '../logging/app_logger.dart';

/// Tek kare OCR çıktısı (ham metin, temizlenmiş odak metni, varsa SKT ve TL banknot).
class OcrScanResult {
  const OcrScanResult({
    required this.rawFullText,
    this.centralCleanText,
    this.expirationDate,
    this.currencyText,
  });

  final String rawFullText;
  final String? centralCleanText;
  final String? expirationDate;
  final String? currencyText;
}

/// Google ML Kit On-Device OCR servisi.
/// Tamamen çevrimdışı (internetsiz) çalışır; tabela, ilaç kutusu (SKT) ve
/// Türk Lirası banknot tanıma verilerini üretir.
class OcrVisionService {
  OcrVisionService({
    TextRecognizer? recognizer,
    CurrencyParser? currencyParser,
    this.minInterval = const Duration(milliseconds: 450),
  })  : _recognizer =
            recognizer ?? TextRecognizer(script: TextRecognitionScript.latin),
        _currencyParser = currencyParser ?? CurrencyParser();

  final TextRecognizer _recognizer;
  final CurrencyParser _currencyParser;
  final Duration minInterval;

  bool _isBusy = false;
  DateTime _lastScanAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// Canlı Android YUV420 kamera karesinden çevrimdışı metin/para taraması yapar.
  Future<OcrScanResult?> processCameraImage(
    CameraImage image, {
    required int sensorOrientation,
    bool force = false,
  }) async {
    if (_isBusy) return null;
    final now = DateTime.now();
    if (!force && now.difference(_lastScanAt) < minInterval) {
      return null;
    }

    final inputImage = _cameraImageToInputImage(image, sensorOrientation);
    if (inputImage == null) return null;

    _isBusy = true;
    _lastScanAt = now;
    try {
      final recognized = await _recognizer.processImage(inputImage);
      return _buildScanResult(
        recognized,
        frameWidth: image.width.toDouble(),
        frameHeight: image.height.toDouble(),
      );
    } catch (e, st) {
      log.warning('OCR', 'processCameraImage başarısız', e, st);
      return null;
    } finally {
      _isBusy = false;
    }
  }

  /// Kaydedilmiş tek kare görüntü dosyasından (Bas-Konuş sorgusu) OCR okur.
  Future<OcrScanResult?> processImageFilePath(String filePath) async {
    try {
      final inputImage = InputImage.fromFilePath(filePath);
      final recognized = await _recognizer.processImage(inputImage);
      return _buildScanResult(recognized, frameWidth: 640, frameHeight: 640);
    } catch (e, st) {
      log.warning('OCR', 'processImageFilePath başarısız', e, st);
      return null;
    }
  }

  OcrScanResult _buildScanResult(
    RecognizedText recognized, {
    required double frameWidth,
    required double frameHeight,
  }) {
    final fullText = recognized.text.trim();
    if (fullText.isEmpty) {
      return const OcrScanResult(rawFullText: '');
    }

    final centralRaw = _findCentralText(recognized, frameWidth, frameHeight);
    final centralClean = TextCleaner.cleanAndValidate(centralRaw ?? fullText);
    final expiry = TextCleaner.extractExpirationDate(fullText);
    final currency = _currencyParser.evaluateWithCooldown(
      fullText,
      requireContext: true,
    );

    return OcrScanResult(
      rawFullText: fullText,
      centralCleanText: centralClean,
      expirationDate: expiry,
      currencyText: currency,
    );
  }

  /// Kadrajın tam merkezine en yakın metin satırını seçer (ekip reposundaki
  /// `TextReader.kt` merkez odaklama mantığıyla uyumlu).
  String? _findCentralText(
    RecognizedText recognized,
    double width,
    double height,
  ) {
    final centerX = width / 2.0;
    final centerY = height / 2.0;
    String? bestLine;
    var minDist = double.infinity;

    for (final block in recognized.blocks) {
      for (final line in block.lines) {
        final box = line.boundingBox;
        final dx = box.center.dx - centerX;
        final dy = box.center.dy - centerY;
        final dist = math.sqrt(dx * dx + dy * dy);
        if (dist < minDist) {
          minDist = dist;
          bestLine = line.text;
        }
      }
    }
    return bestLine;
  }

  InputImage? _cameraImageToInputImage(
    CameraImage image,
    int sensorOrientation,
  ) {
    final rotation = InputImageRotationValue.fromRawValue(sensorOrientation) ??
        InputImageRotation.rotation90deg;

    // Android Camera2 YUV_420_888 (3 düzlem) -> NV21 dönüşümü (ML Kit standardı)
    if (image.planes.length >= 3) {
      final nv21 = _yuv420ToNv21(image);
      return InputImage.fromBytes(
        bytes: nv21,
        metadata: InputImageMetadata(
          size: Size(image.width.toDouble(), image.height.toDouble()),
          rotation: rotation,
          format: InputImageFormat.nv21,
          bytesPerRow: image.width,
        ),
      );
    }

    if (image.planes.length == 1) {
      final format = InputImageFormatValue.fromRawValue(image.format.raw);
      if (format == null) return null;
      return InputImage.fromBytes(
        bytes: image.planes.first.bytes,
        metadata: InputImageMetadata(
          size: Size(image.width.toDouble(), image.height.toDouble()),
          rotation: rotation,
          format: format,
          bytesPerRow: image.planes.first.bytesPerRow,
        ),
      );
    }

    return null;
  }

  Uint8List _yuv420ToNv21(CameraImage image) {
    final width = image.width;
    final height = image.height;
    final ySize = width * height;
    final uvSize = ySize ~/ 2;
    final nv21 = Uint8List(ySize + uvSize);

    final yPlane = image.planes[0];
    final uPlane = image.planes[1];
    final vPlane = image.planes[2];

    final yRowStride = yPlane.bytesPerRow;
    var dst = 0;
    for (var row = 0; row < height; row++) {
      final srcOffset = row * yRowStride;
      nv21.setRange(dst, dst + width, yPlane.bytes, srcOffset);
      dst += width;
    }

    final uvRowStride = uPlane.bytesPerRow;
    final uvPixelStride = uPlane.bytesPerPixel ?? 1;
    final halfH = height ~/ 2;
    final halfW = width ~/ 2;

    for (var row = 0; row < halfH; row++) {
      for (var col = 0; col < halfW; col++) {
        final uvIndex = row * uvRowStride + col * uvPixelStride;
        // NV21 düzeni: V önce, U sonra
        nv21[dst++] = uvIndex < vPlane.bytes.length ? vPlane.bytes[uvIndex] : 128;
        nv21[dst++] = uvIndex < uPlane.bytes.length ? uPlane.bytes[uvIndex] : 128;
      }
    }

    return nv21;
  }

  Future<void> dispose() async {
    try {
      await _recognizer.close();
    } catch (e, st) {
      log.warning('OCR', 'dispose başarısız', e, st);
    }
  }
}
