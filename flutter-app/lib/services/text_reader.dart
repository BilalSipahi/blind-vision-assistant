import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

import '../utils/camera_image_utils.dart';

class TextReaderService {
  TextReaderService({
    int Function()? nowMsProvider,
    this.cooldownMs = 3500,
  }) : _nowMsProvider = nowMsProvider ?? (() => DateTime.now().millisecondsSinceEpoch);

  final TextRecognizer _recognizer =
      TextRecognizer(script: TextRecognitionScript.latin);
  final int Function() _nowMsProvider;
  final int cooldownMs;

  String? _lastSpokenText;
  int _lastSpokenTime = 0;

  static final RegExp _invalidCharsRegex =
      RegExp(r'[^a-zA-Z0-9çğıöşüÇĞİÖŞÜ\s-]');
  static final RegExp _whitespaceRegex = RegExp(r'\s+');
  static final RegExp _digitsOnlyRegex = RegExp(r'^\d+$');

  Future<String?> processNv21Frame({
    required Uint8List nv21Bytes,
    required int width,
    required int height,
    required int sensorOrientation,
  }) async {
    final inputImage = CameraImageUtils.buildNv21InputImage(
      nv21Bytes: nv21Bytes,
      width: width,
      height: height,
      sensorOrientation: sensorOrientation,
    );

    RecognizedText recognizedText = await _recognizer.processImage(inputImage);

    // Şişe/ambalaj üzerindeki düşük kontrastlı yazılar için kontrast artırılmış yedek tarama
    if (recognizedText.text.trim().isEmpty) {
      final enhancedBytes =
          CameraImageUtils.enhanceNv21Contrast(nv21Bytes, width, height);
      final enhancedImage = CameraImageUtils.buildNv21InputImage(
        nv21Bytes: enhancedBytes,
        width: width,
        height: height,
        sensorOrientation: sensorOrientation,
      );
      recognizedText = await _recognizer.processImage(enhancedImage);
    }

    if (recognizedText.text.trim().isEmpty) return null;

    final Offset? fingertip = CameraImageUtils.detectFingertipFromNv21(
      nv21: nv21Bytes,
      srcWidth: width,
      srcHeight: height,
      sensorOrientation: sensorOrientation,
    );

    final bool swapDims = sensorOrientation == 90 || sensorOrientation == 270;
    final double uprightWidth = (swapDims ? height : width).toDouble();
    final double uprightHeight = (swapDims ? width : height).toDouble();

    final String? selectedText = fingertip != null
        ? _findTextNearFingertip(recognizedText, fingertip)
        : _findCentralText(recognizedText, uprightWidth / 2.0, uprightHeight / 2.0);

    if (selectedText == null || selectedText.trim().isEmpty) return null;

    final String? validated = cleanAndValidateText(selectedText);
    if (validated == null) return null;

    final int now = _nowMsProvider();
    if (validated != _lastSpokenText || (now - _lastSpokenTime) > cooldownMs) {
      _lastSpokenText = validated;
      _lastSpokenTime = now;
      return validated;
    }

    return null;
  }

  /// Tek harfleri, gürültüleri ve anlamsız OCR çıktılarını temizler.
  /// Yalnızca en az 2 karakterli anlamlı kelimeleri kabul eder.
  static String? cleanAndValidateText(String text) {
    final clean = text.replaceAll(_invalidCharsRegex, ' ');
    final words = clean.split(_whitespaceRegex).where((word) {
      if (word.length < 2) return false;
      if (_digitsOnlyRegex.hasMatch(word)) return word.length >= 2;
      return true;
    }).toList();

    final result = words.join(' ').trim();
    return result.length >= 2 ? result : null;
  }

  String? _findTextNearFingertip(
    RecognizedText recognizedText,
    Offset fingertip,
  ) {
    double minDistance = double.infinity;
    String? closestText;

    for (final block in recognizedText.blocks) {
      for (final line in block.lines) {
        final box = line.boundingBox;
        final double dist = math.sqrt(
          math.pow(fingertip.dx - box.center.dx, 2) +
              math.pow(fingertip.dy - box.center.dy, 2),
        );
        if (dist < minDistance && dist < 250.0) {
          minDistance = dist;
          closestText = line.text;
        }
      }
    }
    return closestText;
  }

  String? _findCentralText(
    RecognizedText recognizedText,
    double centerX,
    double centerY,
  ) {
    double minCenterDist = double.infinity;
    String? bestLine;

    for (final block in recognizedText.blocks) {
      for (final line in block.lines) {
        final box = line.boundingBox;
        final double dist = math.sqrt(
          math.pow(box.center.dx - centerX, 2) +
              math.pow(box.center.dy - centerY, 2),
        );
        if (dist < minCenterDist) {
          minCenterDist = dist;
          bestLine = line.text;
        }
      }
    }

    if (bestLine != null) return bestLine;
    return recognizedText.blocks.isNotEmpty ? recognizedText.blocks.first.text : null;
  }

  void reset() {
    _lastSpokenText = null;
    _lastSpokenTime = 0;
  }

  Future<void> close() async {
    await _recognizer.close();
  }
}

