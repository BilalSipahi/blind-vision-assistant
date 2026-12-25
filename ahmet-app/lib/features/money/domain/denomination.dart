import '../../../core/models/detection_result.dart';

/// Kâğıt para mı madeni para mı?
enum MoneyKind { banknote, coin }

/// Para modelinin (`labels_tr_currency.txt`) 12 sınıfı, aynı sırayla.
/// Yeni bir sınıf (ör. yeni basım madeni para) eklenecekse buraya ve etiket
/// dosyasına aynı adla eklenir; geri kalan akış değişmez.
enum Denomination {
  coin5kr('coin_5', MoneyKind.coin, 5, '5 kuruş'),
  coin10kr('coin_10', MoneyKind.coin, 10, '10 kuruş'),
  coin25kr('coin_25', MoneyKind.coin, 25, '25 kuruş'),
  coin50kr('coin_50', MoneyKind.coin, 50, '50 kuruş'),
  coin1tl('coin_100', MoneyKind.coin, 100, '1 lira madeni para'),
  coin5tl('coin_500', MoneyKind.coin, 500, '5 lira madeni para'),
  tl5('banknote_5', MoneyKind.banknote, 500, '5 lira'),
  tl10('banknote_10', MoneyKind.banknote, 1000, '10 lira'),
  tl20('banknote_20', MoneyKind.banknote, 2000, '20 lira'),
  tl50('banknote_50', MoneyKind.banknote, 5000, '50 lira'),
  tl100('banknote_100', MoneyKind.banknote, 10000, '100 lira'),
  tl200('banknote_200', MoneyKind.banknote, 20000, '200 lira');

  const Denomination(this.label, this.kind, this.valueKurus, this.spoken);

  /// Modelin etiketi.
  final String label;
  final MoneyKind kind;
  final int valueKurus;

  /// Sesli okunuş ("50 lira").
  final String spoken;

  bool get isBanknote => kind == MoneyKind.banknote;

  /// Ölçüm dosyalarındaki kısa kod: banknotta lira değeri ("5" … "200"),
  /// madeni parada model etiketi.
  String get code => isBanknote ? '${valueKurus ~/ 100}' : label;

  static const List<Denomination> banknotes = <Denomination>[tl5, tl10, tl20, tl50, tl100, tl200];

  /// Birbirine karışması en tehlikeli çiftler: aynı rakam, 10 kat değer farkı.
  static const Map<Denomination, Denomination> dangerousPartner = <Denomination, Denomination>{
    tl5: tl50,
    tl50: tl5,
    tl10: tl100,
    tl100: tl10,
    tl20: tl200,
    tl200: tl20,
  };

  Denomination? get partner => dangerousPartner[this];

  static Denomination? fromLabel(String raw) {
    var l = raw.trim().toLowerCase();
    // Eski banknot modelinin etiketleri: "banknote_50lira".
    if (l.startsWith('banknote_') && l.endsWith('lira')) {
      l = l.substring(0, l.length - 4);
    }
    for (final d in values) {
      if (d.label == l) return d;
    }
    return null;
  }

  /// Klasör veya CSV kodundan: "5", "005", "5tl", "50_tl", "banknote_50".
  static Denomination? fromCode(String raw) {
    final c = raw.trim().toLowerCase();
    final byLabel = fromLabel(c);
    if (byLabel != null) return byLabel;
    final m = RegExp(r'^0*(\d+)\s*_?(tl|lira)?$').firstMatch(c);
    if (m == null) return null;
    final lira = int.parse(m.group(1)!);
    for (final d in banknotes) {
      if (d.valueKurus == lira * 100) return d;
    }
    return null;
  }
}

/// Henüz kabul ölçütüne girmeyen özellikler için anahtarlar.
class MoneyFeatureFlags {
  const MoneyFeatureFlags({this.coinsEnabled = false});

  /// Madeni paralar modelde duruyor; kapalıyken okunmaz ve ölçüme sayılmaz.
  final bool coinsEnabled;

  static const MoneyFeatureFlags defaults = MoneyFeatureFlags();

  bool allows(Denomination d) => d.isBanknote || coinsEnabled;
}

/// Modelden gelen, tanınan bir para adayı.
class MoneyCandidate {
  const MoneyCandidate(this.denomination, this.detection);
  final Denomination denomination;
  final DetectionResult detection;
  double get confidence => detection.confidence;
}
