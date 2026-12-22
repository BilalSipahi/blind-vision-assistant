import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/frame_quality.dart';
import '../domain/item_detector.dart';
import '../domain/lost_item_guidance.dart';
import 'trial_log.dart';

/// Arama akışının deneme kaydına bildirdiği olaylar.
abstract interface class LostItemTrialSink {
  /// Kayıt açık mı? (Kapalıyken arama ek iş yapmaz.)
  bool get isRecording;

  void searchStarted(ItemQuery query, {required DetectorLayer? plannedLayer, required DateTime at, AmbientLight? light});

  /// Her algılama sonucu; [frameIntervalMs] cihaz içi modelin kare aralığı.
  void detectionResult(ItemDetectionResult result, {double? frameIntervalMs});

  void searchEnded(LostItemGuidance guidance, {required DateTime at});
}

class TrialLogState {
  const TrialLogState({this.enabled = false, this.records = const <TrialRecord>[], this.activeNo});
  final bool enabled;
  final List<TrialRecord> records;

  /// Süren denemenin numarası.
  final int? activeNo;

  TrialSummary get summary => TrialSummary(records);
  TrialRecord? get last => records.isEmpty ? null : records.last;
}

class _ActiveTrial {
  _ActiveTrial(this.no, this.query, this.plannedLayer, this.startedAt, this.light);
  final int no;
  final ItemQuery query;
  final DetectorLayer? plannedLayer;
  final DateTime startedAt;
  final AmbientLight? light;
  final List<double> latencies = <double>[];
  int falseAlarms = 0;
  String? lastProblem;
}

/// Deneme kaydı ve başarı raporu (test ayarları sayfası bunu dinler).
class TrialLogController extends Notifier<TrialLogState> implements LostItemTrialSink {
  TrialLogController({TrialLogStore? store}) : _store = store ?? TrialLogStore();

  final TrialLogStore _store;
  _ActiveTrial? _active;
  bool _loaded = false;

  @override
  TrialLogState build() => const TrialLogState();

  TrialLogStore get store => _store;

  /// Kayıtlı denemeleri dosyadan okur (bir kez).
  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    final records = await _store.load();
    state = TrialLogState(enabled: state.enabled, records: records, activeNo: state.activeNo);
  }

  void setEnabled(bool enabled) {
    if (!enabled) _active = null;
    state = TrialLogState(enabled: enabled, records: state.records, activeNo: enabled ? state.activeNo : null);
  }

  @override
  bool get isRecording => state.enabled;

  int get _nextNo => state.records.fold<int>(0, (m, r) => r.denemeNo > m ? r.denemeNo : m) + 1;

  @override
  void searchStarted(ItemQuery query, {required DetectorLayer? plannedLayer, required DateTime at, AmbientLight? light}) {
    if (!state.enabled) return;
    final no = _nextNo;
    _active = _ActiveTrial(no, query, plannedLayer, at, light);
    state = TrialLogState(enabled: true, records: state.records, activeNo: no);
  }

  @override
  void detectionResult(ItemDetectionResult result, {double? frameIntervalMs}) {
    final a = _active;
    if (a == null || result.pending) return;
    if (result.error != null) {
      a.lastProblem = 'baglanti';
    } else if (result.qualityIssue != null) {
      a.lastProblem = switch (result.qualityIssue!) {
        FrameQualityIssue.dark => 'karanlik',
        FrameQualityIssue.blurry => 'bulanik',
        FrameQualityIssue.occluded => 'kapali',
      };
    }
    if (result.layer == DetectorLayer.localVlm) {
      if (result.error == null && result.latency > Duration.zero) a.latencies.add(result.latency.inMilliseconds.toDouble());
    } else if (frameIntervalMs != null && frameIntervalMs > 0 && frameIntervalMs < 5000) {
      a.latencies.add(frameIntervalMs);
    }
  }

  @override
  void searchEnded(LostItemGuidance g, {required DateTime at}) {
    final a = _active;
    if (a == null || !identical(a.query, g.query)) return;
    _active = null;
    final found = g.status == SearchStatus.found;
    final layer = g.layer ?? a.plannedLayer;
    final record = TrialRecord(
      denemeNo: a.no,
      hedefSorgu: a.query.rawText,
      algilamaKatmani: layer?.logName ?? 'yok',
      modelSinifIci: a.query.inModelVocabulary,
      ortamIsigi: a.light?.logName ?? 'bilinmiyor',
      mesafeTahminiM: g.distanceMeters,
      bulundu: found,
      bulmaSuresiSn: found && g.foundAt != null ? g.foundAt!.difference(a.startedAt).inMilliseconds / 1000 : null,
      yanlisAlarmSayisi: a.falseAlarms,
      gecikmeMs: a.latencies.isEmpty ? null : (a.latencies.reduce((x, y) => x + y) / a.latencies.length).round(),
      hataNedeni: found
          ? null
          : switch (g.status) {
              SearchStatus.cancelled => 'iptal',
              _ => a.lastProblem ?? 'zaman_asimi',
            },
      tarih: at,
    );
    _commit([...state.records, record], activeNo: null);
  }

  /// "Yanlış alarm": süren denemede sayar; deneme bittiyse son denemeyi
  /// "yanlış eşya, bulunamadı" olarak düzeltir. Söylenecek cümleyi döner.
  String markFalseAlarm() {
    final a = _active;
    if (a != null) {
      a.falseAlarms++;
      return 'Yanlış alarm kaydedildi. Deneme ${a.no} sürüyor.';
    }
    final last = state.last;
    if (last == null) return 'Düzeltilecek deneme yok.';
    _replaceLast(last.copyWith(bulundu: false, yanlisAlarmSayisi: last.yanlisAlarmSayisi + 1, hataNedeni: 'yanlis_esya'));
    return 'Deneme ${last.denemeNo} yanlış eşya olarak işaretlendi.';
  }

  /// Son denemeyi elle "doğru bulundu" yapar.
  String markLastCorrect() {
    final last = state.last;
    if (last == null) return 'Düzeltilecek deneme yok.';
    _replaceLast(last.copyWith(bulundu: true, clearHata: true));
    return 'Deneme ${last.denemeNo} doğru bulundu olarak işaretlendi.';
  }

  void clear() {
    _active = null;
    _commit(const <TrialRecord>[], activeNo: null);
  }

  void _replaceLast(TrialRecord r) => _commit([...state.records.take(state.records.length - 1), r], activeNo: state.activeNo);

  void _commit(List<TrialRecord> records, {required int? activeNo}) {
    state = TrialLogState(enabled: state.enabled, records: List.unmodifiable(records), activeNo: activeNo);
    unawaited(_store.save(records).catchError((Object _) {}));
  }
}

final trialLogProvider = NotifierProvider<TrialLogController, TrialLogState>(TrialLogController.new);
