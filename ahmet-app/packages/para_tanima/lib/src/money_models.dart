import 'dart:ui' show Rect;

/// Tanınan tek bir para.
class MoneyItem {
  const MoneyItem({
    required this.code,
    required this.isCoin,
    required this.box,
    required this.confidence,
  });

  /// `5kr, 10kr, 25kr, 50kr, 1TL, 5TL` (madeni) ya da `5TL … 200TL` (banknot).
  final String code;
  final bool isCoin;

  /// Dik görüntüdeki yeri; 0..1 aralığında.
  final Rect box;
  final double confidence;

  /// Kuruş cinsinden değer (ondalık hatası olmasın diye tam sayı).
  int get kurus {
    final n = int.parse(code.replaceAll(RegExp('[^0-9]'), ''));
    return code.endsWith('kr') ? n : n * 100;
  }

  /// 5 TL'nin hem madeni parası hem banknotu var; sayımda karışmasın.
  String get key => isCoin ? 'm$code' : 'b$code';
}

/// Tek karenin sonucu.
class MoneyResult {
  const MoneyResult({
    required this.items,
    required this.brightness,
    required this.sharpness,
    required this.elapsed,
    this.stages = const <String, int>{},
    this.stacked = false,
    this.unexplained = false,
  });

  /// Büyük değerden küçüğe sıralıdır.
  final List<MoneyItem> items;

  /// Ortalama parlaklık, 0-255.
  final double brightness;

  /// Kenar keskinliği; düşükse görüntü bulanıktır.
  final double sharpness;
  final Duration elapsed;

  /// Aşama süreleri (ms), yalnız ölçüm için.
  final Map<String, int> stages;

  /// Tanınan paralar birbirinin üstünde duruyor; altta tamamen örtülen para görünmez.
  final bool stacked;

  /// Banknotların yanında tanınmamış bir parça var; toplam eksik olabilir.
  final bool unexplained;

  bool get isEmpty => items.isEmpty;
  int get totalKurus => items.fold(0, (t, i) => t + i.kurus);
  double get totalTl => totalKurus / 100;

  Map<String, int> get counts {
    final c = <String, int>{};
    for (final i in items) {
      c[i.key] = (c[i.key] ?? 0) + 1;
    }
    return c;
  }

  /// Seslendirilecek cümle, ör. "Toplam 151 lira. 1 adet 100 lira, 1 adet 50 lira, 1 adet madeni 1 lira."
  String get sentence => items.isEmpty ? 'Para görünmüyor.' : 'Toplam ${moneyText(totalKurus)}. ${describe(counts)}.';
}

/// 15050 → "150 lira 50 kuruş"
String moneyText(int kurus) {
  final lira = kurus ~/ 100, kr = kurus % 100;
  if (lira == 0 && kr == 0) return '0 lira';
  return <String>[if (lira > 0) '$lira lira', if (kr > 0) '$kr kuruş'].join(' ');
}

int _kurusOfKey(String key) {
  final n = int.parse(key.replaceAll(RegExp('[^0-9]'), ''));
  return key.endsWith('kr') ? n : n * 100;
}

/// {"b100TL": 1, "m50kr": 2} → "1 adet 100 lira, 2 adet 50 kuruş"
String describe(Map<String, int> counts) {
  final e = counts.entries.where((x) => x.value > 0).toList()
    ..sort((a, b) {
      final d = _kurusOfKey(b.key).compareTo(_kurusOfKey(a.key));
      return d != 0 ? d : a.key.compareTo(b.key);
    });
  return e.map((x) {
    final coinLira = x.key.startsWith('m') && x.key.endsWith('TL');
    return '${x.value} adet ${coinLira ? 'madeni ' : ''}${moneyText(_kurusOfKey(x.key))}';
  }).join(', ');
}
