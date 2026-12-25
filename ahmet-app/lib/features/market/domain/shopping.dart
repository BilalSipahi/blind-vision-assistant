import '../../../core/text/turkish_text.dart';
import 'price_label.dart';

/// Alışveriş listesindeki bir satır.
class ShoppingItem {
  const ShoppingItem({required this.id, required this.name, this.bought = false});
  final int id;
  final String name;
  final bool bought;
}

/// Sepetteki bir satır. Fiyat yalnızca etiketten okunduysa ya da kullanıcı
/// söylediyse doludur.
class CartItem {
  const CartItem({required this.id, required this.name, this.barcode, this.quantity = 1, this.unitPrice});
  final int id;
  final String name;
  final String? barcode;
  final int quantity;
  final Money? unitPrice;

  Money? get total => unitPrice == null ? null : Money(unitPrice!.kurus * quantity);
}

/// Sepet toplamı; fiyatı bilinmeyenler toplama katılmaz ve ayrıca söylenir.
class CartSummary {
  CartSummary(this.items);
  final List<CartItem> items;

  int get pieces => items.fold(0, (a, i) => a + i.quantity);
  int get unpriced => items.where((i) => i.unitPrice == null).fold(0, (a, i) => a + i.quantity);
  Money get total => Money(items.fold(0, (a, i) => a + (i.total?.kurus ?? 0)));

  String get spokenTotal {
    if (items.isEmpty) return 'Sepetiniz boş.';
    if (unpriced == pieces) return 'Sepette $pieces ürün var, hiçbirinin fiyatı bilinmiyor.';
    final missing = unpriced == 0 ? '' : ' $unpriced ürünün fiyatı bilinmiyor, toplama katılmadı.';
    return 'Sepetin tahmini toplamı ${total.spoken}. $pieces ürün var.$missing';
  }

  String get spokenContents {
    if (items.isEmpty) return 'Sepetiniz boş.';
    final lines = items.map((i) => '${i.quantity > 1 ? '${i.quantity} adet ' : ''}${i.name}');
    return 'Sepette ${lines.join(', ')} var.';
  }
}

/// Türkçe ekleri hesaba katan ad karşılaştırması ("ekmeği" ↔ "Ekmek").
class ItemNames {
  const ItemNames._();

  static List<String> _words(String s) => normalizeTurkish(s)
      .split(' ')
      .where((w) => w.isNotEmpty)
      .map((w) => w.length > 5 ? w.replaceFirst(RegExp(r'(ler|lar)(i|ini|e|a|den|dan)?$'), '') : w)
      .toList();

  static bool _sameWord(String a, String b) {
    final short = a.length <= b.length ? a : b;
    final long = identical(short, a) ? b : a;
    if (long.length - short.length > 2) return false;
    var common = 0;
    while (common < short.length && short[common] == long[common]) {
      common++;
    }
    if (common == short.length) return true;
    // Yumuşama: ekmek → ekmeği, kitap → kitabı.
    return short.length >= 4 &&
        common == short.length - 1 &&
        const <String>{'kg', 'pb', 'cc', 'td'}.contains('${short[common]}${long[common]}');
  }

  /// [query]'nin her kelimesi [name]'de geçiyor mu?
  static bool matches(String query, String name) {
    final q = _words(query), n = _words(name);
    return q.isNotEmpty && q.every((w) => n.any((x) => _sameWord(w, x)));
  }

  /// İki ad en az bir anlamlı kelimeyi paylaşıyor mu? (etiket ↔ ürün)
  static bool overlap(String a, String b) {
    final x = _words(a).where((w) => w.length >= 3 && !RegExp(r'^\d').hasMatch(w));
    final y = _words(b);
    return x.any((w) => y.any((v) => _sameWord(w, v)));
  }
}
