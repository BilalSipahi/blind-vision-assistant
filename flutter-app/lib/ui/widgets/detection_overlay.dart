import 'package:material_ui/material_ui.dart';

import '../../models/detection_result.dart';
import '../../services/decision_engine.dart';

class DetectionOverlayPainter extends CustomPainter {
  DetectionOverlayPainter({
    required this.detections,
    required this.decisionEngine,
    required this.accentColor,
  });

  final List<DetectionResult> detections;
  final DecisionEngine decisionEngine;
  final Color accentColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (detections.isEmpty) return;

    DetectionResult? primary;
    for (final d in detections) {
      if (decisionEngine.getDisplayLabel(d.label) == null) continue;
      if (primary == null || d.boxAreaRatio > primary.boxAreaRatio) {
        primary = d;
      }
    }

    for (final d in detections) {
      final displayLabel = decisionEngine.getDisplayLabel(d.label);
      if (displayLabel == null) continue;

      final bool isPrimary = identical(d, primary);
      final Color boxColor = isPrimary ? accentColor : Colors.white70;

      final double left = ((d.normalizedCenterX - d.normalizedWidth / 2) * size.width)
          .clamp(0.0, size.width);
      final double top = ((d.normalizedCenterY - d.normalizedHeight / 2) * size.height)
          .clamp(0.0, size.height);
      final double width = (d.normalizedWidth * size.width).clamp(0.0, size.width - left);
      final double height =
          (d.normalizedHeight * size.height).clamp(0.0, size.height - top);

      final rect = Rect.fromLTWH(left, top, width, height);
      final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(10));

      final paint = Paint()
        ..color = boxColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = isPrimary ? 3.5 : 2.0;

      canvas.drawRRect(rrect, paint);

      final labelText = '$displayLabel %${(d.confidence * 100).round()}';
      final textPainter = TextPainter(
        text: TextSpan(
          text: labelText,
          style: TextStyle(
            color: isPrimary ? Colors.black : Colors.white,
            fontSize: isPrimary ? 14 : 12,
            fontWeight: FontWeight.w700,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();

      final double pillTop = (top - textPainter.height - 8).clamp(0.0, size.height - 24);
      final pillRect = RRect.fromRectAndRadius(
        Rect.fromLTWH(
          left,
          pillTop,
          textPainter.width + 14,
          textPainter.height + 6,
        ),
        const Radius.circular(6),
      );

      final pillPaint = Paint()
        ..color = isPrimary ? accentColor : Colors.black.withValues(alpha: 0.72);
      canvas.drawRRect(pillRect, pillPaint);
      textPainter.paint(canvas, Offset(left + 7, pillTop + 3));
    }
  }

  @override
  bool shouldRepaint(covariant DetectionOverlayPainter oldDelegate) {
    return oldDelegate.detections != detections ||
        oldDelegate.accentColor != accentColor;
  }
}

