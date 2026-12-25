import 'package:material_ui/material_ui.dart';

import '../../core/models/app_mode.dart';
import '../theme/app_theme.dart';

/// Alttaki 5 büyük mod sekmesi (Yürüyüş | Eşya | Para | Market | İlaç).
class ModeTabBar extends StatelessWidget {
  const ModeTabBar({
    super.key,
    required this.activeMode,
    required this.onSelected,
  });

  final AppMode activeMode;
  final ValueChanged<AppMode> onSelected;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: AppMode.values
          .map((mode) {
            final bool selected = mode == activeMode;
            return Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: Semantics(
                  selected: selected,
                  button: true,
                  label: mode.title,
                  child: InkWell(
                    key: Key('mode_tab_${mode.name}'),
                    borderRadius: BorderRadius.circular(13),
                    onTap: () => onSelected(mode),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      decoration: BoxDecoration(
                        color: selected
                            ? mode.accentColor
                            : const Color(0xFF1A202B),
                        borderRadius: BorderRadius.circular(13),
                        border: Border.all(
                          color: selected
                              ? mode.accentColor
                              : AppColors.outline,
                          width: 1.4,
                        ),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Icon(
                            mode.icon,
                            size: 22,
                            color: selected ? Colors.black : Colors.white,
                          ),
                          const SizedBox(height: 3),
                          Text(
                            mode.shortLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: selected ? Colors.black : Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          })
          .toList(growable: false),
    );
  }
}
