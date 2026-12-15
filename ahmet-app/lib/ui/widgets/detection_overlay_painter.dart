import 'package:material_ui/material_ui.dart';

import '../../core/engines/currency_parser.dart';
import '../../core/engines/decision_engine.dart';
import '../../core/models/detection_result.dart';
import '../../core/models/obstacle_alert.dart';

/// Canlı kamera görüntüsü üzerinde hem YOLOv8n-OIV7 (601 sınıf) tespitlerini
/// hem de MiDaS derinlik haritasının yakaladığı bilinmeyen yakın nesneleri çizer.
class DetectionOverlayPainter extends CustomPainter {
  const DetectionOverlayPainter({
    required this.detections,
    this.unknownObstacles = const <DetectionResult>[],
    this.activeAlert,
  });

  final List<DetectionResult> detections;
  final List<DetectionResult> unknownObstacles;
  final ObstacleAlert? activeAlert;

  @override
  void paint(Canvas canvas, Size size) {
    final engine = DecisionEngine();
    final scaleFactor = (size.width / 400.0).clamp(1.0, 3.0);

    // 1. Bilinmeyen yakın derinlik engelleri (turuncu çerçeve + "YAKIN NESNE")
    for (final obs in unknownObstacles) {
      final rect = Rect.fromLTRB(
        obs.left * size.width,
        obs.top * size.height,
        obs.right * size.width,
        obs.bottom * size.height,
      );
      const amber = Color(0xFFFF9100);
      final paint = Paint()
        ..color = amber
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.0 * scaleFactor;
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(10 * scaleFactor)),
        paint,
      );
      _drawTag(canvas, size, rect, 'YAKIN NESNE', amber, scaleFactor);
    }

    // 2. BlindVision-30 YOLO11s + TL Madeni Para / Banknot tespitleri
    for (final det in detections) {
      final currencyItem = CurrencyVisionEngine.parseDetection(det);
      if (currencyItem != null) {
        final rect = Rect.fromLTRB(
          det.left * size.width,
          det.top * size.height,
          det.right * size.width,
          det.bottom * size.height,
        );
        final strokeColor = currencyItem.isCoin
            ? const Color(0xFFFFD600)
            : const Color(0xFF00E676);
        final paint = Paint()
          ..color = strokeColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3.5 * scaleFactor;
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect, Radius.circular(10 * scaleFactor)),
          paint,
        );
        final confPct = (det.confidence * 100).round();
        _drawTag(
          canvas,
          size,
          rect,
          '${currencyItem.shortTag} %$confPct',
          strokeColor,
          scaleFactor,
        );
        continue;
      }

      final isKnown = engine.getDisplayLabel(det.label) != null;
      if (isKnown && !engine.meetsConfidenceThreshold(det)) {
        continue;
      }
      final displayName = engine.getDisplayLabel(
        det.label,
        allowUnknownFallback: !isKnown &&
            det.confidence >= 0.30 &&
            (det.boxAreaRatio >= 0.035 || (det.depthProximity ?? 0.0) >= 0.65),
      );
      if (displayName == null) continue;

      final rect = Rect.fromLTRB(
        det.left * size.width,
        det.top * size.height,
        det.right * size.width,
        det.bottom * size.height,
      );

      final isStairs = displayName == 'merdiven';
      final isOutdoorDanger = displayName == 'çukur' ||
          displayName == 'su kanalı' ||
          displayName == 'bozuk yol' ||
          displayName == 'su birikintisi' ||
          displayName == 'bariyer' ||
          displayName == 'yol engeli';
      final isCrosswalk = displayName == 'yaya geçidi';
      final isPedRed = displayName == 'kırmızı yaya ışığı';
      final isPedGreen = displayName == 'yeşil yaya ışığı';
      final isTrafficRed =
          displayName == 'trafik ışığı' && det.trafficLightColor == 'red';
      final isTrafficGreen =
          displayName == 'trafik ışığı' && det.trafficLightColor == 'green';
      final isTrafficYellow =
          displayName == 'trafik ışığı' && det.trafficLightColor == 'yellow';
      final isTopAlert =
          activeAlert != null && activeAlert!.objectLabel == displayName;
      final Color strokeColor;
      if (isStairs ||
          isOutdoorDanger ||
          isPedRed ||
          isTrafficRed ||
          (isTopAlert && activeAlert!.urgency == AlertUrgency.critical)) {
        strokeColor = const Color(0xFFFF1744);
      } else if (isPedGreen || isTrafficGreen || isCrosswalk) {
        strokeColor = const Color(0xFF00E676);
      } else if (isTrafficYellow) {
        strokeColor = const Color(0xFFFFD600);
      } else if (isTopAlert) {
        strokeColor = const Color(0xFFFFD600);
      } else if (displayName == 'nesne') {
        strokeColor = const Color(0xFFFF9100);
      } else {
        strokeColor = const Color(0xFF00E5FF);
      }

      final paint = Paint()
        ..color = strokeColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = (isTopAlert || isStairs || isOutdoorDanger || isPedRed || isPedGreen || isTrafficRed
                ? 4.0
                : 2.5) *
            scaleFactor;

      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(8 * scaleFactor)),
        paint,
      );

      final confPct = (det.confidence * 100).round();
      final tagLabel = isPedRed
          ? 'YAYA KIRMIZI %$confPct'
          : isPedGreen
              ? 'YAYA YEŞİL %$confPct'
              : isTrafficRed
                  ? 'KIRMIZI IŞIK'
                  : isTrafficGreen
                      ? 'ARAÇ YEŞİL'
                      : isTrafficYellow
                          ? 'SARI IŞIK'
                          : '$displayName %$confPct';
      _drawTag(canvas, size, rect, tagLabel, strokeColor, scaleFactor);
    }
  }

  void _drawTag(
    Canvas canvas,
    Size size,
    Rect rect,
    String text,
    Color bgColor,
    double scaleFactor,
  ) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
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
      (rect.top - tp.height - padY * 2 - 2).clamp(
        4.0,
        (size.height - tp.height - padY * 2 - 4).clamp(4.0, size.height),
      ),
      tp.width + padX * 2,
      tp.height + padY * 2,
    );

    canvas.drawRRect(
      RRect.fromRectAndRadius(bgRect, Radius.circular(6 * scaleFactor)),
      Paint()..color = bgColor,
    );
    tp.paint(canvas, Offset(bgRect.left + padX, bgRect.top + padY));
  }

  @override
  bool shouldRepaint(covariant DetectionOverlayPainter oldDelegate) {
    return oldDelegate.detections != detections ||
        oldDelegate.unknownObstacles != unknownObstacles ||
        oldDelegate.activeAlert != activeAlert;
  }
}
