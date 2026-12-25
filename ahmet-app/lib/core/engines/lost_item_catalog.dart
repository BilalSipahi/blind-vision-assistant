/// Kayıp Eşya modunun şu an yüklü (BV40) modelle arayabildiği eşyalar.
///
/// Yürüyüş modelinin (BV40) de tanıdığı eşyalar. "Kutu" yalnızca orada vardır;
/// öteki üçü, ev eşyası modeli yüklenemezse aranabilir kalır.
class LostItemCatalog {
  const LostItemCatalog._();

  /// Aranabilir eşya → [DecisionEngine.getDisplayLabel] çıktısında eşleşen etiketler.
  static const Map<String, Set<String>> supportedItems = <String, Set<String>>{
    'çanta': <String>{'çanta', 'sırt çantası', 'el çantası'},
    'şişe': <String>{'şişe'},
    'bardak': <String>{'bardak'},
    'kutu': <String>{'kutu'},
  };

  static const String supportedListText = 'çanta, şişe, bardak ve kutu';

  /// Şu an yüklü modelle aranabilir mi?
  static bool isSupported(String item) => supportedItems.containsKey(item);

  /// "Ne arayabiliyorum?" cevabı.
  static String capabilities({required bool household}) => household
      ? 'İnternetsiz 80 çeşit eşyayı arayabilirim. Örneğin çanta, şişe, bardak, kutu, telefon, bilgisayar, '
          'kumanda, kitap, şemsiye, makas, kaşık ve saat. Anahtar, gözlük veya şarj kablosu gibi eşyalar için '
          'yerel akıllı tarama sunucusu gerekir.'
      : 'Şu an yalnızca $supportedListText arayabilirim. Ev eşyası modeli açılamadı.';
}
