/// YOLOv8n-OIV7 (601 sınıf) veya MiDaS derinlik motorundan çıkan tek bir tespit.
class DetectionResult {
  const DetectionResult({
    required this.label,
    required this.confidence,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
    this.depthProximity,
    this.isUnknownObstacle = false,
    this.trafficLightColor,
  });

  /// labels_oiv7.txt dosyasından gelen ham etiket veya "tanımlanamayan engel".
  final String label;

  /// Güven skoru [0.0, 1.0].
  final double confidence;

  /// Normalize edilmiş sınırlayıcı kutu koordinatları [0.0, 1.0].
  final double left;
  final double top;
  final double right;
  final double bottom;

  /// MiDaS monoküler derinlik haritasından bu kutu için ölçülen göreceli yakınlık
  /// [0.0 uzak .. 1.0 çok yakın]. Derinlik motoru henüz çalışmadıysa null.
  final double? depthProximity;

  /// YOLO tanımlayamadığı halde derinlik haritasıyla yakalanan genel engel mi?
  final bool isUnknownObstacle;

  /// Trafik ışığı tespit edildiğinde cihaz içi HSV renk analizi sonucu:
  /// `'red'`, `'yellow'`, `'green'` veya `null`.
  final String? trafficLightColor;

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

  /// Dikey yükseklik konumu: ayak/zemin hizası (`yerde`), baş/üst hiza (`üstte`)
  /// veya normal gövde hizası (`null`).
  String? get verticalHint {
    if (bottom >= 0.86 && normalizedCenterY >= 0.68 && height <= 0.50) {
      return 'yerde';
    }
    if (bottom <= 0.40 && normalizedCenterY <= 0.28) {
      return 'üstte';
    }
    return null;
  }

  factory DetectionResult.fromCenter({
    required String label,
    required double confidence,
    required double cx,
    required double cy,
    required double w,
    required double h,
    double? depthProximity,
    bool isUnknownObstacle = false,
    String? trafficLightColor,
  }) {
    return DetectionResult(
      label: label,
      confidence: confidence,
      left: (cx - w / 2.0).clamp(0.0, 1.0),
      top: (cy - h / 2.0).clamp(0.0, 1.0),
      right: (cx + w / 2.0).clamp(0.0, 1.0),
      bottom: (cy + h / 2.0).clamp(0.0, 1.0),
      depthProximity: depthProximity,
      isUnknownObstacle: isUnknownObstacle,
      trafficLightColor: trafficLightColor,
    );
  }
}
