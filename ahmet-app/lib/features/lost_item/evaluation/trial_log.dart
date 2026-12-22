import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../domain/item_detector.dart';

/// Tek bir kayıp eşya denemesi. CSV sütunları [csvHeader] sırasıyladır.
class TrialRecord {
  const TrialRecord({
    required this.denemeNo,
    required this.hedefSorgu,
    required this.algilamaKatmani,
    required this.modelSinifIci,
    required this.ortamIsigi,
    required this.bulundu,
    required this.tarih,
    this.mesafeTahminiM,
    this.bulmaSuresiSn,
    this.yanlisAlarmSayisi = 0,
    this.gecikmeMs,
    this.hataNedeni,
  });

  factory TrialRecord.fromJson(Map<String, dynamic> j) => TrialRecord(
        denemeNo: (j['deneme_no'] as num).toInt(),
        hedefSorgu: j['hedef_sorgu'] as String? ?? '',
        algilamaKatmani: j['algilama_katmani'] as String? ?? 'yok',
        modelSinifIci: j['model_sinif_ici_mi'] == 'E',
        ortamIsigi: j['ortam_isigi'] as String? ?? 'bilinmiyor',
        mesafeTahminiM: (j['mesafe_tahmini_m'] as num?)?.toDouble(),
        bulundu: j['bulundu_mu'] == 'E',
        bulmaSuresiSn: (j['bulma_suresi_sn'] as num?)?.toDouble(),
        yanlisAlarmSayisi: (j['yanlis_alarm_sayisi'] as num?)?.toInt() ?? 0,
        gecikmeMs: (j['gecikme_ms'] as num?)?.toInt(),
        hataNedeni: j['hata_nedeni'] as String?,
        tarih: DateTime.tryParse(j['tarih'] as String? ?? '') ?? DateTime.fromMillisecondsSinceEpoch(0),
      );

  final int denemeNo;

  /// Kullanıcının söylediği cümle ("Mavi kupa nerede?").
  final String hedefSorgu;

  /// `on_device` · `on_device_color_filter` · `local_vlm` · `yok`.
  final String algilamaKatmani;
  final bool modelSinifIci;

  /// `karanlik` · `los` · `aydinlik` · `bilinmiyor`.
  final String ortamIsigi;
  final double? mesafeTahminiM;

  /// Test eden kişi düzeltebilir (yanlış eşya → `false`).
  final bool bulundu;
  final double? bulmaSuresiSn;
  final int yanlisAlarmSayisi;
  final int? gecikmeMs;

  /// `zaman_asimi` · `iptal` · `baglanti` · `karanlik` · `bulanik` · `kapali` ·
  /// `yanlis_esya` · `null`.
  final String? hataNedeni;
  final DateTime tarih;

  /// Başarı: eşya bulundu ve test eden kişi bunu yanlış saymadı.
  bool get success => bulundu;

  TrialRecord copyWith({bool? bulundu, int? yanlisAlarmSayisi, String? hataNedeni, bool clearHata = false}) =>
      TrialRecord(
        denemeNo: denemeNo,
        hedefSorgu: hedefSorgu,
        algilamaKatmani: algilamaKatmani,
        modelSinifIci: modelSinifIci,
        ortamIsigi: ortamIsigi,
        mesafeTahminiM: mesafeTahminiM,
        bulundu: bulundu ?? this.bulundu,
        bulmaSuresiSn: bulmaSuresiSn,
        yanlisAlarmSayisi: yanlisAlarmSayisi ?? this.yanlisAlarmSayisi,
        gecikmeMs: gecikmeMs,
        hataNedeni: clearHata ? null : (hataNedeni ?? this.hataNedeni),
        tarih: tarih,
      );

  static const List<String> csvHeader = <String>[
    'deneme_no',
    'hedef_sorgu',
    'algilama_katmani',
    'model_sinif_ici_mi',
    'ortam_isigi',
    'mesafe_tahmini_m',
    'bulundu_mu',
    'bulma_suresi_sn',
    'yanlis_alarm_sayisi',
    'gecikme_ms',
    'hata_nedeni',
    'tarih',
  ];

  Map<String, dynamic> toJson() => <String, dynamic>{
        'deneme_no': denemeNo,
        'hedef_sorgu': hedefSorgu,
        'algilama_katmani': algilamaKatmani,
        'model_sinif_ici_mi': modelSinifIci ? 'E' : 'H',
        'ortam_isigi': ortamIsigi,
        'mesafe_tahmini_m': mesafeTahminiM == null ? null : double.parse(mesafeTahminiM!.toStringAsFixed(2)),
        'bulundu_mu': bulundu ? 'E' : 'H',
        'bulma_suresi_sn': bulmaSuresiSn == null ? null : double.parse(bulmaSuresiSn!.toStringAsFixed(1)),
        'yanlis_alarm_sayisi': yanlisAlarmSayisi,
        'gecikme_ms': gecikmeMs,
        'hata_nedeni': hataNedeni,
        'tarih': tarih.toIso8601String(),
      };

  List<String> toCsvRow() {
    final j = toJson();
    return <String>[for (final c in csvHeader) _csvCell(j[c])];
  }

  static String _csvCell(Object? v) {
    if (v == null) return '';
    final s = '$v';
    if (s.contains(RegExp(r'[",\n\r;]'))) return '"${s.replaceAll('"', '""')}"';
    return s;
  }
}

/// Bir katmanın (ya da grubun) başarısı.
class SuccessRate {
  const SuccessRate(this.successes, this.total);
  final int successes;
  final int total;
  double get rate => total == 0 ? 0 : successes / total;
  int get percent => (rate * 100).round();
}

/// Genel ve katman bazlı başarı raporu.
class TrialSummary {
  TrialSummary(List<TrialRecord> records)
      : overall = _rate(records),
        byLayer = {
          for (final layer in DetectorLayer.values)
            layer.logName: _rate(records.where((r) => r.algilamaKatmani == layer.logName)),
        },
        inVocabulary = _rate(records.where((r) => r.modelSinifIci)),
        outOfVocabulary = _rate(records.where((r) => !r.modelSinifIci)),
        falseAlarms = records.fold(0, (a, r) => a + r.yanlisAlarmSayisi),
        averageFindSeconds = _avg([for (final r in records) if (r.success && r.bulmaSuresiSn != null) r.bulmaSuresiSn!]),
        averageLatencyMs = _avg([for (final r in records) if (r.gecikmeMs != null) r.gecikmeMs!.toDouble()]);

  /// Hedef: en az 10 denemede %80.
  static const double targetRate = 0.8;
  static const int minTrials = 10;

  final SuccessRate overall;
  final Map<String, SuccessRate> byLayer;
  final SuccessRate inVocabulary;
  final SuccessRate outOfVocabulary;
  final int falseAlarms;
  final double? averageFindSeconds;
  final double? averageLatencyMs;

  bool get meetsTarget => overall.total >= minTrials && overall.rate >= targetRate;

  static SuccessRate _rate(Iterable<TrialRecord> rs) {
    final list = rs.toList();
    return SuccessRate(list.where((r) => r.success).length, list.length);
  }

  static double? _avg(List<double> v) => v.isEmpty ? null : v.reduce((a, b) => a + b) / v.length;

  static const Map<String, String> layerNames = <String, String>{
    'on_device': 'Cihaz içi model',
    'on_device_color_filter': 'Renk süzgeçli cihaz içi model',
    'local_vlm': 'Yerel akıllı tarama',
  };

  /// Sesli / ekran özeti.
  String get spoken {
    if (overall.total == 0) return 'Henüz kayıtlı deneme yok.';
    final parts = <String>[
      '${overall.total} denemede ${overall.successes} başarı, yüzde ${overall.percent}.',
      for (final e in byLayer.entries)
        if (e.value.total > 0) '${layerNames[e.key]}: ${e.value.total} denemede ${e.value.successes}.',
      if (falseAlarms > 0) '$falseAlarms yanlış alarm.',
      if (overall.total < minTrials)
        'Hedef için en az $minTrials deneme gerekiyor.'
      else
        meetsTarget ? 'Yüzde 80 hedefi tuttu.' : 'Yüzde 80 hedefi tutmadı.',
    ];
    return parts.join(' ');
  }
}

/// Denemeleri `kayip_esya_denemeleri.json` ve `.csv` olarak uygulamanın
/// belge klasöründe tutar (her değişiklikte ikisi de yeniden yazılır).
class TrialLogStore {
  TrialLogStore({Future<Directory> Function()? directory})
      : _directory = directory ?? getApplicationDocumentsDirectory;

  static const String baseName = 'kayip_esya_denemeleri';
  final Future<Directory> Function() _directory;

  Future<File> _file(String ext) async => File('${(await _directory()).path}${Platform.pathSeparator}$baseName.$ext');

  Future<String> get jsonPath async => (await _file('json')).path;
  Future<String> get csvPath async => (await _file('csv')).path;

  Future<List<TrialRecord>> load() async {
    try {
      final f = await _file('json');
      if (!await f.exists()) return <TrialRecord>[];
      final decoded = jsonDecode(await f.readAsString());
      if (decoded is! List) return <TrialRecord>[];
      return [for (final e in decoded) if (e is Map<String, dynamic>) TrialRecord.fromJson(e)];
    } catch (_) {
      return <TrialRecord>[];
    }
  }

  Future<void> save(List<TrialRecord> records) async {
    final json = await _file('json');
    await json.parent.create(recursive: true);
    await json.writeAsString(const JsonEncoder.withIndent('  ').convert([for (final r in records) r.toJson()]));
    await (await _file('csv')).writeAsString(toCsv(records));
  }

  /// Excel'in Türkçe karakterleri doğru açması için UTF-8 BOM ile.
  static String toCsv(List<TrialRecord> records) {
    final b = StringBuffer('\uFEFF')..writeln(TrialRecord.csvHeader.join(','));
    for (final r in records) {
      b.writeln(r.toCsvRow().join(','));
    }
    return b.toString();
  }
}
