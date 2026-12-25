import '../../../services/vision/frame_source.dart';
import '../../../services/vision/ocr_vision_service.dart';
import '../domain/packaging_text.dart';

/// Varsayılan Katman 2: telefonda çalışan ML Kit yazı okuyucusu.
///
/// Görüntü cihazdan çıkmaz (ML Kit yalnızca kullanım ölçümü gönderir). Başka
/// bir motor [PackagingTextReader] uygulanarak takılır.
class MlKitPackagingTextReader implements PackagingTextReader {
  MlKitPackagingTextReader(this._service);
  final OcrVisionService _service;

  @override
  String get engineName => 'mlkit';

  @override
  Future<PackagingText?> readFrame(VisionFrame frame) async => _convert(await _service.processFrame(frame), fromPhoto: false);

  @override
  Future<PackagingText?> readImageFile(String path) async =>
      _convert(await _service.processImageFilePath(path), fromPhoto: true);

  PackagingText? _convert(OcrScanResult? result, {required bool fromPhoto}) {
    if (result == null) return null;
    final lines = result.lines.isNotEmpty || result.rawFullText.trim().isEmpty
        ? result.lines
        : <OcrLine>[for (final l in result.rawFullText.split('\n')) OcrLine(l)];
    return PackagingText(
      engine: engineName,
      fromPhoto: fromPhoto,
      lines: <PackagingLine>[
        for (final l in lines)
          PackagingLine(
            l.text,
            left: l.left,
            top: l.top,
            right: l.right,
            bottom: l.bottom,
            confidence: l.confidence,
          ),
      ],
    );
  }
}
