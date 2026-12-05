import 'package:material_ui/material_ui.dart';

import '../../core/engines/decision_engine.dart';
import '../../core/models/detection_result.dart';
import '../../core/models/obstacle_alert.dart';

/// Canlı kamera görüntüsü üzerinde YOLOv8n sınırlayıcı kutularını ve
/// 3B mekansal ses yön (azimuth) çubuğunu çizen yüksek kontrastlı katman.
class DetectionOverlayPainter extends CustomPainter {
  const DetectionOverlayPainter({
    required this.detections,
    this.activeAlert,
  });

  final List<DetectionResult> detections;
  final ObstacleAlert? activeAlert;

  @override
  void paint(Canvas canvas, Size size) {
    final engine = DecisionEngine();

    for (final det in detections) {
      final turkish = engine.getDisplayLabel(det.label);
      if (turkish == null) continue;

      final rect = Rect.fromLTRB(
        det.left * size.width,
        det.top * size.height,
        det.right * size.width,
        det.bottom * size.height,
      );

      final isTopAlert =
          activeAlert != null && activeAlert!.objectLabel == turkish;
      final strokeColor = isTopAlert
          ? (activeAlert!.urgency == AlertUrgency.critical
              ? const Color(0xFFFF1744)
              : const Color(0xFFFFD600))
          : const Color(0xFF00E676);

      final paint = Paint()
        ..color = strokeColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = isTopAlert ? 4.0 : 2.5;

      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(8)),
        paint,
      );

      final confPct = (det.confidence * 100).round();
      final tagText = '$turkish %$confPct';
      final tp = TextPainter(
        text: TextSpan(
          text: tagText,
          style: const TextStyle(
            color: Colors.black,
            fontSize: 13,
            fontWeight: FontWeight.w800,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();

      final bgRect = Rect.fromLTWH(
        rect.left.clamp(4.0, (size.width - tp.width - 12).clamp(4.0, size.width)),
        (rect.top - tp.height - 8).clamp(4.0, size.height - tp.height - 8),
        tp.width + 10,
        tp.height + 6,
      );

      canvas.drawRRect(
        RRect.fromRectAndRadius(bgRect, const Radius.circular(6)),
        Paint()..color = strokeColor,
      );
      tp.paint(canvas, Offset(bgRect.left + 5, bgRect.top + 3));
    }

    // Üst ortada 3B Mekansal Ses yön göstergesi (Sol [-1] .. Merkez [0] .. Sağ [+1])
    if (activeAlert != null) {
      final barWidth = size.width * 0.62;
      final barLeft = (size.width - barWidth) / 2;
      const barTop = 14.0;

      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(barLeft, barTop, barWidth, 8),
          const Radius.circular(4),
        ),
        Paint()..color = Colors.white24,
      );

      final normX = ((activeAlert!.azimuth + 1.0) / 2.0).clamp(0.0, 1.0);
      final dotX = barLeft + normX * barWidth;
      final dotColor = activeAlert!.urgency == AlertUrgency.critical
          ? const Color(0xFFFF1744)
          : const Color(0xFFFFD600);

      canvas.drawCircle(
        Offset(dotX, barTop + 4),
        9,
        Paint()..color = dotColor,
      );
    }
  }

  @override
  bool shouldRepaint(covariant DetectionOverlayPainter oldDelegate) {
    return oldDelegate.detections != detections ||
        oldDelegate.activeAlert != activeAlert;
  }
}
