import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:camera/camera.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

class CameraImageUtils {
  /// Converts [CameraImage] (NV21 1-plane or YUV420 3-plane) into contiguous NV21 bytes.
  static Uint8List? toNv21Bytes(CameraImage image) {
    if (image.planes.isEmpty) return null;

    final int width = image.width;
    final int height = image.height;
    final int ySize = width * height;
    final int uvSize = ySize ~/ 2;

    // Fast path: Android camera already delivers packed NV21 in a single plane.
    if (image.format.group == ImageFormatGroup.nv21 && image.planes.length == 1) {
      final bytes = image.planes[0].bytes;
      if (bytes.length >= ySize + uvSize) {
        return bytes;
      }
    }

    // Fallback: YUV_420_888 (3 planes: Y, U, V) -> pack into NV21 (Y + interleaved VU).
    if (image.planes.length >= 3) {
      final nv21 = Uint8List(ySize + uvSize);
      final yPlane = image.planes[0];
      final uPlane = image.planes[1];
      final vPlane = image.planes[2];

      final int yRowStride = yPlane.bytesPerRow;
      final int yPixelStride = yPlane.bytesPerPixel ?? 1;
      int dstIdx = 0;

      for (int y = 0; y < height; y++) {
        final int rowOffset = y * yRowStride;
        for (int x = 0; x < width; x++) {
          nv21[dstIdx++] = yPlane.bytes[rowOffset + x * yPixelStride];
        }
      }

      final int uvHeight = height ~/ 2;
      final int uvWidth = width ~/ 2;
      final int uRowStride = uPlane.bytesPerRow;
      final int vRowStride = vPlane.bytesPerRow;
      final int uPixelStride = uPlane.bytesPerPixel ?? 1;
      final int vPixelStride = vPlane.bytesPerPixel ?? 1;

      for (int y = 0; y < uvHeight; y++) {
        final int uRow = y * uRowStride;
        final int vRow = y * vRowStride;
        for (int x = 0; x < uvWidth; x++) {
          nv21[dstIdx++] = vPlane.bytes[vRow + x * vPixelStride];
          nv21[dstIdx++] = uPlane.bytes[uRow + x * uPixelStride];
        }
      }
      return nv21;
    }

    return null;
  }

  /// Creates an ML Kit [InputImage] from NV21 bytes.
  static InputImage buildNv21InputImage({
    required Uint8List nv21Bytes,
    required int width,
    required int height,
    required int sensorOrientation,
  }) {
    final rotation = InputImageRotationValue.fromRawValue(sensorOrientation) ??
        InputImageRotation.rotation90deg;

    return InputImage.fromBytes(
      bytes: nv21Bytes,
      metadata: InputImageMetadata(
        size: Size(width.toDouble(), height.toDouble()),
        rotation: rotation,
        format: InputImageFormat.nv21,
        bytesPerRow: width,
      ),
    );
  }

  /// Boosts luminance contrast on NV21 bytes for reading low-contrast text on
  /// bottles and transparent packaging.
  static Uint8List enhanceNv21Contrast(Uint8List nv21, int width, int height) {
    final int ySize = width * height;
    final enhanced = Uint8List.fromList(nv21);
    final int limit = math.min(ySize, enhanced.length);

    for (int i = 0; i < limit; i++) {
      final int v = ((enhanced[i] * 1.5) - 25.0).round();
      enhanced[i] = v < 0 ? 0 : (v > 255 ? 255 : v);
    }
    return enhanced;
  }

  /// Directly fills a pre-allocated YOLO float32 tensor from NV21 bytes,
  /// handling camera rotation (0, 90, 180, 270) and resizing to [inputSize]x[inputSize]
  /// with zero intermediate bitmap allocations.
  static void fillYoloInputFromNv21({
    required Uint8List nv21,
    required int srcWidth,
    required int srcHeight,
    required int sensorOrientation,
    required Float32List target,
    required int inputSize,
    required bool isNCHW,
  }) {
    final bool swapDims = sensorOrientation == 90 || sensorOrientation == 270;
    final int rotWidth = swapDims ? srcHeight : srcWidth;
    final int rotHeight = swapDims ? srcWidth : srcHeight;
    final int ySize = srcWidth * srcHeight;
    final int planeStride = inputSize * inputSize;

    final double scaleX = rotWidth / inputSize;
    final double scaleY = rotHeight / inputSize;

    int outIdx = 0;
    for (int dy = 0; dy < inputSize; dy++) {
      final int ry = (dy * scaleY).toInt().clamp(0, rotHeight - 1);
      for (int dx = 0; dx < inputSize; dx++) {
        final int rx = (dx * scaleX).toInt().clamp(0, rotWidth - 1);

        int sx;
        int sy;
        switch (sensorOrientation) {
          case 90:
            sx = ry;
            sy = srcHeight - 1 - rx;
            break;
          case 180:
            sx = srcWidth - 1 - rx;
            sy = srcHeight - 1 - ry;
            break;
          case 270:
            sx = srcWidth - 1 - ry;
            sy = rx;
            break;
          default:
            sx = rx;
            sy = ry;
            break;
        }

        final int yIdx = sy * srcWidth + sx;
        final int uvIdx = ySize + (sy >> 1) * srcWidth + (sx & ~1);

        final int yVal = nv21[yIdx];
        final int vVal = nv21[uvIdx] - 128;
        final int uVal = nv21[uvIdx + 1] - 128;

        int r = (yVal + ((1436 * vVal) >> 10));
        int g = (yVal - ((352 * uVal + 731 * vVal) >> 10));
        int b = (yVal + ((1815 * uVal) >> 10));

        if (r < 0) {
          r = 0;
        } else if (r > 255) {
          r = 255;
        }
        if (g < 0) {
          g = 0;
        } else if (g > 255) {
          g = 255;
        }
        if (b < 0) {
          b = 0;
        } else if (b > 255) {
          b = 255;
        }

        if (isNCHW) {
          target[outIdx] = r / 255.0;
          target[planeStride + outIdx] = g / 255.0;
          target[(planeStride * 2) + outIdx] = b / 255.0;
          outIdx++;
        } else {
          target[outIdx++] = r / 255.0;
          target[outIdx++] = g / 255.0;
          target[outIdx++] = b / 255.0;
        }
      }
    }
  }

  /// Detects a skin-colored fingertip in the lower 2/3 of the upright camera frame,
  /// returning its coordinates in ML Kit's upright image coordinate space.
  static Offset? detectFingertipFromNv21({
    required Uint8List nv21,
    required int srcWidth,
    required int srcHeight,
    required int sensorOrientation,
  }) {
    final bool swapDims = sensorOrientation == 90 || sensorOrientation == 270;
    final int rotWidth = swapDims ? srcHeight : srcWidth;
    final int rotHeight = swapDims ? srcWidth : srcHeight;
    final int ySize = srcWidth * srcHeight;

    int minPointY = rotHeight;
    int fingertipX = -1;
    int skinCount = 0;

    const int step = 4;
    for (int ry = rotHeight ~/ 3; ry < rotHeight; ry += step) {
      for (int rx = 0; rx < rotWidth; rx += step) {
        int sx;
        int sy;
        switch (sensorOrientation) {
          case 90:
            sx = ry;
            sy = srcHeight - 1 - rx;
            break;
          case 180:
            sx = srcWidth - 1 - rx;
            sy = srcHeight - 1 - ry;
            break;
          case 270:
            sx = srcWidth - 1 - ry;
            sy = rx;
            break;
          default:
            sx = rx;
            sy = ry;
            break;
        }

        final int yIdx = sy * srcWidth + sx;
        final int uvIdx = ySize + (sy >> 1) * srcWidth + (sx & ~1);
        if (uvIdx + 1 >= nv21.length) continue;

        final int yVal = nv21[yIdx];
        final int vVal = nv21[uvIdx] - 128;
        final int uVal = nv21[uvIdx + 1] - 128;

        final int r = (yVal + ((1436 * vVal) >> 10)).clamp(0, 255);
        final int g = (yVal - ((352 * uVal + 731 * vVal) >> 10)).clamp(0, 255);
        final int b = (yVal + ((1815 * uVal) >> 10)).clamp(0, 255);

        final int maxC = math.max(r, math.max(g, b));
        final int minC = math.min(r, math.min(g, b));

        if (r > 95 &&
            g > 40 &&
            b > 20 &&
            (maxC - minC) > 15 &&
            (r - g).abs() > 15 &&
            r > g &&
            r > b) {
          skinCount++;
          if (ry < minPointY) {
            minPointY = ry;
            fingertipX = rx;
          }
        }
      }
    }

    if (skinCount > 150 && fingertipX != -1) {
      return Offset(fingertipX.toDouble(), minPointY.toDouble());
    }
    return null;
  }
}

