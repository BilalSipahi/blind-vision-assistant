import '../../../core/text/turkish_text.dart';
import 'allergen.dart';
import 'price_label.dart';

enum MarketCommandType {
  describeProduct,
  readText,
  readExpiry,
  readIngredients,

  /// Profildeki (ya da soruda geçen) alerjenler bu üründe var mı?
  checkAllergens,

  /// "İçinde palm yağı var mı?" — alerjen olmayan bir malzeme.
  checkIngredient,
  readPrice,
  readAmount,
  readBrand,
  readCooking,
  scanBarcode,
  saveProduct,
  addToCart,
  removeFromCart,
  readCart,
  cartTotal,
  clearCart,
  setPrice,
  addToList,
  removeFromList,
  markBought,
  readList,
  clearList,
  addAllergies,
  removeAllergies,
  readAllergies,
  undo,
  openSettings,
  openTestPanel,

  /// Kalıba uymayan ürün sorusu (yerel VLM'e ya da ambalaj yazısına sorulur).
  question,
}

class MarketCommand {
  const MarketCommand(
    this.type, {
    this.items = const <String>[],
    this.quantity = 1,
    this.allergens = const <Allergen>{},
    this.price,
    this.text = '',
  });

  final MarketCommandType type;
  final List<String> items;
  final int quantity;
  final Set<Allergen> allergens;
  final Money? price;

  /// Kullanıcının söylediği cümle.
  final String text;

  @override
  String toString() =>
      '${type.name}${items.isEmpty ? '' : ' $items'}${quantity == 1 ? '' : ' x$quantity'}'
      '${allergens.isEmpty ? '' : ' ${allergens.map((a) => a.id).toList()}'}${price == null ? '' : ' $price'}';
}

/// Market cümlelerini komuta çevirir.
///
/// Sepet, alışveriş listesi ve alerji profili cümleleri her modda geçerlidir;
/// ürün soruları ("son kullanma tarihi ne?") yalnızca market modunda, çünkü
/// başka modlarda aynı sözlerin başka anlamı var.
class MarketCommandParser {
  const MarketCommandParser._();

  static const Map<String, int> _numbers = <String, int>{
    'bir': 1, 'iki': 2, 'uc': 3, 'dort': 4, 'bes': 5, 'alti': 6, 'yedi': 7, 'sekiz': 8, 'dokuz': 9, 'on': 10, //
  };

  static final RegExp _foreign = RegExp(r'\b(nerede\w*|bul|ara|kaybet\w*|gotur\w*|rota|mod|modu\w*|ilac\w*|hap\w*|vitamin\w*)\b');
  static final RegExp _listWord = RegExp(r'^liste(m|me|mi|mde|mden|mdeki|ye|yi|de|den|deki|si|sine|sini|sinde|sinden)?$');
  static final RegExp _cartWord = RegExp(r'^sepet\w*$');

  static MarketCommand? parse(String raw, {required bool marketActive, bool reminderActive = false}) {
    final text = raw.trim();
    final q = normalizeTurkish(text);
    if (q.isEmpty || _foreign.hasMatch(q)) return null;
    final words = q.split(' ');
    MarketCommand cmd(MarketCommandType t, {Set<Allergen> allergens = const <Allergen>{}}) =>
        MarketCommand(t, text: text, allergens: allergens);

    if (RegExp(r'\b(market|alerji|alerjen) ayar').hasMatch(q)) return cmd(MarketCommandType.openSettings);
    if (RegExp(r'\bmarket (test|deneme)').hasMatch(q)) return cmd(MarketCommandType.openTestPanel);

    final allergy = _allergy(q, text);
    if (allergy != null) return allergy;

    if (words.any(_cartWord.hasMatch)) return _cart(text, q);

    final mentionsShoppingList = q.contains('alisveris liste');
    if (words.any(_listWord.hasMatch) && (mentionsShoppingList || !reminderActive)) {
      return _list(text, q, words);
    }
    if (RegExp(r'\bfiyat etiket').hasMatch(q)) return cmd(MarketCommandType.readPrice);
    if (!marketActive) return null;
    return _product(text, q);
  }

  // --- Alerji profili --------------------------------------------------------

  static MarketCommand? _allergy(String q, String text) {
    if (!RegExp(r'\balerji').hasMatch(q)) return null;
    // "Alerjim olan bir şey var mı": bu ürün soruluyor, profil değil.
    if (RegExp(r'alerji\w* olan|alerji\w* (icer|var mi)|alerjik').hasMatch(q)) return null;
    final found = Allergen.fromSpeech(q.replaceAll(RegExp(r'\balerji\w*'), ' '));
    MarketCommand make(MarketCommandType t) => MarketCommand(t, allergens: found, text: text);
    if (RegExp(r'\b(sil|kaldir|cikar|yok|kalmadi|gecti)\b').hasMatch(q)) return make(MarketCommandType.removeAllergies);
    if (found.isEmpty && RegExp(r'\b(ne|neler|neydi|oku|soyle|listele|profil\w*|hangi\w*)\b').hasMatch(q)) {
      return make(MarketCommandType.readAllergies);
    }
    if (found.isNotEmpty || RegExp(r'\b(var|ekle|kaydet)\b').hasMatch(q)) return make(MarketCommandType.addAllergies);
    return make(MarketCommandType.readAllergies);
  }

  // --- Sepet -----------------------------------------------------------------

  static MarketCommand _cart(String text, String q) {
    MarketCommand cmd(MarketCommandType t) => MarketCommand(t, text: text);
    if (RegExp(r'\b(bosalt|temizle|sifirla)|sepet\w* (hepsini|tamamini) (sil|cikar)|sepeti sil').hasMatch(q)) {
      return cmd(MarketCommandType.clearCart);
    }
    final adds = RegExp(r'\b(ekle\w*|koy|at|attim|koydum|al)$').hasMatch(q);
    final removes = RegExp(r'\b(cikar|sil|kaldir|cikart)\b').hasMatch(q);
    if (adds || removes) {
      final (items, quantity) = _items(text, _cartFiller);
      return MarketCommand(
        adds ? MarketCommandType.addToCart : MarketCommandType.removeFromCart,
        items: items,
        quantity: quantity,
        text: text,
      );
    }
    if (RegExp(r'toplam|tutar|tuttu|kac (lira|para|tl)|ne kadar|fiyat').hasMatch(q)) return cmd(MarketCommandType.cartTotal);
    return cmd(MarketCommandType.readCart);
  }

  // --- Alışveriş listesi -----------------------------------------------------

  static MarketCommand _list(String text, String q, List<String> words) {
    MarketCommand cmd(MarketCommandType t) => MarketCommand(t, text: text);
    if (RegExp(r'\b(bosalt|temizle|sifirla)|liste\w* (hepsini|tamamini) sil|\blistemi sil|\blisteyi sil').hasMatch(q)) {
      return cmd(MarketCommandType.clearList);
    }
    final type = RegExp(r'\b(ekle\w*|yaz|koy)$').hasMatch(q)
        ? MarketCommandType.addToList
        : RegExp(r'\b(cikar|sil|kaldir|cikart)$').hasMatch(q)
            ? MarketCommandType.removeFromList
            : null;
    if (type == null) return cmd(MarketCommandType.readList);
    final (items, _) = _items(text, _listFiller, keepNumbers: true);
    return MarketCommand(type, items: items, text: text);
  }

  static final RegExp _cartFiller = RegExp(
    r'^(sepet\w*|ekle\w*|koy|koydum|at|attim|al|cikar|cikart|sil|kaldir|bunu|bu|urunu|su|sunu|tane|adet|lutfen|son|sonuncuyu|sonuncu|da|de|olani)$',
  );
  static final RegExp _listFiller = RegExp(
    r'^(liste\w*|alisveris\w*|ekle\w*|yaz|koy|cikar|cikart|sil|kaldir|lutfen|benim|da|de|bir|bunu)$',
  );

  /// Dolgu kelimeleri atıp ürün adlarını kullanıcının yazımıyla bırakır.
  static (List<String>, int) _items(String text, RegExp filler, {bool keepNumbers = false}) {
    var quantity = 1;
    final groups = <List<String>>[<String>[]];
    for (final token in text.replaceAll(',', ' , ').split(RegExp(r'\s+'))) {
      final key = normalizeTurkish(token);
      if (token == ',' || key == 've' || key == 'ile') {
        groups.add(<String>[]);
        continue;
      }
      if (key.isEmpty || filler.hasMatch(key)) continue;
      if (!keepNumbers) {
        final n = _numbers[key] ?? int.tryParse(key);
        if (n != null && n > 0 && n <= 50) {
          quantity = n;
          continue;
        }
      }
      groups.last.add(token.replaceAll(RegExp(r'[.!?;:]+$'), ''));
    }
    return (<String>[for (final g in groups) if (g.isNotEmpty) g.join(' ')], quantity);
  }

  // --- Ürün soruları (yalnızca market modunda) -------------------------------

  static final RegExp _spokenPrice = RegExp(r'^(?:bunun |urunun )?fiyati? (\d{1,5})(?: (\d{1,2}))?(?: (?:lira|tl))?(?: (\d{1,2}) kurus)?(?: (?:olarak )?kaydet| yaz)?$');

  static final RegExp _safety = RegExp(
    r'\b(yiyebilir|icebilir|tuketebilir) mi|\byesem\b|\bicsem\b|\b(sakincali|zararli|guvenli|uygun) mi$|\bbana dokunur mu',
  );
  static final RegExp _outdoors = RegExp(r'\b(yol|yola|yolu|karsi|gec|cadde|sokak|kaldirim|merdiven|bura|ora)\w*');

  static MarketCommand? _product(String text, String q) {
    MarketCommand cmd(MarketCommandType t, {Set<Allergen> allergens = const <Allergen>{}, List<String> items = const <String>[]}) =>
        MarketCommand(t, text: text, allergens: allergens, items: items);

    final price = _spokenPrice.firstMatch(q);
    if (price != null) {
      final kurus = int.parse(price[3] ?? price[2] ?? '0');
      return MarketCommand(MarketCommandType.setPrice, price: Money(int.parse(price[1]!) * 100 + kurus), text: text);
    }
    if (RegExp(r'^geri al$|islemi geri al').hasMatch(q)) return cmd(MarketCommandType.undo);
    if (RegExp(r'toplam (ne kadar|kac)|toplami soyle').hasMatch(q)) return cmd(MarketCommandType.cartTotal);
    if (q == 'ekle' || q == 'bunu ekle') return cmd(MarketCommandType.addToCart);
    if (RegExp(r'\bkaydet$').hasMatch(q)) {
      final name = RegExp(
        r'^(?:bu |bunu |[üu]r[üu]n[üu] )*(.+?)\s+(?:olarak|ad[ıi]yla|diye)\s+kaydet[.!]?$',
        caseSensitive: false,
      ).firstMatch(text)?.group(1);
      return cmd(MarketCommandType.saveProduct, items: <String>[if (name != null) name.trim()]);
    }
    if (RegExp(r'son kullan|son tuketim|\bskt\b|\btett\b|\bstt\b|tarihi (ne|gec|kac)|\bmiadi|bozul|hangi tarih|tarihini? (oku|soyle)|ne zamana kadar').hasMatch(q)) {
      return cmd(MarketCommandType.readExpiry);
    }
    if (RegExp(r'\balerj').hasMatch(q)) return cmd(MarketCommandType.checkAllergens, allergens: Allergen.fromSpeech(q));
    // "Yiyebilir miyim?" güvenli olup olmadığını sorar; cevap profildeki
    // alerjenlerdir. "Yol güvenli mi?" ürünle ilgili değildir.
    if (_safety.hasMatch(q) && !_outdoors.hasMatch(q)) return cmd(MarketCommandType.checkAllergens);
    final contains = RegExp(
      r'^(?:bunun |bu urunun |urunun |bu urunde |bunda )?(?:icinde |icerisinde |icindekilerde )?(.+?) (?:var mi|iceriyor mu|bulunuyor mu)$',
    ).firstMatch(q);
    if (contains != null) {
      final what = contains[1]!.trim();
      final allergens = Allergen.fromSpeech(what);
      if (allergens.isNotEmpty) return cmd(MarketCommandType.checkAllergens, allergens: allergens);
      // Alerjen adı geçmiyorsa ("engel var mı") ürün sorusu olduğu yazmalı.
      if (RegExp(r'\bicinde|\bicerisinde|\bbunda|\burunde|iceriyor mu').hasMatch(q)) {
        return cmd(MarketCommandType.checkIngredient, items: <String>[what.replaceFirst(RegExp(r'^(icinde|icerisinde) '), '')]);
      }
    }
    if (RegExp(r'\bicindekiler|icinde ne(ler)? var|icerigi|neyden yapil').hasMatch(q)) return cmd(MarketCommandType.readIngredients);
    // "Gramajı ne kadar?" fiyat sorusu değildir; önce miktara bakılır.
    if (!q.contains('fiyat') && RegExp(r'kac (gram|gr|kilo|kg|litre|mililitre|ml)\b|gramaj|\bmiktari|\bagirli[gk]').hasMatch(q)) {
      return cmd(MarketCommandType.readAmount);
    }
    if (RegExp(r'\bfiyat|kac (lira|para|tl)\b|\bkaca\b|\bne kadar$|ne kadar (tutar|eder)').hasMatch(q)) return cmd(MarketCommandType.readPrice);
    if (RegExp(r'\bmarka').hasMatch(q)) return cmd(MarketCommandType.readBrand);
    if (RegExp(r'\bpis(ir|me)|\bhasla|\bdemle|kac (dakika|dk)').hasMatch(q)) return cmd(MarketCommandType.readCooking);
    if (RegExp(r'barkod\w* (tara|oku)|urun\w* tara|(yeniden|tekrar|bir daha) tara|^tara$').hasMatch(q)) return cmd(MarketCommandType.scanBarcode);
    if (RegExp(r'ne yaziyor|(yaziyi?|yazilari|metni|metin|etiketi?|paketi|ambalaji|hepsini) oku|uzerindeki yazi').hasMatch(q)) return cmd(MarketCommandType.readText);
    if (RegExp(r'^(bu|elimdeki|elimde) ne(dir| var)?$|^((bu|bunun|elimdekinin) )?(urunun )?(adi|ismi) ne(dir)?$|^ne bu$|(bu|elimdeki|hangi) urun|urunu? (ne|nedir|soyle|oku|tani)').hasMatch(q)) {
      return cmd(MarketCommandType.describeProduct);
    }
    final bought = RegExp(r'^(.+?)\s+ald[ıi]m[.!]?$', caseSensitive: false).firstMatch(text)?.group(1);
    if (bought != null) return cmd(MarketCommandType.markBought, items: <String>[bought.trim()]);
    return null;
  }
}
