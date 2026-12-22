import 'package:material_ui/material_ui.dart';

import '../../core/models/obstacle_alert.dart';
import '../theme/app_theme.dart';

/// Etkin uyarının yönünü SOL–SAĞ çubuğu üzerinde nokta olarak gösterir.
class AzimuthRadarBar extends StatelessWidget {
  const AzimuthRadarBar({super.key, required this.alert});

  final ObstacleAlert alert;

  @override
  Widget build(BuildContext context) {
    final color = alert.urgency == AlertUrgency.critical
        ? const Color(0xFFFF1744)
        : const Color(0xFFFFD600);
    return IgnorePointer(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.68),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: <Widget>[
            const Text(
              'SOL',
              style: TextStyle(
                color: Colors.white70,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final norm = ((alert.azimuth + 1.0) / 2.0).clamp(0.0, 1.0);
                  final dotX = (constraints.maxWidth - 14) * norm;
                  return SizedBox(
                    height: 14,
                    child: Stack(
                      alignment: Alignment.centerLeft,
                      children: <Widget>[
                        Container(
                          height: 4,
                          decoration: BoxDecoration(
                            color: AppColors.outline,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                        Positioned(
                          left: dotX,
                          child: Container(
                            width: 14,
                            height: 14,
                            decoration: BoxDecoration(
                              color: color,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
            const SizedBox(width: 8),
            const Text(
              'SAĞ',
              style: TextStyle(
                color: Colors.white70,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
