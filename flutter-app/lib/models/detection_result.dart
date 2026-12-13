class DetectionResult {
  const DetectionResult({
    required this.label,
    required this.confidence,
    required this.normalizedCenterX,
    required this.normalizedCenterY,
    required this.normalizedWidth,
    required this.normalizedHeight,
  });

  final String label;
  final double confidence;
  final double normalizedCenterX;
  final double normalizedCenterY;
  final double normalizedWidth;
  final double normalizedHeight;

  double get boxAreaRatio => normalizedWidth * normalizedHeight;
}

