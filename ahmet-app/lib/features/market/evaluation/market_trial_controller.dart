import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../services/logging/app_logger.dart';
import '../domain/product.dart';
import 'market_trial_log.dart';

/// Market oturumunun deneme kaydına bildirdiği olaylar. Kayıt kapalıyken
/// hiçbiri iş yapmaz.
abstract interface class MarketTrialSink {
  /// Yeni bir paket kameranın önüne geldi.
  void packSeen(DateTime at);

  /// Ürün söylendi ([layer] `null` ise bulunamadı).
  void productResult({required String query, RecognitionLayer? layer, required DateTime at, String? error});

  /// SKT / alerjen / fiyat soruldu; [refused] ise güvenli ret verildi.
  void fieldAnswered(TrialField field, {required bool refused, String? reason});

  /// Kullanıcıya düzeltme yönergesi verildi.
  void guidanceGiven();

  /// Paket çekildi ya da moddan çıkıldı.
  void packGone(DateTime at);
}

class MarketTrialState {
  const MarketTrialState({
    this.enabled = false,
    this.packaging = PackagingType.carton,
    this.trials = const <MarketTrial>[],
    this.active,
  });

  final bool enabled;
  final PackagingType packaging;
  final List<MarketTrial> trials;

  /// Süren deneme (paket elde).
  final MarketTrial? active;

  MarketTrial? get latest => active ?? (trials.isEmpty ? null : trials.last);
  MarketTrialReport get report => MarketTrialReport(trials);
}

class MarketTrialController extends Notifier<MarketTrialState> implements MarketTrialSink {
  MarketTrialController({MarketTrialStore? store, DateTime Function()? clock})
      : _store = store ?? MarketTrialStore(),
        _clock = clock ?? DateTime.now;

  final MarketTrialStore _store;
  final DateTime Function() _clock;
  String _sessionId = '';
  bool _loaded = false;
  bool _needsRecovery = false;

  MarketTrialStore get store => _store;

  @override
  MarketTrialState build() => const MarketTrialState();

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    final trials = await _store.load();
    _set(trials: <MarketTrial>[...trials, ...state.trials]);
  }

  void setEnabled(bool enabled) {
    if (enabled == state.enabled) return;
    if (!enabled) packGone(_clock());
    final n = _clock();
    String two(int v) => v.toString().padLeft(2, '0');
    if (enabled) _sessionId = '${n.year}${two(n.month)}${two(n.day)}_${two(n.hour)}${two(n.minute)}${two(n.second)}';
    state = MarketTrialState(enabled: enabled, packaging: state.packaging, trials: state.trials);
  }

  void setPackaging(PackagingType type) => state =
      MarketTrialState(enabled: state.enabled, packaging: type, trials: state.trials, active: state.active);

  @override
  void packSeen(DateTime at) {
    if (!state.enabled || state.active != null) return;
    _needsRecovery = false;
    final last = state.trials.where((t) => t.sessionId == _sessionId).fold<int>(0, (m, t) => t.no > m ? t.no : m);
    _set(active: MarketTrial(sessionId: _sessionId, no: last + 1, packaging: state.packaging, at: at));
  }

  @override
  void productResult({required String query, RecognitionLayer? layer, required DateTime at, String? error}) {
    if (!state.enabled) return;
    // Aynı paket çekilmeden yeni barkod okunduysa bu yeni bir denemedir.
    final current = state.active;
    if (current != null && current.query.isNotEmpty && current.found && current.query != query) packGone(at);
    packSeen(at);
    final active = state.active!;
    final found = layer != null;
    _set(
      active: active.copyWith(
        // Kayıtta bulunamayıp adı ambalajdan okunan üründe barkod korunur.
        query: active.query.isEmpty ? query : active.query,
        layer: layer?.logName,
        found: found,
        seconds: at.difference(active.at).inMilliseconds / 1000,
        recovered: _needsRecovery ? found : null,
        error: error,
        clearError: found,
      ),
    );
  }

  @override
  void fieldAnswered(TrialField field, {required bool refused, String? reason}) {
    if (!state.enabled) return;
    packSeen(_clock());
    if (refused) _needsRecovery = true;
    _set(
      active: state.active!.withVerdict(field, refused ? ReadingVerdict.safeRefusal : ReadingVerdict.unmarked).copyWith(
            recovered: _needsRecovery ? !refused : null,
            error: refused ? reason : null,
            clearError: !refused,
          ),
    );
  }

  @override
  void guidanceGiven() {
    if (!state.enabled || state.active == null) return;
    _needsRecovery = true;
    _set(active: state.active!.copyWith(recovered: false));
  }

  @override
  void packGone(DateTime at) {
    final active = state.active;
    if (active == null) return;
    state = MarketTrialState(
      enabled: state.enabled,
      packaging: state.packaging,
      trials: List<MarketTrial>.unmodifiable(<MarketTrial>[
        ...state.trials,
        active.query.isEmpty && active.error == null ? active.copyWith(error: 'zaman_asimi') : active,
      ]),
    );
    _save();
  }

  /// Deneyen kişi son okumayı doğru ya da yanlış diye işaretler.
  void mark(TrialField field, {required bool correct}) {
    final latest = state.latest;
    if (latest == null || latest.verdict(field) == ReadingVerdict.notAsked) return;
    final marked = latest.withVerdict(field, correct ? ReadingVerdict.correct : ReadingVerdict.wrong);
    if (state.active != null) {
      _set(active: marked);
    } else {
      _set(trials: <MarketTrial>[...state.trials.take(state.trials.length - 1), marked]);
      _save();
    }
  }

  void clear() {
    state = MarketTrialState(enabled: state.enabled, packaging: state.packaging);
    _save();
  }

  void _set({List<MarketTrial>? trials, MarketTrial? active}) => state = MarketTrialState(
        enabled: state.enabled,
        packaging: state.packaging,
        trials: trials == null ? state.trials : List<MarketTrial>.unmodifiable(trials),
        active: active ?? state.active,
      );

  void _save() => unawaited(
        _store.save(state.trials).catchError((Object e, StackTrace st) {
          log.warning('Market', 'Deneme kaydı yazılamadı', e, st);
        }),
      );
}

final marketTrialProvider = NotifierProvider<MarketTrialController, MarketTrialState>(MarketTrialController.new);
