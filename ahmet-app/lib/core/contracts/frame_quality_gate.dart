import '../../features/market/domain/market_quality.dart';
import '../../services/vision/frame_source.dart';

/// Tarih, fiyat, tutar gibi yanlışı zarar veren bilgiler okunmadan önceki
/// ortak denetim. Kare uygun değilse sebep döner; tahmin yapılmaz.
abstract interface class FrameQualityGate {
  Future<MarketQualityReport?> analyzeFrame(VisionFrame frame);
}
