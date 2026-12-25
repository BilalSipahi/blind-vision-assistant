/// Kullanıcı testindeki görevler; adlar `docs/kullanici-testi/4-gorevler.md`
/// içindeki gözlem kâğıdıyla aynıdır. G0A (uygulamayı açma) burada yoktur:
/// uygulama kapalıyken başlar, yalnızca kronometreyle ölçülür.
enum StudyTask {
  g0b('G0B', 'Market moduna geçme'),
  g0c('G0C', 'Kayıp Eşya moduna dönme'),
  g1a('G1A', 'Şişeyi bulma'),
  g1b('G1B', 'Çantayı bulma'),
  g1c('G1C', 'Bardağı bulma, kalabalık sesli'),
  g2a('G2A', 'Banknotları tek tek tanıma'),
  g2b('G2B', 'Paraları sayma'),
  g2c('G2C', 'Para üstünü denetleme'),
  g2d('G2D', 'Gizli modda para tanıma'),
  g3a('G3A', 'Karton kutulu ürün'),
  g3b('G3B', 'Parlak poşetli ürün'),
  g3c('G3C', 'Teneke ya da kavanoz, kalabalık sesli');

  const StudyTask(this.id, this.title);
  final String id;
  final String title;

  static StudyTask? fromId(Object? id) => values.where((t) => t.id == id).firstOrNull;
}

enum StudyOutcome {
  independent(2, 'Yardımsız tamamladı'),
  assisted(1, 'Yardımla tamamladı'),
  notCompleted(0, 'Tamamlanamadı');

  const StudyOutcome(this.score, this.title);
  final int score;
  final String title;
}

/// Bir görevin anonim kaydı.
///
/// Ad, tarih, saat, konuşulan söz, ses ve görüntü tutulmaz. Zamanlar oturum
/// başından beri geçen saniyedir: gerçek saat, imzalı onam formunun tarihiyle
/// eşleşip kodun kime ait olduğunu ele verirdi.
class StudyRecord {
  const StudyRecord({
    required this.participant,
    required this.order,
    required this.task,
    required this.start,
    required this.end,
    required this.outcome,
    this.helpCount = 0,
    this.retries = 0,
    this.modeChanges = 0,
    this.commands = 0,
    this.notHeard = 0,
    this.meanLatencyMs,
    this.criticalErrors = 0,
    this.safeRefusals = 0,
  });

  final String participant;

  /// Katılımcının kaçıncı görevi (sıra herkeste farklıdır).
  final int order;
  final StudyTask task;
  final double start;
  final double end;
  final StudyOutcome outcome;
  final int helpCount;

  /// Görev içinde aynı komutun yinelenmesi.
  final int retries;
  final int modeChanges;
  final int commands;

  /// Uygulamanın hiç duymadığı ya da çözemediği dinlemeler.
  final int notHeard;

  /// Komutun anlaşılmasından cevabın başlamasına kadar geçen ortalama süre.
  final int? meanLatencyMs;
  final int criticalErrors;
  final int safeRefusals;

  double get seconds => end - start;

  static const List<String> header = <String>[
    'katilimci_kodu', 'sira', 'task_id', 'baslangic_ts', 'bitis_ts', 'sure_sn', 'basari_durumu', //
    'yardim_sayisi', 'yeniden_deneme', 'mod_gecisleri', 'komut_sayisi', 'duyulmayan_komut', //
    'ortalama_gecikme_ms', 'kritik_hata', 'guvenli_ret',
  ];

  Map<String, Object?> toJson() => <String, Object?>{
        'katilimci_kodu': participant,
        'sira': order,
        'task_id': task.id,
        'baslangic_ts': _round(start),
        'bitis_ts': _round(end),
        'sure_sn': _round(seconds),
        'basari_durumu': outcome.score,
        'yardim_sayisi': helpCount,
        'yeniden_deneme': retries,
        'mod_gecisleri': modeChanges,
        'komut_sayisi': commands,
        'duyulmayan_komut': notHeard,
        'ortalama_gecikme_ms': meanLatencyMs,
        'kritik_hata': criticalErrors,
        'guvenli_ret': safeRefusals,
      };

  static double _round(double s) => (s * 10).round() / 10;

  static StudyRecord? fromJson(Map<String, Object?> j) {
    final task = StudyTask.fromId(j['task_id']);
    final outcome = StudyOutcome.values.where((o) => o.score == j['basari_durumu']).firstOrNull;
    final participant = j['katilimci_kodu'], start = j['baslangic_ts'], end = j['bitis_ts'];
    if (task == null || outcome == null || participant is! String || start is! num || end is! num) return null;
    int count(String key) => (j[key] as num?)?.toInt() ?? 0;
    return StudyRecord(
      participant: participant,
      order: count('sira'),
      task: task,
      start: start.toDouble(),
      end: end.toDouble(),
      outcome: outcome,
      helpCount: count('yardim_sayisi'),
      retries: count('yeniden_deneme'),
      modeChanges: count('mod_gecisleri'),
      commands: count('komut_sayisi'),
      notHeard: count('duyulmayan_komut'),
      meanLatencyMs: (j['ortalama_gecikme_ms'] as num?)?.toInt(),
      criticalErrors: count('kritik_hata'),
      safeRefusals: count('guvenli_ret'),
    );
  }

  static String toCsv(List<StudyRecord> records) => <String>[
        '\uFEFF${header.join(',')}',
        for (final r in records)
          (() {
            final json = r.toJson();
            return header.map((h) => json[h]?.toString() ?? '').join(',');
          })(),
      ].join('\n');
}
