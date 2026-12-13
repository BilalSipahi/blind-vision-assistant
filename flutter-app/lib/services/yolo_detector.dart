import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:tflite_flutter/tflite_flutter.dart';

import '../models/detection_result.dart';
import '../utils/camera_image_utils.dart';

class YoloDetector {
  YoloDetector._(
    this._interpreter,
    this._labels, {
    required this.inputSize,
    required this.numChannels,
    required this.numElements,
    required this.isTransposed,
    required this.isNCHW,
    required this.confThreshold,
    required this.iouThreshold,
  })  : _inputFloats = Float32List(inputSize * inputSize * 3),
        _outputFloats = Float32List(numChannels * numElements);

  final Interpreter _interpreter;
  final List<String> _labels;
  final int inputSize;
  final int numChannels;
  final int numElements;
  final bool isTransposed;
  final bool isNCHW;
  final double confThreshold;
  final double iouThreshold;

  final Float32List _inputFloats;
  final Float32List _outputFloats;
  bool _closed = false;

  static Future<YoloDetector> create({
    String modelAssetPath = 'assets/models/yolov8n_float16.tflite',
    String labelsAssetPath = 'assets/models/labels.txt',
    double confThreshold = 0.20,
    double iouThreshold = 0.45,
  }) async {
    final options = InterpreterOptions()..threads = 4;

    Interpreter interpreter;
    try {
      interpreter = await Interpreter.fromAsset(modelAssetPath, options: options);
    } catch (_) {
      interpreter = await Interpreter.fromAsset(modelAssetPath);
    }

    final rawLabels = await rootBundle.loadString(labelsAssetPath);
    final labels = rawLabels
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList(growable: false);

    final inputShape = interpreter.getInputTensor(0).shape;
    final bool isNCHW = inputShape.length == 4 && inputShape[1] == 3;
    final int inputSize = isNCHW
        ? (inputShape.length >= 4 ? inputShape[2] : 640)
        : (inputShape.length >= 3 ? inputShape[1] : 640);

    final outputShape = interpreter.getOutputTensor(0).shape;
    int numChannels = 84;
    int numElements = 8400;
    bool isTransposed = false;

    if (outputShape.length == 3) {
      if (outputShape[1] == 84 || outputShape[1] < outputShape[2]) {
        numChannels = outputShape[1];
        numElements = outputShape[2];
        isTransposed = false;
      } else {
        numElements = outputShape[1];
        numChannels = outputShape[2];
        isTransposed = true;
      }
    }

    return YoloDetector._(
      interpreter,
      labels,
      inputSize: inputSize,
      numChannels: numChannels,
      numElements: numElements,
      isTransposed: isTransposed,
      isNCHW: isNCHW,
      confThreshold: confThreshold,
      iouThreshold: iouThreshold,
    );
  }

  List<DetectionResult> detectFromNv21({
    required Uint8List nv21Bytes,
    required int width,
    required int height,
    required int sensorOrientation,
  }) {
    if (_closed) return const <DetectionResult>[];

    CameraImageUtils.fillYoloInputFromNv21(
      nv21: nv21Bytes,
      srcWidth: width,
      srcHeight: height,
      sensorOrientation: sensorOrientation,
      target: _inputFloats,
      inputSize: inputSize,
      isNCHW: isNCHW,
    );

    _interpreter.run(_inputFloats.buffer, _outputFloats.buffer);

    final candidates = <_BoxCandidate>[];

    if (!isTransposed) {
      // Shape: [1, numChannels, numElements]
      for (int i = 0; i < numElements; i++) {
        double maxConf = -1.0;
        int maxClassIdx = -1;

        for (int c = 4; c < numChannels; c++) {
          final double score = _outputFloats[c * numElements + i];
          if (score > maxConf) {
            maxConf = score;
            maxClassIdx = c - 4;
          }
        }

        if (maxConf >= confThreshold &&
            maxClassIdx >= 0 &&
            maxClassIdx < _labels.length) {
          final double cx = _outputFloats[i];
          final double cy = _outputFloats[numElements + i];
          final double w = _outputFloats[(2 * numElements) + i];
          final double h = _outputFloats[(3 * numElements) + i];

          candidates.add(
            _BoxCandidate(
              label: _labels[maxClassIdx],
              conf: maxConf,
              cx: cx > 1.0 ? cx / inputSize : cx,
              cy: cy > 1.0 ? cy / inputSize : cy,
              w: w > 1.0 ? w / inputSize : w,
              h: h > 1.0 ? h / inputSize : h,
            ),
          );
        }
      }
    } else {
      // Shape: [1, numElements, numChannels]
      for (int i = 0; i < numElements; i++) {
        final int base = i * numChannels;
        double maxConf = -1.0;
        int maxClassIdx = -1;

        for (int c = 4; c < numChannels; c++) {
          final double score = _outputFloats[base + c];
          if (score > maxConf) {
            maxConf = score;
            maxClassIdx = c - 4;
          }
        }

        if (maxConf >= confThreshold &&
            maxClassIdx >= 0 &&
            maxClassIdx < _labels.length) {
          final double cx = _outputFloats[base];
          final double cy = _outputFloats[base + 1];
          final double w = _outputFloats[base + 2];
          final double h = _outputFloats[base + 3];

          candidates.add(
            _BoxCandidate(
              label: _labels[maxClassIdx],
              conf: maxConf,
              cx: cx > 1.0 ? cx / inputSize : cx,
              cy: cy > 1.0 ? cy / inputSize : cy,
              w: w > 1.0 ? w / inputSize : w,
              h: h > 1.0 ? h / inputSize : h,
            ),
          );
        }
      }
    }

    return _applyNms(candidates)
        .map(
          (box) => DetectionResult(
            label: box.label,
            confidence: box.conf,
            normalizedCenterX: box.cx.clamp(0.0, 1.0),
            normalizedCenterY: box.cy.clamp(0.0, 1.0),
            normalizedWidth: box.w.clamp(0.0, 1.0),
            normalizedHeight: box.h.clamp(0.0, 1.0),
          ),
        )
        .toList(growable: false);
  }

  List<_BoxCandidate> _applyNms(List<_BoxCandidate> boxes) {
    if (boxes.isEmpty) return const <_BoxCandidate>[];

    boxes.sort((a, b) => b.conf.compareTo(a.conf));
    final selected = <_BoxCandidate>[];

    while (boxes.isNotEmpty) {
      final current = boxes.removeAt(0);
      selected.add(current);
      boxes.removeWhere((next) => _calculateIoU(current, next) > iouThreshold);
    }
    return selected;
  }

  double _calculateIoU(_BoxCandidate a, _BoxCandidate b) {
    final double x1 = math.max(a.cx - a.w / 2.0, b.cx - b.w / 2.0);
    final double y1 = math.max(a.cy - a.h / 2.0, b.cy - b.h / 2.0);
    final double x2 = math.min(a.cx + a.w / 2.0, b.cx + b.w / 2.0);
    final double y2 = math.min(a.cy + a.h / 2.0, b.cy + b.h / 2.0);

    final double interArea = math.max(0.0, x2 - x1) * math.max(0.0, y2 - y1);
    final double unionArea = (a.w * a.h) + (b.w * b.h) - interArea;
    return unionArea <= 0.0 ? 0.0 : interArea / unionArea;
  }

  void close() {
    if (!_closed) {
      _closed = true;
      _interpreter.close();
    }
  }
}

class _BoxCandidate {
  const _BoxCandidate({
    required this.label,
    required this.conf,
    required this.cx,
    required this.cy,
    required this.w,
    required this.h,
  });

  final String label;
  final double conf;
  final double cx;
  final double cy;
  final double w;
  final double h;
}

