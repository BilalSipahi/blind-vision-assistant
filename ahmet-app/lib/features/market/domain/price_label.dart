import 'dart:math' as math;

import '../../../core/text/turkish_text.dart';
import 'packaging_text.dart';

/// Türk lirası tutarı, kuruş olarak (kayan nokta hatası olmasın).
class Money {
  const Money(this.kurus);
  final int kurus;

  String get spoken {
    final lira = kurus ~/ 100, k = kurus % 100;
    if (k == 0) return '$lira lira';
    return lira == 0 ? '$k kuruş' : '$lira lira $k kuruş';
  }

  @override
  bool operator ==(Object other) => other is Money && other.kurus == kurus;
  @override
  int get hashCode => kurus.hashCode;
  @override
  String toString() => spoken;
}

/// "49,90 TL/kg".
class UnitPrice {
  const UnitPrice(this.price, this.unit);
  final Money price;

  /// `kilogram`, `litre`, `adet`, `metre`, `100 gram`.
  final String unit;
  String get spoken => '$unit fiyatı ${price.spoken}';

  @override
  bool operator ==(Object other) => other is UnitPrice && other.price == price && other.unit == unit;
  @override
  int get hashCode => Object.hash(price, unit);
}

enum PriceLabelProblem {
  /// Etikette fiyat okunamadı.
  noPrice,

  /// Birbirine yakın birden çok etiket ya da fiyat var.
  ambiguous,

  /// Fiyat ile birim fiyat birbirini tutmuyor (komşu etiketle karışmış olabilir).
  mismatch,
}

class PriceLabel {
  const PriceLabel({this.name, this.price, this.otherPrice, this.unitPrice, this.problem});

  final String? name;
  final Money? price;

  /// Aynı etikette daha küçük yazılmış ikinci fiyat (eski ya da kartlı fiyat).
  final Money? otherPrice;
  final UnitPrice? unitPrice;
  final PriceLabelProblem? problem;

  bool get isClear => problem == null && price != null;
}

/// Raf etiketini satır konumlarına ve yazı boyuna göre çözer.
class PriceLabelParser {
  const PriceLabelParser._();

  static final RegExp _price = RegExp(
    r'(?<![\d.,/\-])(?<lira>\d{1,3}(?:\.\d{3})+|\d{1,5})(?:\s?[.,]\s?(?<kurus>\d{2})|\s(?<kurus2>\d{2})(?=\s?(?:tl|₺)))?(?![\d/\-]|[.,]\d)\s*(?<cur>tl|₺|try\b|lira)?',
  );
  static final RegExp _unit = RegExp(
    r'(?:tl|₺)?\s*/\s*(?<u>kg|kilo\w*|100 ?gr?|gr?|lt|l|litre|ml|adet|ad|metre|mt|m)\b|(?<w>\b(?:kg|kilo|kilogram|litre|lt|adet|metre)\b)\s*(?:birim\s*)?fiyat',
  );
  static final RegExp _measure = RegExp(r'^\s*(?:kg|gr?|gram|ml|cl|lt?|litre|adet|li|lu|cm|mm|m|%|w)\b');
  static final RegExp _notPrice = RegExp(r'tarih|barkod|stok|\bkod|\btel\b|kdv|%');
  static final RegExp _notName = RegExp(
    r'fiyat|birim|tarih|mensei|uretim yeri|uretici|kdv|barkod|\bkod|\btl\b|indirim|kampanya|kart\w*|turkiye$|^adet$|^kg$',
  );

  static String _fold(String s) => turkishLowerCase(s)
      .replaceAll('ç', 'c')
      .replaceAll('ğ', 'g')
      .replaceAll('ı', 'i')
      .replaceAll('ö', 'o')
      .replaceAll('ş', 's')
      .replaceAll('ü', 'u');

  static PriceLabel parse(PackagingText text) {
    final prices = <_PriceToken>[];
    UnitPrice? unitPrice;
    var unitPrices = <UnitPrice>{};
    final lines = text.lines;

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final folded = _fold(line.text);
      if (_notPrice.hasMatch(folded)) continue;
      final unit = _unit.firstMatch(folded);
      for (final m in _price.allMatches(folded)) {
        final lira = int.tryParse(m.namedGroup('lira')!.replaceAll('.', ''));
        if (lira == null) continue;
        final kurusText = m.namedGroup('kurus') ?? m.namedGroup('kurus2');
        final rest = folded.substring(m.end);
        final hasCurrency = m.namedGroup('cur') != null;
        if (!hasCurrency && _measure.hasMatch(rest)) continue; // "1,50 l", "500 g"
        var kurus = kurusText == null ? null : int.parse(kurusText);
        var currency = hasCurrency;
        if (kurus == null) {
          // Kuruş üstte küçük yazılır ve ayrı satır gibi okunur: "24" + "95".
          final small = unit == null ? _superscript(lines, i) : null;
          if (small != null) {
            kurus = small.$1;
            currency = currency || small.$2;
          } else if (!currency) {
            continue; // para birimi de kuruş da yok: fiyat olduğu belli değil
          }
        }
        final money = Money(lira * 100 + (kurus ?? 0));
        if (money.kurus <= 0) continue;
        if (unit != null) {
          final u = UnitPrice(money, _unitName(unit.namedGroup('u') ?? unit.namedGroup('w')!));
          unitPrices = <UnitPrice>{...unitPrices, u};
          unitPrice ??= u;
          break;
        }
        prices.add(_PriceToken(money, line, hasCurrency: currency));
      }
    }

    final name = _name(lines, prices);
    if (prices.isEmpty) {
      return PriceLabel(name: name, unitPrice: unitPrice, problem: PriceLabelProblem.noPrice);
    }
    prices.sort((a, b) => b.line.height.compareTo(a.line.height));
    final main = prices.first;
    Money? other;
    for (final p in prices.skip(1)) {
      if (p.money == main.money) continue;
      // Neredeyse aynı boyda ikinci fiyat: hangi ürünün olduğu belli değil.
      if (main.line.height <= 0 || p.line.height > main.line.height * 0.75) {
        return PriceLabel(name: name, problem: PriceLabelProblem.ambiguous);
      }
      other ??= p.money;
    }
    if (unitPrices.length > 1) return PriceLabel(name: name, problem: PriceLabelProblem.ambiguous);
    // Para birimi yazmıyor ve kuruş da yoksa zaten elendi; yine de tek başına
    // ondalıklı sayı ancak etikette başka fiyat izi varsa fiyat sayılır.
    if (!main.hasCurrency && unitPrice == null && !lines.any((l) => RegExp(r'\btl\b|₺|fiyat').hasMatch(_fold(l.text)))) {
      return PriceLabel(name: name, problem: PriceLabelProblem.noPrice);
    }
    if (unitPrice != null && !_agrees(main.money, unitPrice, lines)) {
      return PriceLabel(name: name, problem: PriceLabelProblem.mismatch);
    }
    return PriceLabel(name: name, price: main.money, otherPrice: other, unitPrice: unitPrice);
  }

  /// Büyük sayının sağ üstündeki iki haneli küçük sayı.
  static (int, bool)? _superscript(List<PackagingLine> lines, int index) {
    final big = lines[index];
    if (big.height <= 0) return null;
    for (var j = 0; j < lines.length; j++) {
      if (j == index) continue;
      final small = lines[j];
      final m = RegExp(r'^[.,]?\s?(\d{2})\s*(tl|₺)?$').firstMatch(_fold(small.text).trim());
      if (m == null) continue;
      final ratio = small.height / big.height;
      final gap = small.left - big.right;
      if (ratio < 0.25 || ratio > 0.8 || gap < -big.height * 0.3 || gap > big.height * 0.6) continue;
      if (small.centerY < big.top - big.height * 0.2 || small.centerY > big.bottom) continue;
      return (int.parse(m[1]!), m[2] != null);
    }
    return null;
  }

  static String _unitName(String raw) {
    if (raw.startsWith('100')) return '100 gram';
    if (raw.startsWith('k')) return 'kilogram';
    if (raw == 'ml') return 'mililitre';
    if (raw.startsWith('l')) return 'litre';
    if (raw.startsWith('ad')) return 'adet';
    if (raw.startsWith('m')) return 'metre';
    return 'gram';
  }

  static final RegExp _amount = RegExp(r'(?<![\d.,])(\d{1,4}(?:[.,]\d{1,2})?)\s?(kg|gr?|gram|ml|cl|lt?|litre)\b');

  /// Etiketteki miktar biliniyorsa fiyat ÷ miktar birim fiyatı vermelidir.
  static bool _agrees(Money price, UnitPrice unit, List<PackagingLine> lines) {
    final factor = switch (unit.unit) { 'kilogram' || 'litre' => 1.0, '100 gram' => 0.1, _ => null };
    if (factor == null) return true;
    double? amount; // kilogram / litre
    for (final l in lines) {
      final folded = _fold(l.text);
      if (_unit.hasMatch(folded)) continue;
      final m = _amount.firstMatch(folded);
      if (m == null) continue;
      final v = double.parse(m[1]!.replaceAll(',', '.'));
      final a = switch (m[2]!) { 'kg' || 'l' || 'lt' || 'litre' => v, 'cl' => v / 100, _ => v / 1000 };
      if (amount != null && (a - amount).abs() > 1e-6) return true; // birden çok miktar: denetlenemez
      amount = a;
    }
    if (amount == null || amount <= 0) return true;
    final expected = price.kurus / amount * factor;
    return (expected - unit.price.kurus).abs() <= math.max(expected * 0.05, 2);
  }

  static String? _name(List<PackagingLine> lines, List<_PriceToken> prices) {
    final names = <PackagingLine>[
      for (final l in lines)
        if (RegExp(r'[a-z]').allMatches(_fold(l.text)).length >= 4 && !_notName.hasMatch(_fold(l.text))) l,
    ];
    if (names.isEmpty) return null;
    final tallest = names.map((l) => l.height).reduce(math.max);
    final picked = names.where((l) => l.height >= tallest * 0.6).take(2).map((l) => l.text.trim());
    return picked.join(' ');
  }
}

class _PriceToken {
  const _PriceToken(this.money, this.line, {required this.hasCurrency});
  final Money money;
  final PackagingLine line;
  final bool hasCurrency;
}
