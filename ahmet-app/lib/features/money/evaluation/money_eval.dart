import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../data/banknote_detector.dart';
import '../domain/banknote_decision.dart';
import '../domain/denomination.dart';

/// Ölçüm setleri (klasör adlarıyla).
enum EvalSet {
  /// Okunması gereken net banknotlar: `iyi/<kupür>/<yüz>_<durum>_<ışık>_NN.jpg`.
  good('iyi'),

  /// Reddedilmesi gereken kareler: `kotu/<kupür>/<sorun>_NN.jpg`.
  bad('kotu'),

  /// Para olmayanlar: `negatif/<ad>_NN.jpg`.
  negative('negatif'),

  /// Birden fazla banknot: `coklu/<ad>_NN.jpg`.
  multiple('coklu');

  const EvalSet(this.folder);
  final String folder;

  static EvalSet? fromFolder(String f) {
    for (final s in values) {
      if (s.folder == f.toLowerCase()) return s;
    }
    return null;
  }
}

/// Dosya yolundan çıkarılan etiketli örnek.
class EvalSample {
  const EvalSample({
    required this.path,
    required this.relativePath,
    required this.set,
    this.truth,
    this.face = 'bilinmiyor',
    this.condition = 'bilinmiyor',
    this.light = 'bilinmiyor',
    this.issue = '',
  });

  final String path;
  final String relativePath;
  final EvalSet set;

  /// İyi ve kötü sette gerçek kupür; negatif/çoklu sette `null`.
  final Denomination? truth;

  /// `on` · `arka`
  final String face;

  /// `duz` · `katli` · `buruk`
  final String condition;

  /// `aydinlik` · `los`
  final String light;

  /// Kötü sette: `bulanik` · `kismi` · `parlama` · `karanlik`.
  final String issue;

  static const Set<String> faces = {'on', 'arka'};
  static const Set<String> conditions = {'duz', 'katli', 'buruk'};
  static const Set<String> lights = {'aydinlik', 'los'};
  static const Set<String> issues = {'bulanik', 'kismi', 'parlama', 'karanlik'};

  /// `iyi/50/arka_katli_los_03.jpg` gibi kök klasöre göreli yoldan.
  /// Kuralına uymayan dosya için `null` (atlanır ve sayılır).
  static EvalSample? fromRelativePath(String path, String relative) {
    final parts = relative.replaceAll('\\', '/').split('/').where((p) => p.isNotEmpty).toList();
    if (parts.length < 2) return null;
    final set = EvalSet.fromFolder(parts.first);
    if (set == null) return null;
    Denomination? truth;
    if (set == EvalSet.good || set == EvalSet.bad) {
      if (parts.length < 3) return null;
      truth = Denomination.fromCode(parts[1]);
      if (truth == null || !truth.isBanknote) return null;
    }
    final name = parts.last.toLowerCase();
    final stem = name.contains('.') ? name.substring(0, name.lastIndexOf('.')) : name;
    final tokens = stem.split(RegExp(r'[_\-\s]+')).toSet();
    String pick(Set<String> options) => tokens.firstWhere(options.contains, orElse: () => 'bilinmiyor');
    final issue = pick(issues);
    return EvalSample(
      path: path,
      relativePath: parts.join('/'),
      set: set,
      truth: truth,
      face: pick(faces),
      condition: pick(conditions),
      light: pick(lights),
      issue: set == EvalSet.bad ? (issue == 'bilinmiyor' ? 'diger' : issue) : '',
    );
  }
}

/// Bir örneğin model sonucu (CSV satırı).
class EvalPrediction {
  const EvalPrediction({
    required this.sample,
    required this.outcome,
    required this.latencyMs,
    this.predicted,
    this.confidence,
    this.boxCount = 0,
    this.rawLabels = '',
    this.qualityReject = '',
    this.error,
  });

  final EvalSample sample;

  /// `kabul` · `dusuk_guven` · `coklu` · `celiski` · `yok` · `hata`.
  final String outcome;

  /// En güvenli aday (kabul olmasa da).
  final Denomination? predicted;
  final double? confidence;
  final int boxCount;

  /// `banknote_50:0.91;banknote_5:0.40`
  final String rawLabels;
  final int latencyMs;

  /// 2. alt adımda kalite kapısı doldurur.
  final String qualityReject;
  final String? error;

  bool get accepted => outcome == DecisionOutcome.accepted.code;

  /// Söylenen değer yanlış mı? (Yalnızca kabul edilenler söylenir.)
  bool get wrongAnnouncement => accepted && sample.truth != null && predicted != sample.truth;
  bool get correct => accepted && sample.truth != null && predicted == sample.truth;

  static const List<String> csvHeader = <String>[
    'dosya',
    'set',
    'gercek',
    'yuz',
    'durum',
    'isik',
    'sorun',
    'karar',
    'tahmin',
    'guven',
    'kutu_sayisi',
    'ham_etiketler',
    'kalite_red',
    'gecikme_ms',
    'hata',
  ];

  List<String> toCsvRow() => <String>[
        sample.relativePath,
        sample.set.folder,
        sample.truth?.code ?? '',
        sample.face,
        sample.condition,
        sample.light,
        sample.issue,
        outcome,
        predicted?.code ?? '',
        confidence == null ? '' : confidence!.toStringAsFixed(3),
        '$boxCount',
        rawLabels,
        qualityReject,
        '$latencyMs',
        error ?? '',
      ].map(_cell).toList();

  static String _cell(String s) =>
      s.contains(RegExp(r'[",\n\r]')) ? '"${s.replaceAll('"', '""')}"' : s;
}

/// Hızlı özet (ayrıntılı matris `ai-pipeline/currency_eval_report.py`'de).
class EvalSummary {
  EvalSummary(this.predictions);
  final List<EvalPrediction> predictions;

  Iterable<EvalPrediction> _of(EvalSet s) => predictions.where((p) => p.sample.set == s);

  int get goodTotal => _of(EvalSet.good).length;
  int get goodCorrect => _of(EvalSet.good).where((p) => p.correct).length;
  int get wrongAnnouncements => predictions.where((p) => p.wrongAnnouncement).length;
  int get dangerous => predictions
      .where((p) => p.wrongAnnouncement && p.sample.truth!.partner == p.predicted)
      .length;
  int get rejectTotal => _of(EvalSet.bad).length + _of(EvalSet.negative).length + _of(EvalSet.multiple).length;
  int get rejected => [
        ..._of(EvalSet.bad),
        ..._of(EvalSet.negative),
        ..._of(EvalSet.multiple),
      ].where((p) => !p.accepted && p.outcome != 'hata').length;
  int get errors => predictions.where((p) => p.outcome == 'hata').length;

  /// İyi sette hiç kutu çıkmadıysa büyük olasılıkla model yüklenmemiştir.
  bool get looksLikeModelMissing =>
      goodTotal >= 5 && _of(EvalSet.good).every((p) => p.boxCount == 0);

  static int _pct(int a, int b) => b == 0 ? 0 : (a * 100 / b).round();

  String get spoken {
    if (predictions.isEmpty) return 'Ölçülecek fotoğraf bulunamadı.';
    if (looksLikeModelMissing) {
      return 'Hiçbir fotoğrafta para kutusu çıkmadı. Para modeli yüklenmemiş olabilir.';
    }
    final parts = <String>[
      if (goodTotal > 0) 'Net banknotlarda $goodTotal fotoğrafta $goodCorrect doğru, yüzde ${_pct(goodCorrect, goodTotal)}.',
      'Yanlış tutar: $wrongAnnouncements.',
      if (dangerous > 0) 'Bunların $dangerous tanesi tehlikeli karışma.',
      if (rejectTotal > 0) 'Reddedilmesi gerekenlerin yüzde ${_pct(rejected, rejectTotal)} kadarı reddedildi.',
      if (errors > 0) '$errors fotoğrafta hata oluştu.',
    ];
    return parts.join(' ');
  }
}

/// Telefondaki etiketli fotoğrafları gerçek para hattından geçirir.
class MoneyEvalRunner {
  MoneyEvalRunner({
    required this.detector,
    this.decider = const BanknoteDecider(),
    this.maxSide = 1280,
    Future<Uint8List> Function(Uint8List bytes, int maxSide)? prepare,
    DateTime Function()? clock,
  })  : _prepare = prepare ?? prepareInBackground,
        _clock = clock ?? DateTime.now;

  final BanknoteDetector detector;
  final BanknoteDecider decider;
  final int maxSide;
  final Future<Uint8List> Function(Uint8List bytes, int maxSide) _prepare;
  final DateTime Function() _clock;

  static const Set<String> imageExtensions = {'.jpg', '.jpeg', '.png'};

  /// Kök klasörü tarar; kurala uymayanları [skipped]'a yazar.
  static Future<List<EvalSample>> scan(Directory root, {List<String>? skipped}) async {
    if (!await root.exists()) return <EvalSample>[];
    final samples = <EvalSample>[];
    final rootPath = root.absolute.path;
    await for (final e in root.list(recursive: true, followLinks: false)) {
      if (e is! File) continue;
      final lower = e.path.toLowerCase();
      if (!imageExtensions.any(lower.endsWith)) continue;
      final rel = e.absolute.path.substring(rootPath.length);
      final s = EvalSample.fromRelativePath(e.path, rel);
      if (s == null) {
        skipped?.add(rel);
      } else {
        samples.add(s);
      }
    }
    samples.sort((a, b) => a.relativePath.compareTo(b.relativePath));
    return samples;
  }

  Future<List<EvalPrediction>> run(
    List<EvalSample> samples, {
    void Function(int done, int total)? onProgress,
    bool Function()? cancelled,
  }) async {
    final out = <EvalPrediction>[];
    for (final s in samples) {
      if (cancelled?.call() ?? false) break;
      out.add(await evaluate(s));
      onProgress?.call(out.length, samples.length);
    }
    return out;
  }

  Future<EvalPrediction> evaluate(EvalSample s) async {
    try {
      final bytes = await _prepare(await File(s.path).readAsBytes(), maxSide);
      final t0 = _clock();
      final detections = await detector.detectJpeg(bytes);
      final latency = _clock().difference(t0).inMilliseconds;
      final d = decider.decide(detections);
      return EvalPrediction(
        sample: s,
        outcome: d.outcome.code,
        predicted: d.best?.denomination,
        confidence: d.best?.confidence,
        boxCount: d.candidates.length,
        rawLabels: [for (final c in d.candidates) '${c.denomination.label}:${c.confidence.toStringAsFixed(2)}'].join(';'),
        latencyMs: latency,
      );
    } catch (e) {
      return EvalPrediction(sample: s, outcome: 'hata', latencyMs: 0, error: '$e');
    }
  }

  static String toCsv(List<EvalPrediction> predictions) {
    final b = StringBuffer('\uFEFF')..writeln(EvalPrediction.csvHeader.join(','));
    for (final p in predictions) {
      b.writeln(p.toCsvRow().join(','));
    }
    return b.toString();
  }

  /// EXIF yönünü uygular, küçültür ve JPEG'e çevirir (telefon kamerası
  /// fotoğrafları çoğu zaman yan kayıtlıdır; Kotlin tarafı EXIF okumaz).
  static Future<Uint8List> prepareInBackground(Uint8List bytes, int maxSide) =>
      Isolate.run(() => prepareImage(bytes, maxSide));

  static Uint8List prepareImage(Uint8List bytes, int maxSide) {
    final decoded = img.decodeImage(bytes);
    if (decoded == null) throw const FormatException('Fotoğraf çözülemedi');
    var image = img.bakeOrientation(decoded);
    final longest = image.width > image.height ? image.width : image.height;
    if (longest > maxSide) {
      image = image.width >= image.height
          ? img.copyResize(image, width: maxSide, interpolation: img.Interpolation.average)
          : img.copyResize(image, height: maxSide, interpolation: img.Interpolation.average);
    }
    return img.encodeJpg(image, quality: 92);
  }
}
