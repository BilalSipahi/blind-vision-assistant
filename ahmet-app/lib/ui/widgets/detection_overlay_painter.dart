import 'package:material_ui/material_ui.dart';

import '../../core/engines/decision_engine.dart';
import '../../core/models/detection_result.dart';
import '../../core/models/obstacle_alert.dart';

/// Canlı kamera görüntüsü üzerinde YOLOv8n sınırlayıcı kutularını çizen
/// yüksek kontrastlı katman. Kamera önizlemesiyle birebir aynı `SizedBox`
/// koordinat uzayında çizildiği için sıfır kutu kayması sağlar.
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
    // FittedBox ölçeklemesinde yazının her çözünürlükte net okunması için orantılı font
    final scaleFactor = (size.width / 400.0).clamp(1.0, 3.0);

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
        ..strokeWidth = (isTopAlert ? 4.0 : 2.5) * scaleFactor;

      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(8 * scaleFactor)),
        paint,
      );

      final confPct = (det.confidence * 100).round();
      final tagText = '$turkish %$confPct';
      final tp = TextPainter(
        text: TextSpan(
          text: tagText,
          style: TextStyle(
            color: Colors.black,
            fontSize: 13 * scaleFactor,
            fontWeight: FontWeight.w800,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();

      final padX = 5.0 * scaleFactor;
      final padY = 3.0 * scaleFactor;
      final bgRect = Rect.fromLTWH(
        rect.left.clamp(
          4.0,
          (size.width - tp.width - padX * 2 - 4).clamp(4.0, size.width),
        ),
        (rect.top - tp.height - padY * 2 - 2)
            .clamp(4.0, (size.height - tp.height - padY * 2 - 4).clamp(4.0, size.height)),
        tp.width + padX * 2,
        tp.height + padY * 2,
      );

      canvas.drawRRect(
        RRect.fromRectAndRadius(bgRect, Radius.circular(6 * scaleFactor)),
        Paint()..color = strokeColor,
      );
      tp.paint(canvas, Offset(bgRect.left + padX, bgRect.top + padY));
    }
  }

  @override
  bool shouldRepaint(covariant DetectionOverlayPainter oldDelegate) {
    return oldDelegate.detections != detections ||
        oldDelegate.activeAlert != activeAlert;
  }
}
