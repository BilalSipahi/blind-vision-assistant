import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Denenen ambalajın tipi (deneme sayfasında seçilir).
enum PackagingType {
  carton('karton', 'Karton'),
  glossyBag('parlak_poset', 'Parlak poşet'),
  tin('teneke', 'Teneke'),
  glassBottle('cam_sise', 'Cam şişe'),
  cylinder('silindirik', 'Silindirik'),
  noBarcode('barkodsuz', 'Barkodsuz');

  const PackagingType(this.logName, this.title);
  final String logName;
  final String title;

  static PackagingType fromLog(String? name) =>
      PackagingType.values.firstWhere((t) => t.logName == name, orElse: () => PackagingType.carton);
}

/// Okunan bir bilginin sonucu. Uygulama kendi cevabının doğru olup olmadığını
/// bilemez; [unmarked] deneyen kişi doğru/yanlış diyene kadar kalır.
enum ReadingVerdict {
  notAsked('yok'),
  unmarked('isaretlenmedi'),
  correct('dogru'),
  safeRefusal('guvenli_red'),
  wrong('yanlis');

  const ReadingVerdict(this.logName);
  final String logName;

  static ReadingVerdict fromLog(String? name) =>
      ReadingVerdict.values.firstWhere((v) => v.logName == name, orElse: () => ReadingVerdict.notAsked);
}

/// Doğruluğu ayrı ayrı işaretlenen bilgiler.
enum TrialField { expiry, allergen, price }

class MarketTrial {
  const MarketTrial({
    required this.sessionId,
    required this.no,
    required this.packaging,
    required this.at,
    this.query = '',
    this.layer,
    this.found = false,
    this.expiry = ReadingVerdict.notAsked,
    this.allergen = ReadingVerdict.notAsked,
    this.price = ReadingVerdict.notAsked,
    this.seconds,
    this.recovered,
    this.error,
  });

  factory MarketTrial.fromJson(Map<String, dynamic> j) => MarketTrial(
        sessionId: j['oturum_id'] as String? ?? '',
        no: (j['deneme_no'] as num?)?.toInt() ?? 0,
        query: j['barkod_veya_sorgu'] as String? ?? '',
        packaging: PackagingType.fromLog(j['ambalaj_tipi'] as String?),
        layer: j['tanima_katmani'] as String?,
        found: j['urun_bulundu_mu'] == 'E',
        expiry: ReadingVerdict.fromLog(j['skt_durumu'] as String?),
        allergen: ReadingVerdict.fromLog(j['alerjen_durumu'] as String?),
        price: ReadingVerdict.fromLog(j['fiyat_durumu'] as String?),
        seconds: (j['uc_tan_uca_sure_sn'] as num?)?.toDouble(),
        recovered: switch (j['kurtarma_calisti_mi']) { 'E' => true, 'H' => false, _ => null },
        error: j['hata_nedeni'] as String?,
        at: DateTime.tryParse(j['tarih'] as String? ?? '') ?? DateTime.fromMillisecondsSinceEpoch(0),
      );

  final String sessionId;
  final int no;
  final PackagingType packaging;
  final DateTime at;

  /// Barkod ya da barkodsuz üründe okunan ad / soru.
  final String query;

  /// `local_cache` · `open_food_facts` · `on_device_ocr` · `local_vlm`.
  final String? layer;
  final bool found;
  final ReadingVerdict expiry;
  final ReadingVerdict allergen;
  final ReadingVerdict price;

  /// Paket görüldükten ürün söylenene kadar geçen süre.
  final double? seconds;

  /// Yönlendirme gerekti mi, gerektiyse işe yaradı mı? Gerekmediyse `null`.
  final bool? recovered;
  final String? error;

  MarketTrial copyWith({
    String? query,
    String? layer,
    bool? found,
    ReadingVerdict? expiry,
    ReadingVerdict? allergen,
    ReadingVerdict? price,
    double? seconds,
    bool? recovered,
    String? error,
    bool clearError = false,
  }) =>
      MarketTrial(
        sessionId: sessionId,
        no: no,
        packaging: packaging,
        at: at,
        query: query ?? this.query,
        layer: layer ?? this.layer,
        found: found ?? this.found,
        expiry: expiry ?? this.expiry,
        allergen: allergen ?? this.allergen,
        price: price ?? this.price,
        seconds: seconds ?? this.seconds,
        recovered: recovered ?? this.recovered,
        error: clearError ? null : (error ?? this.error),
      );

  ReadingVerdict verdict(TrialField f) => switch (f) {
        TrialField.expiry => expiry,
        TrialField.allergen => allergen,
        TrialField.price => price,
      };

  MarketTrial withVerdict(TrialField f, ReadingVerdict v) => switch (f) {
        TrialField.expiry => copyWith(expiry: v),
        TrialField.allergen => copyWith(allergen: v),
        TrialField.price => copyWith(price: v),
      };

  static const List<String> csvHeader = <String>[
    'oturum_id',
    'deneme_no',
    'barkod_veya_sorgu',
    'ambalaj_tipi',
    'tanima_katmani',
    'urun_bulundu_mu',
    'skt_durumu',
    'alerjen_durumu',
    'fiyat_durumu',
    'uc_tan_uca_sure_sn',
    'kurtarma_calisti_mi',
    'hata_nedeni',
    'tarih',
  ];

  Map<String, dynamic> toJson() => <String, dynamic>{
        'oturum_id': sessionId,
        'deneme_no': no,
        'barkod_veya_sorgu': query,
        'ambalaj_tipi': packaging.logName,
        'tanima_katmani': layer,
        'urun_bulundu_mu': found ? 'E' : 'H',
        'skt_durumu': expiry.logName,
        'alerjen_durumu': allergen.logName,
        'fiyat_durumu': price.logName,
        'uc_tan_uca_sure_sn': seconds == null ? null : double.parse(seconds!.toStringAsFixed(1)),
        'kurtarma_calisti_mi': recovered == null ? null : (recovered! ? 'E' : 'H'),
        'hata_nedeni': error,
        'tarih': at.toIso8601String(),
      };

  List<String> toCsvRow() {
    final j = toJson();
    return <String>[for (final c in csvHeader) _cell(j[c])];
  }

  static String _cell(Object? v) {
    if (v == null) return '';
    final s = '$v';
    return s.contains(RegExp(r'[",\n\r;]')) ? '"${s.replaceAll('"', '""')}"' : s;
  }
}

/// Bir grubun (ambalaj tipi ya da katman) sonucu.
class MarketGroupStats {
  MarketGroupStats(Iterable<MarketTrial> trials) : this._(trials.toList());

  MarketGroupStats._(List<MarketTrial> t)
      : total = t.length,
        found = t.where((r) => r.found).length,
        averageSeconds = _avg(<double>[for (final r in t) if (r.found) ?r.seconds]),
        correct = _count(t, ReadingVerdict.correct),
        wrong = _count(t, ReadingVerdict.wrong),
        refused = _count(t, ReadingVerdict.safeRefusal),
        unmarked = _count(t, ReadingVerdict.unmarked);

  final int total;
  final int found;
  final double? averageSeconds;

  /// SKT, alerjen ve fiyat okumalarının toplamı.
  final int correct;
  final int wrong;
  final int refused;
  final int unmarked;

  int get foundPercent => total == 0 ? 0 : (found * 100 / total).round();

  /// Sorulan bilgilerin yüzde kaçında uydurmak yerine "okuyamadım" dendi?
  int? get refusalPercent {
    final asked = correct + wrong + refused + unmarked;
    return asked == 0 ? null : (refused * 100 / asked).round();
  }

  static int _count(List<MarketTrial> t, ReadingVerdict v) =>
      t.fold(0, (a, r) => a + TrialField.values.where((f) => r.verdict(f) == v).length);

  static double? _avg(List<double> v) => v.isEmpty ? null : v.reduce((a, b) => a + b) / v.length;

  String get line {
    final s = averageSeconds;
    final r = refusalPercent;
    return '$total denemede $found ürün, yüzde $foundPercent'
        '${s == null ? '' : ', ortalama ${s.toStringAsFixed(1).replaceAll('.', ',')} saniye'}'
        '${r == null ? '' : ', güvenli ret yüzde $r'}'
        '${wrong == 0 ? '' : ', $wrong yanlış okuma'}'
        '${unmarked == 0 ? '' : ', $unmarked okuma işaretlenmedi'}';
  }
}

/// Ambalaj tipine ve tanıma katmanına göre rapor. Deneme sayısı sınırı yoktur.
class MarketTrialReport {
  MarketTrialReport(List<MarketTrial> trials)
      : overall = MarketGroupStats(trials),
        byPackaging = <String, MarketGroupStats>{
          for (final t in PackagingType.values)
            if (trials.any((r) => r.packaging == t)) t.title: MarketGroupStats(trials.where((r) => r.packaging == t)),
        },
        byLayer = <String, MarketGroupStats>{
          for (final e in layerNames.entries)
            if (trials.any((r) => r.layer == e.key)) e.value: MarketGroupStats(trials.where((r) => r.layer == e.key)),
        };

  static const Map<String, String> layerNames = <String, String>{
    'local_cache': 'Telefondaki kayıt',
    'open_food_facts': 'Açık ürün veritabanı',
    'on_device_ocr': 'Ambalaj yazısı',
    'local_vlm': 'Yerel akıllı tarama',
  };

  final MarketGroupStats overall;
  final Map<String, MarketGroupStats> byPackaging;
  final Map<String, MarketGroupStats> byLayer;

  String get spoken => overall.total == 0
      ? 'Henüz kayıtlı market denemesi yok.'
      : <String>[
          '${overall.line}.',
          for (final e in byPackaging.entries) '${e.key}: ${e.value.line}.',
          for (final e in byLayer.entries) '${e.key}: ${e.value.line}.',
        ].join(' ');
}

/// Denemeleri `market_denemeleri.json` ve `.csv` olarak belge klasöründe tutar.
class MarketTrialStore {
  MarketTrialStore({Future<Directory> Function()? directory})
      : _directory = directory ?? getApplicationDocumentsDirectory;

  static const String baseName = 'market_denemeleri';
  final Future<Directory> Function() _directory;

  Future<File> _file(String ext) async => File('${(await _directory()).path}${Platform.pathSeparator}$baseName.$ext');

  Future<String> get csvPath async => (await _file('csv')).path;
  Future<String> get jsonPath async => (await _file('json')).path;

  Future<List<MarketTrial>> load() async {
    try {
      final f = await _file('json');
      if (!await f.exists()) return <MarketTrial>[];
      final decoded = jsonDecode(await f.readAsString());
      return decoded is! List
          ? <MarketTrial>[]
          : <MarketTrial>[for (final e in decoded) if (e is Map<String, dynamic>) MarketTrial.fromJson(e)];
    } catch (_) {
      return <MarketTrial>[];
    }
  }

  Future<void> save(List<MarketTrial> trials) async {
    final json = await _file('json');
    await json.parent.create(recursive: true);
    await json.writeAsString(const JsonEncoder.withIndent('  ').convert(<Object>[for (final t in trials) t.toJson()]));
    await (await _file('csv')).writeAsString(toCsv(trials));
  }

  /// Excel'in Türkçe karakterleri doğru açması için UTF-8 BOM ile.
  static String toCsv(List<MarketTrial> trials) {
    final b = StringBuffer('\uFEFF')..writeln(MarketTrial.csvHeader.join(','));
    for (final t in trials) {
      b.writeln(t.toCsvRow().join(','));
    }
    return b.toString();
  }
}
