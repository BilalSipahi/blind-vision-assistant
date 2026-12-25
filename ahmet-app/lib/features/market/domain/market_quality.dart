/// Kareyi okunmaz yapan sorun.
enum MarketQualityIssue {
  dark('karanlik'),
  blurry('bulanik'),
  glare('parlama'),
  cropped('kadraj'),
  covered('kapali');

  const MarketQualityIssue(this.logName);
  final String logName;
}

/// Parlamanın dik görüntüdeki yeri (kullanıcıya "üst kısımda" diyebilmek için).
enum GlareZone { top, middle, bottom }

class MarketQualityReport {
  const MarketQualityReport({
    required this.meanLuma,
    required this.sharpness,
    required this.glareRatio,
    this.glareZone,
    this.issue,
  });

  final double meanLuma;
  final double sharpness;

  /// Patlamış (tamamen beyaz) bölgenin kareye oranı, 0–1.
  final double glareRatio;
  final GlareZone? glareZone;
  final MarketQualityIssue? issue;
}

/// Okunamayan bilgi için ne yapılacağını söyleyen cümleler. Hiçbiri tahmin
/// içermez: ne okunamadı, neden, şimdi ne yapmalı.
class RetakeGuidance {
  const RetakeGuidance._();

  static String _cause(MarketQualityReport? q) => switch (q?.issue) {
        MarketQualityIssue.glare => 'parlama nedeniyle net değil',
        MarketQualityIssue.dark => 'karanlık olduğu için okunmuyor',
        MarketQualityIssue.blurry => 'bulanık görünüyor',
        MarketQualityIssue.cropped => 'kadraja tam sığmıyor',
        MarketQualityIssue.covered => 'görünmüyor, kameranın önü kapalı olabilir',
        null => 'net okunamadı',
      };

  static String action(MarketQualityReport? q, {bool label = false}) => label
      ? switch (q?.issue) {
          MarketQualityIssue.glare => 'Telefonu hafifçe sağa veya sola eğin.',
          MarketQualityIssue.dark => 'Feneri aç deyin.',
          MarketQualityIssue.blurry => 'Telefonu etiketten bir karış uzakta sabit tutun.',
          MarketQualityIssue.cropped => 'Etiketten biraz uzaklaşın.',
          MarketQualityIssue.covered => 'Kameranın önünü açın.',
          null => 'Etikete biraz yaklaşıp telefonu düz tutun.',
        }
      : switch (q?.issue) {
          MarketQualityIssue.glare => switch (q!.glareZone) {
              GlareZone.top => 'Paketin üst kısmını hafifçe geriye eğin.',
              GlareZone.bottom => 'Paketin alt kısmını hafifçe geriye eğin.',
              _ => 'Paketi hafifçe sağa veya sola eğin.',
            },
          MarketQualityIssue.dark => 'Işığa yaklaşın ya da feneri aç deyin.',
          MarketQualityIssue.blurry => 'Paketi kameradan bir karış uzakta sabit tutun.',
          MarketQualityIssue.cropped => 'Paketi kameradan biraz uzaklaştırın.',
          MarketQualityIssue.covered => 'Kameranın önünü açın.',
          null => 'Paketi yavaşça çevirip kameraya düz tutun.',
        };

  /// "Son kullanma tarihi parlama nedeniyle net değil. Paketin üst kısmını …"
  static String of(String what, MarketQualityReport? q, {bool label = false}) =>
      '$what ${_cause(q)}. ${action(q, label: label)}';
}
