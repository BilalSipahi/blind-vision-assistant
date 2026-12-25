import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../services/logging/app_logger.dart';
import '../data/study_store.dart';
import '../domain/study_record.dart';

/// Süren ya da sonucu girilmeyi bekleyen görev.
class ActiveTask {
  const ActiveTask({required this.task, required this.start, this.end});
  final StudyTask task;
  final double start;

  /// Doluysa süre durmuştur, sonuç bekleniyordur.
  final double? end;
}

class StudyState {
  const StudyState({this.participant, this.active, this.records = const <StudyRecord>[], this.storageFailed = false});

  final String? participant;
  final ActiveTask? active;
  final List<StudyRecord> records;

  /// Son kayıt dosyaya yazılamadı ya da eski kayıtlar okunamadı.
  final bool storageFailed;

  Iterable<StudyRecord> of(String? code) => records.where((r) => r.participant == code);
}

/// Test Modu: testi yöneten kişi görevi başlatır ve bitirir; mod geçişi, komut
/// ve cevap süresi kendiliğinden sayılır. Söylenen söz buraya hiç gelmez.
class StudyController extends Notifier<StudyState> {
  StudyController({StudyStore? store, this._elapsed}) : store = store ?? StudyStore();

  static const List<String> participants = <String>['K1', 'K2', 'K3', 'K4', 'K5', 'PILOT'];

  final StudyStore store;

  /// Testte sahte saat; gerçekte [_watch].
  final Duration Function()? _elapsed;
  final Stopwatch _watch = Stopwatch();

  /// Uygulama yeniden açıldıysa oturum kaldığı saniyeden sürer.
  double _offset = 0;
  Future<void>? _loading;

  final Set<String> _seenCommands = <String>{};
  final List<int> _latencies = <int>[];
  int _retries = 0, _modeChanges = 0, _commands = 0, _notHeard = 0;
  double? _commandAt;

  @override
  StudyState build() => const StudyState();

  double get _now => _offset + (_elapsed?.call() ?? _watch.elapsed).inMilliseconds / 1000;

  bool get _running => state.active != null && state.active!.end == null;

  void _set({String? participant, ActiveTask? active, List<StudyRecord>? records, bool? storageFailed}) =>
      state = StudyState(
        participant: participant ?? state.participant,
        active: active,
        records: records ?? state.records,
        storageFailed: storageFailed ?? state.storageFailed,
      );

  Future<void> load() => _loading ??= () async {
        try {
          final saved = await store.load();
          if (ref.mounted && saved.isNotEmpty) {
            _set(active: state.active, records: <StudyRecord>[...saved, ...state.records]);
          }
        } catch (e, st) {
          log.warning('TestModu', 'Eski kayıtlar okunamadı', e, st);
          if (ref.mounted) _set(active: state.active, storageFailed: true);
        }
      }();

  /// Katılımcı seçilince oturum süresi başlar.
  void selectParticipant(String code) {
    if (state.active != null || code == state.participant) return;
    _watch
      ..reset()
      ..start();
    _offset = 0;
    final last = state.of(code).fold<double>(0, (m, r) => r.end > m ? r.end : m);
    _offset = last - (_elapsed?.call().inMilliseconds ?? 0) / 1000;
    _set(participant: code);
  }

  void start(StudyTask task) {
    if (state.participant == null || state.active != null) return;
    _seenCommands.clear();
    _latencies.clear();
    _retries = _modeChanges = _commands = _notHeard = 0;
    _commandAt = null;
    _set(active: ActiveTask(task: task, start: _now));
  }

  /// Süreyi durdurur; sonuç [save] ile girilir.
  void stop() {
    final active = state.active;
    if (active == null || active.end != null) return;
    _set(active: ActiveTask(task: active.task, start: active.start, end: _now));
  }

  /// Yanlışlıkla durdurulduysa: görev, hiç durmamış gibi sürer.
  void resume() {
    final active = state.active;
    if (active != null) _set(active: ActiveTask(task: active.task, start: active.start));
  }

  void discard() => _set();

  Future<void> save(StudyOutcome outcome, {int helpCount = 0, int criticalErrors = 0, int safeRefusals = 0}) async {
    final active = state.active;
    final end = active?.end;
    final code = state.participant;
    if (active == null || end == null || code == null) return;
    final record = StudyRecord(
      participant: code,
      order: state.of(code).length + 1,
      task: active.task,
      start: active.start,
      end: end,
      outcome: outcome,
      helpCount: helpCount,
      retries: _retries,
      modeChanges: _modeChanges,
      commands: _commands,
      notHeard: _notHeard,
      meanLatencyMs: _latencies.isEmpty ? null : _latencies.reduce((a, b) => a + b) ~/ _latencies.length,
      criticalErrors: criticalErrors,
      safeRefusals: safeRefusals,
    );
    _set(records: <StudyRecord>[...state.records, record]);
    await _persist();
  }

  Future<void> clear() async {
    _set(active: state.active, records: const <StudyRecord>[]);
    await _persist();
  }

  Future<void> _persist() async {
    var failed = false;
    try {
      await _loading;
      await store.save(state.records);
    } catch (e, st) {
      log.warning('TestModu', 'Kayıt yazılamadı', e, st);
      failed = true;
    }
    if (ref.mounted) _set(active: state.active, storageFailed: failed);
  }

  // --- Uygulamadan gelen olaylar ---------------------------------------------

  void modeChanged() {
    if (_running) _modeChanges++;
  }

  /// [kind] komutun türüdür ("findLostItem:şişe"); söylenen cümle değildir.
  void commandHeard(String kind) {
    if (!_running) return;
    _commands++;
    if (!_seenCommands.add(kind)) _retries++;
    _commandAt = _now;
  }

  void commandNotHeard() {
    if (_running) _notHeard++;
  }

  /// Komuttan sonraki ilk cümle başladı.
  void responseStarted() {
    final at = _commandAt;
    _commandAt = null;
    if (at != null && _running) _latencies.add(((_now - at) * 1000).round());
  }
}

final studyProvider = NotifierProvider<StudyController, StudyState>(StudyController.new);
