import '../../services/logging/app_logger.dart';
import '../models/app_mode.dart';

/// Bir modun bellekte tuttuğu ağır parça (tespit modeli, para motoru…).
abstract interface class ModePipeline {
  /// Kamera akışı kesilmeden çağrılır.
  Future<void> onActivate();
  Future<void> onDeactivate();
}

/// Aynı anda yalnızca bir ağır yapay zeka hattını bellekte tutar.
///
/// Geçişler sıraya girer: önce eski hat bırakılır, sonra yenisi yüklenir. Hızlı
/// art arda geçişte aradaki modların modeli hiç yüklenmez.
class ModeLifecycleManager {
  ModeLifecycleManager(this._pipelineOf, {this._current, this._active});

  final ModePipeline Function(AppMode mode) _pipelineOf;
  ModePipeline? _active;
  AppMode? _current;
  AppMode? _wanted;
  Future<void>? _switching;

  /// Hattı yüklü olan mod; geçiş sürerken eskisi.
  AppMode? get current => _current;

  /// İstenen moda geçiş bitince tamamlanır.
  Future<void> switchTo(AppMode mode) {
    _wanted = mode;
    return _switching ??= _run().whenComplete(() => _switching = null);
  }

  Future<void> _run() async {
    while (_wanted != _current) {
      final mode = _wanted!;
      final next = _pipelineOf(mode);
      if (!identical(next, _active)) {
        final old = _active;
        _active = null;
        if (old != null) await _guard('bırakılamadı', old.onDeactivate);
        if (_wanted != mode) {
          _current = null;
          continue;
        }
        await _guard('yüklenemedi', next.onActivate);
        _active = next;
      }
      _current = mode;
    }
  }

  /// Bir hattın hatası mod geçişini kilitlemez.
  static Future<void> _guard(String what, Future<void> Function() step) async {
    try {
      await step();
    } catch (e, st) {
      log.error('ModHattı', 'Mod hattı $what', e, st);
    }
  }
}
