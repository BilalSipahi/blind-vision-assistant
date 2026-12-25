/// Doğrulanmış perakende barkodu (EAN-13, EAN-8, UPC-A, UPC-E, GTIN-14).
///
/// Kontrol basamağı tutmayan kod hiç oluşturulmaz: yanlış okunan tek rakam
/// başka bir ürünü (ve başka bir alerjen listesini) getirir.
class ProductBarcode {
  const ProductBarcode._(this.value);

  /// Kayıtlarda kullanılan biçim: 13 ya da 8 hane (UPC-A başına 0 eklenir).
  final String value;

  /// Mağazanın kendi içinde verdiği kod (tartılan ürün, manav, şarküteri).
  /// Aynı kod başka markette başka ürün olabilir; internette aranmaz.
  bool get isStoreInternal => value.length == 13
      ? value.startsWith('2') || value.startsWith('02') || value.startsWith('04')
      : value.startsWith('2') || value.startsWith('0');

  static final RegExp _digits = RegExp(r'^\d+$');

  /// GS1 Digital Link: `https://id.gs1.org/01/08690504158912`.
  static final RegExp _digitalLink = RegExp(r'/01/(\d{8,14})(?:[/?#]|$)');

  /// GS1-128 / DataBar: `(01)08690504158912…` ya da ayraçsız `01…`.
  static final RegExp _applicationIdentifier = RegExp(r'^\(?01\)?(\d{14})');

  /// [isUpcE] yalnızca okuyucu kodun UPC-E olduğunu söylüyorsa verilir
  /// (8 haneli UPC-E ile EAN-8 metinden ayırt edilemez).
  static ProductBarcode? tryParse(String raw, {bool isUpcE = false}) {
    var text = raw.trim();
    final link = _digitalLink.firstMatch(text)?.group(1);
    if (link != null) {
      text = link;
    } else if (!_digits.hasMatch(text) || text.length > 14) {
      final ai = _applicationIdentifier.firstMatch(text)?.group(1);
      if (ai == null) return null;
      text = ai;
    }
    if (isUpcE && text.length == 8) {
      final expanded = _expandUpcE(text);
      if (expanded == null) return null;
      text = expanded;
    }
    if (!const <int>{8, 12, 13, 14}.contains(text.length)) return null;
    if (!hasValidCheckDigit(text)) return null;
    if (text.length == 12) return ProductBarcode._('0$text');
    if (text.length == 14) {
      // Baştaki 0 dışındaki rakam koliyi gösterir; içindeki ürün aynı değildir.
      if (!text.startsWith('0')) return null;
      final gtin = text.substring(1);
      return ProductBarcode._(gtin.startsWith('00000') ? gtin.substring(5) : gtin);
    }
    return ProductBarcode._(text);
  }

  /// GS1 kontrol basamağı: sağdan sola 3-1-3-1 ağırlık.
  static bool hasValidCheckDigit(String digits) {
    if (digits.length < 2 || !_digits.hasMatch(digits)) return false;
    var sum = 0;
    for (var i = digits.length - 2, weight = 3; i >= 0; i--, weight = 4 - weight) {
      sum += (digits.codeUnitAt(i) - 48) * weight;
    }
    return (10 - sum % 10) % 10 == digits.codeUnitAt(digits.length - 1) - 48;
  }

  static String? _expandUpcE(String e) {
    final system = e[0];
    if (system != '0' && system != '1') return null;
    final m = e.substring(1, 7);
    final check = e[7];
    final body = switch (m[5]) {
      '0' || '1' || '2' => '${m.substring(0, 2)}${m[5]}0000${m.substring(2, 5)}',
      '3' => '${m.substring(0, 3)}00000${m.substring(3, 5)}',
      '4' => '${m.substring(0, 4)}00000${m[4]}',
      _ => '${m.substring(0, 5)}0000${m[5]}',
    };
    return '$system$body$check';
  }

  @override
  bool operator ==(Object other) => other is ProductBarcode && other.value == value;

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => value;
}
