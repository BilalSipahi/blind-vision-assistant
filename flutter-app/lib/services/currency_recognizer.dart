import 'dart:typed_data';

import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

import '../utils/camera_image_utils.dart';
import 'yolo_detector.dart';

class CurrencyRecognizerService {
  CurrencyRecognizerService({
    int Function()? nowMsProvider,
    this.cooldownMs = 3500,
  }) : _nowMsProvider = nowMsProvider ?? (() => DateTime.now().millisecondsSinceEpoch);

  static const Set<String> validDenominations = <String>{
    '200',
    '100',
    '50',
    '20',
    '10',
    '5',
  };

  static final RegExp _nonDigitsRegex = RegExp(r'[^0-9]');
  static final RegExp _denominationRegex = RegExp(r'\b(200|100|50|20|10|5)\b');

  final TextRecognizer _ocrRecognizer =
      TextRecognizer(script: TextRecognitionScript.latin);
  final int Function() _nowMsProvider;
  final int cooldownMs;

  YoloDetector? _currencyDetector;
  String? _lastSpokenCurrency;
  int _lastSpokenTime = 0;

  /// Opsiyonel özel TL para modeli (`assets/models/yolov8n_tl.tflite`) varsa yükler.
  Future<void> tryLoadCustomModel() async {
    try {
      _currencyDetector = await YoloDetector.create(
        modelAssetPath: 'assets/models/yolov8n_tl.tflite',
        labelsAssetPath: 'assets/models/labels_tl.txt',
        confThreshold: 0.40,
      );
    } catch (_) {
      _currencyDetector = null;
    }
  }

  Future<String?> processNv21Frame({
    required Uint8List nv21Bytes,
    required int width,
    required int height,
    required int sensorOrientation,
  }) async {
    // 1. Özel TFLite TL para modeli varsa öncelikle onu çalıştır
    final detector = _currencyDetector;
    if (detector != null) {
      try {
        final results = detector.detectFromNv21(
          nv21Bytes: nv21Bytes,
          width: width,
          height: height,
          sensorOrientation: sensorOrientation,
        );
        if (results.isNotEmpty) {
          results.sort((a, b) => b.confidence.compareTo(a.confidence));
          final best = results.first;
          if (best.confidence >= 0.40) {
            return _checkCooldown(formatTlLabel(best.label));
          }
        }
      } catch (_) {}
    }

    // 2. ML Kit OCR tabanlı TL kupür süzgeci
    final inputImage = CameraImageUtils.buildNv21InputImage(
      nv21Bytes: nv21Bytes,
      width: width,
      height: height,
      sensorOrientation: sensorOrientation,
    );
    final recognizedText = await _ocrRecognizer.processImage(inputImage);
    final detected = parseTlBanknoteFromRecognizedText(recognizedText);
    if (detected == null) return null;

    return _checkCooldown(detected);
  }

  static String? parseTlBanknoteFromRecognizedText(RecognizedText recognizedText) {
    final fullText = recognizedText.text.toUpperCase();

    for (final block in recognizedText.blocks) {
      for (final line in block.lines) {
        for (final element in line.elements) {
          final cleanToken =
              element.text.trim().toUpperCase().replaceAll(_nonDigitsRegex, '');
          if (validDenominations.contains(cleanToken)) {
            return '$cleanToken Türk Lirası';
          }
        }
      }
    }

    return parseTlBanknoteFromRawText(fullText);
  }

  static String? parseTlBanknoteFromRawText(String rawText) {
    final fullText = rawText.toUpperCase();
    final bool hasTlContext = fullText.contains('TÜRK') ||
        fullText.contains('TURK') ||
        fullText.contains('LİRA') ||
        fullText.contains('LIRA') ||
        fullText.contains('MERKEZ') ||
        fullText.contains('BANKASI') ||
        fullText.contains('TL');

    if (hasTlContext) {
      final match = _denominationRegex.firstMatch(fullText);
      if (match != null) {
        return '${match.group(1)} Türk Lirası';
      }
    }
    return null;
  }

  static String formatTlLabel(String rawLabel) {
    final clean = rawLabel.replaceAll(_nonDigitsRegex, '');
    if (validDenominations.contains(clean)) {
      return '$clean Türk Lirası';
    }
    return rawLabel;
  }

  String? _checkCooldown(String currencyText) {
    final int now = _nowMsProvider();
    if (currencyText != _lastSpokenCurrency || (now - _lastSpokenTime) > cooldownMs) {
      _lastSpokenCurrency = currencyText;
      _lastSpokenTime = now;
      return currencyText;
    }
    return null;
  }

  void reset() {
    _lastSpokenCurrency = null;
    _lastSpokenTime = 0;
  }

  Future<void> close() async {
    _currencyDetector?.close();
    await _ocrRecognizer.close();
  }
}

