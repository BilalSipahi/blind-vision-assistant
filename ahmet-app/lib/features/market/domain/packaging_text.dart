import '../../../services/vision/frame_source.dart';

/// Ambalaj ya da etiket üzerindeki tek satır. Konumlar 0–1 (dik görüntüde).
class PackagingLine {
  const PackagingLine(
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

  /// Okuyucu bildiriyorsa 0–1.
  final double? confidence;

  double get height => bottom - top;
  double get centerY => (top + bottom) / 2;
}

/// Bir görüntüde okunan yazılar.
class PackagingText {
  const PackagingText({required this.lines, this.engine = '', this.fromPhoto = false});

  final List<PackagingLine> lines;

  /// Okuyan motor (`mlkit`, `paddleocr`).
  final String engine;

  /// Canlı kare değil, durup çekilen fotoğraf (daha net).
  final bool fromPhoto;

  String get fullText => lines.map((l) => l.text).join('\n');
  bool get isEmpty => lines.every((l) => l.text.trim().isEmpty);
  bool get isNotEmpty => !isEmpty;
}

/// Ambalaj yazısı okuyan motor (Katman 2). Motor değişince market modunun
/// geri kalanı değişmez; şu an ML Kit, ileride PaddleOCR takılabilir.
abstract interface class PackagingTextReader {
  String get engineName;

  /// Canlı kare. Meşgulse ya da okuyamazsa `null`.
  Future<PackagingText?> readFrame(VisionFrame frame);

  /// Çekilmiş fotoğraf dosyası.
  Future<PackagingText?> readImageFile(String path);
}
