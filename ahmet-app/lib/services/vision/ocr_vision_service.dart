import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/engines/currency_parser.dart';
import '../../core/engines/text_cleaner.dart';
import '../logging/app_logger.dart';
import 'frame_source.dart';
import 'yuv_converter.dart';

/// Okunan tek satır; konumlar dik görüntüde 0–1 arasındadır.
class OcrLine {
  const OcrLine(
    this.text, {
    this.left = 0,
    this.top = 0,
    this.right = 0,
    this.bottom = 0,
    this.confidence,
  });

  final String text;
  final double left;
  final double top;
  final double right;
  final double bottom;
  final double? confidence;
}

/// Tek kare OCR çıktısı (ham metin, temizlenmiş odak metni, varsa SKT ve TL banknot).
class OcrScanResult {
  const OcrScanResult({
    required this.rawFullText,
    this.centralCleanText,
    this.expirationDate,
    this.currencyText,
    this.lines = const <OcrLine>[],
  });

  final String rawFullText;
  final String? centralCleanText;
  final String? expirationDate;
  final String? currencyText;

  /// Satırlar ve yerleri (Market Modu ürün adı ve fiyat etiketi için).
  final List<OcrLine> lines;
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

  /// Canlı kameradan (telefon YUV420 veya ESP32-CAM JPEG) çevrimdışı
  /// metin/para taraması yapar. YUV→NV21 dönüşümü ayrı bir Isolate'te çalışır.
  Future<OcrScanResult?> processFrame(
    VisionFrame frame, {
    bool force = false,
  }) async {
    if (_isBusy) return null;
    final now = DateTime.now();
    if (!force && now.difference(_lastScanAt) < minInterval) {
      return null;
    }

    _isBusy = true;
    _lastScanAt = now;
    File? tempJpeg;
    try {
      final InputImage? inputImage;
      if (frame.isJpeg) {
        // ML Kit ham baytta JPEG kabul etmez; kareyi geçici dosyadan okur.
        tempJpeg = await _writeTempJpeg(frame);
        inputImage = InputImage.fromFilePath(tempJpeg.path);
      } else {
        inputImage = await _frameToInputImage(frame);
      }
      if (inputImage == null) return null;

      final recognized = await _recognizer.processImage(inputImage);
      // ML Kit kutuları döndürülmüş (dik) görüntüye göre verir: sensör yan
      // duruyorsa en ile boy yer değiştirir.
      final sideways = frame.rotation % 180 == 90;
      final width = (frame.width > 0 ? frame.width : 640).toDouble();
      final height = (frame.height > 0 ? frame.height : 640).toDouble();
      return _buildScanResult(
        recognized,
        frameWidth: sideways ? height : width,
        frameHeight: sideways ? width : height,
      );
    } catch (e, st) {
      log.warning('OCR', 'processFrame başarısız', e, st);
      return null;
    } finally {
      _isBusy = false;
      if (tempJpeg != null) {
        try {
          await tempJpeg.delete();
        } catch (e, st) {
          log.warning('OCR', 'Geçici kare silinemedi', e, st);
        }
      }
    }
  }

  Future<File> _writeTempJpeg(VisionFrame frame) async {
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/ocr_frame.jpg');
    await file.writeAsBytes(frame.jpegBytes!, flush: false);
    return file;
  }

  /// Kaydedilmiş tek kare görüntü dosyasından (Bas-Konuş sorgusu) OCR okur.
  Future<OcrScanResult?> processImageFilePath(String filePath) async {
    try {
      final inputImage = InputImage.fromFilePath(filePath);
      final recognized = await _recognizer.processImage(inputImage);
      // Fotoğrafın boyutu bilinmiyor; yazının kapladığı alan ölçü alınır.
      var width = 1.0, height = 1.0;
      for (final block in recognized.blocks) {
        width = math.max(width, block.boundingBox.right);
        height = math.max(height, block.boundingBox.bottom);
      }
      return _buildScanResult(recognized, frameWidth: width, frameHeight: height);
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
      lines: <OcrLine>[
        for (final block in recognized.blocks)
          for (final line in block.lines)
            OcrLine(
              line.text,
              left: line.boundingBox.left / frameWidth,
              top: line.boundingBox.top / frameHeight,
              right: line.boundingBox.right / frameWidth,
              bottom: line.boundingBox.bottom / frameHeight,
              confidence: line.confidence,
            ),
      ],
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

  Future<InputImage?> _frameToInputImage(VisionFrame frame) async {
    final rotation = InputImageRotationValue.fromRawValue(frame.rotation) ??
        InputImageRotation.rotation90deg;
    final planes = frame.yuvPlanes;
    if (planes == null || planes.isEmpty) return null;

    // Android Camera2 YUV_420_888 (3 düzlem) -> NV21 dönüşümü (ML Kit standardı)
    if (frame.isYuv420) {
      final nv21 = await convertYuv420ToNv21InBackground(
        Yuv420Input(
          width: frame.width,
          height: frame.height,
          y: planes[0].bytes,
          u: planes[1].bytes,
          v: planes[2].bytes,
          yRowStride: planes[0].bytesPerRow,
          uvRowStride: planes[1].bytesPerRow,
          uvPixelStride: planes[1].bytesPerPixel ?? 1,
        ),
      );
      return InputImage.fromBytes(
        bytes: nv21,
        metadata: InputImageMetadata(
          size: Size(frame.width.toDouble(), frame.height.toDouble()),
          rotation: rotation,
          format: InputImageFormat.nv21,
          bytesPerRow: frame.width,
        ),
      );
    }

    // Tek düzlemli kare (ör. iOS BGRA8888)
    final raw = frame.rawFormat;
    final format = raw == null ? null : InputImageFormatValue.fromRawValue(raw as int);
    if (format == null) return null;
    return InputImage.fromBytes(
      bytes: planes.first.bytes,
      metadata: InputImageMetadata(
        size: Size(frame.width.toDouble(), frame.height.toDouble()),
        rotation: rotation,
        format: format,
        bytesPerRow: planes.first.bytesPerRow,
      ),
    );
  }

  Future<void> dispose() async {
    try {
      await _recognizer.close();
    } catch (e, st) {
      log.warning('OCR', 'dispose başarısız', e, st);
    }
  }
}
