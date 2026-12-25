import 'dart:typed_data';

import '../../../core/models/detection_result.dart';
import '../../../services/vision/frame_source.dart';
import '../../modes/money/money_mode.dart';
import 'banknote_detector.dart';
import 'money_recognizer.dart';

/// Ölçümü, uygulamanın canlıda kullandığı motorla yapar.
///
/// Eskiden ölçüm sayfası, uygulamanın artık yalnızca yedek olarak kullandığı
/// Kotlin motorunu ölçüyordu; çıkan sonuç canlı uygulamayı anlatmıyordu.
class RecognizerBanknoteDetector implements BanknoteDetector {
  const RecognizerBanknoteDetector(this._recognizer);
  final MoneyRecognizer _recognizer;

  @override
  Future<List<DetectionResult>> detectJpeg(Uint8List jpegBytes) async {
    if (!await _recognizer.start()) throw StateError('Para motoru yüklenemedi');
    final result = await _recognizer.read(VisionFrame.jpeg(bytes: jpegBytes));
    if (result == null) throw StateError('Fotoğraf okunamadı');
    return <DetectionResult>[for (final item in result.items) MoneyMode.toDetection(item)];
  }

  /// Ölçüm bitince motor bellekten atılır.
  @override
  Future<void> close() => _recognizer.close();
}
