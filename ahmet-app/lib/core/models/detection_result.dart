/// YOLOv8n TFLite modelinden çıkan tek bir nesne tespiti.
class DetectionResult {
  const DetectionResult({
    required this.label,
    required this.confidence,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
  });

  /// labels.txt dosyasından gelen ham etiket (örn: "sandalye", "person", "sise").
  final String label;

  /// Güven skoru [0.0, 1.0].
  final double confidence;

  /// Normalize edilmiş sınırlayıcı kutu koordinatları [0.0, 1.0].
  final double left;
  final double top;
  final double right;
  final double bottom;

  double get normalizedCenterX => ((left + right) / 2.0).clamp(0.0, 1.0);
  double get normalizedCenterY => ((top + bottom) / 2.0).clamp(0.0, 1.0);
  double get width => (right - left).clamp(0.0, 1.0);
  double get height => (bottom - top).clamp(0.0, 1.0);
  double get boxAreaRatio => (width * height).clamp(0.0, 1.0);

  /// 3B Mekansal Ses için sürekli yatay açı (azimuth):
  /// -1.0 (tam sol), 0.0 (tam merkez), +1.0 (tam sağ).
  double get azimuth => ((normalizedCenterX - 0.5) * 2.0).clamp(-1.0, 1.0);

  /// Görme engelli kullanıcılar için saat yönü karşılığı (Saat 10 - Saat 2).
  String get clockDirection {
    final x = normalizedCenterX;
    if (x < 0.22) return 'saat 10 yönünde';
    if (x < 0.40) return 'saat 11 yönünde';
    if (x <= 0.60) return 'saat 12 yönünde';
    if (x <= 0.78) return 'saat 1 yönünde';
    return 'saat 2 yönünde';
  }

  /// Kısa Türkçe yön ifadesi.
  String get shortDirection {
    final x = normalizedCenterX;
    if (x < 0.33) return 'Solunda';
    if (x > 0.66) return 'Sağında';
    return 'Önünde';
  }

  factory DetectionResult.fromCenter({
    required String label,
    required double confidence,
    required double cx,
    required double cy,
    required double w,
    required double h,
  }) {
    return DetectionResult(
      label: label,
      confidence: confidence,
      left: (cx - w / 2.0).clamp(0.0, 1.0),
      top: (cy - h / 2.0).clamp(0.0, 1.0),
      right: (cx + w / 2.0).clamp(0.0, 1.0),
      bottom: (cy + h / 2.0).clamp(0.0, 1.0),
    );
  }
}
