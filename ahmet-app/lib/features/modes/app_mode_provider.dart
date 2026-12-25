import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models/app_mode.dart';

/// Aktif mod (Serbest Yürüyüş, Kayıp Eşya, Para ve Ödeme, Market).
///
/// Modun tek kaynağıdır; geçişin yan etkileri (titreşim, kısa ses, sesli onay,
/// motor sıfırlama) ana ekrandaki `_switchToMode` içinde kalır.
class AppModeNotifier extends Notifier<AppMode> {
  @override
  AppMode build() => AppMode.freeWalk;

  AppMode? _lastOpenMode;

  /// Şu anki moddan önce açık olan mod; mod hiç değişmediyse `null`.
  AppMode? get lastOpenMode => _lastOpenMode;

  void select(AppMode mode) {
    // Aynı mod yeniden seçilirse "önceki mod" bozulmasın.
    if (mode == state) return;
    _lastOpenMode = state;
    state = mode;
  }
}

final appModeProvider = NotifierProvider<AppModeNotifier, AppMode>(
  AppModeNotifier.new,
);
