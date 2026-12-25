import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../data/banknote_detector.dart';
import '../data/money_recognizer.dart';
import '../data/recognizer_banknote_detector.dart';
import '../domain/banknote_decision.dart';
import 'money_eval.dart';

class MoneyEvalState {
  const MoneyEvalState({
    this.rootPath,
    this.sampleCount = 0,
    this.skipped = const <String>[],
    this.running = false,
    this.done = 0,
    this.summary,
    this.csvPath,
    this.error,
  });

  /// Fotoğrafların beklendiği klasör (`.../files/para_test`).
  final String? rootPath;
  final int sampleCount;
  final List<String> skipped;
  final bool running;
  final int done;
  final EvalSummary? summary;
  final String? csvPath;
  final String? error;

  MoneyEvalState copyWith({
    String? rootPath,
    int? sampleCount,
    List<String>? skipped,
    bool? running,
    int? done,
    EvalSummary? summary,
    String? csvPath,
    String? error,
    bool clearError = false,
  }) =>
      MoneyEvalState(
        rootPath: rootPath ?? this.rootPath,
        sampleCount: sampleCount ?? this.sampleCount,
        skipped: skipped ?? this.skipped,
        running: running ?? this.running,
        done: done ?? this.done,
        summary: summary ?? this.summary,
        csvPath: csvPath ?? this.csvPath,
        error: clearError ? null : (error ?? this.error),
      );
}

/// Canlı uygulamadaki motorun aynısı.
final banknoteDetectorProvider = Provider<BanknoteDetector>(
  (ref) => RecognizerBanknoteDetector(ParaTanimaRecognizer()),
);

/// `para_tanima`'nın güveni olasılık değil, 0,60-0,99 arasında bir kanıt
/// puanıdır; canlıda da eşik uygulanmaz, onun yerine kareler oylanır. Ölçüm
/// aynı kuralı kullanır; puanlar CSV'ye yazıldığı için eşik sonradan seçilebilir.
const BanknoteDecider liveEngineDecider = BanknoteDecider(acceptConfidence: 0, considerConfidence: 0);

/// Ölçüm klasörünün kökü: Android'de `adb push` ile erişilebilen
/// `/sdcard/Android/data/<paket>/files`.
final moneyEvalBaseDirProvider = Provider<Future<Directory> Function()>((ref) => () async {
      try {
        final ext = await getExternalStorageDirectory();
        if (ext != null) return ext;
      } catch (_) {}
      return getApplicationDocumentsDirectory();
    });

class MoneyEvalController extends Notifier<MoneyEvalState> {
  static const String inputFolder = 'para_test';
  static const String outputFolder = 'para_sonuclari';

  bool _cancel = false;

  @override
  MoneyEvalState build() => const MoneyEvalState();

  Future<Directory> _base() => ref.read(moneyEvalBaseDirProvider)();

  /// Klasörü tarar (yoksa oluşturur); bulunan fotoğraf sayısını döner.
  Future<int> scan() async {
    try {
      final root = Directory('${(await _base()).path}${Platform.pathSeparator}$inputFolder');
      await root.create(recursive: true);
      final skipped = <String>[];
      final samples = await MoneyEvalRunner.scan(root, skipped: skipped);
      state = state.copyWith(rootPath: root.path, sampleCount: samples.length, skipped: skipped, clearError: true);
      return samples.length;
    } catch (e) {
      state = state.copyWith(error: 'Klasör okunamadı: $e');
      return 0;
    }
  }

  /// Ölçümü çalıştırır; bitince özeti döner (iptalde de o ana kadarki).
  Future<EvalSummary?> start() async {
    if (state.running) return null;
    _cancel = false;
    try {
      final base = await _base();
      final root = Directory('${base.path}${Platform.pathSeparator}$inputFolder');
      final skipped = <String>[];
      final samples = await MoneyEvalRunner.scan(root, skipped: skipped);
      state = state.copyWith(
        rootPath: root.path,
        sampleCount: samples.length,
        skipped: skipped,
        running: true,
        done: 0,
        clearError: true,
      );
      final detector = ref.read(banknoteDetectorProvider);
      final runner = MoneyEvalRunner(detector: detector, decider: liveEngineDecider);
      final predictions = await runner.run(
        samples,
        onProgress: (done, _) => state = state.copyWith(done: done),
        cancelled: () => _cancel,
      );
      await detector.close();
      final summary = EvalSummary(predictions);
      String? csvPath;
      if (predictions.isNotEmpty) {
        final outDir = Directory('${base.path}${Platform.pathSeparator}$outputFolder');
        await outDir.create(recursive: true);
        final stamp = DateTime.now().toIso8601String().replaceAll(RegExp(r'[:.]'), '-').substring(0, 19);
        final file = File('${outDir.path}${Platform.pathSeparator}para_tahminleri_$stamp.csv');
        await file.writeAsString(MoneyEvalRunner.toCsv(predictions));
        csvPath = file.path;
      }
      state = state.copyWith(running: false, summary: summary, csvPath: csvPath);
      return summary;
    } catch (e) {
      state = state.copyWith(running: false, error: 'Ölçüm yapılamadı: $e');
      return null;
    }
  }

  void cancel() => _cancel = true;
}

final moneyEvalProvider = NotifierProvider<MoneyEvalController, MoneyEvalState>(MoneyEvalController.new);
