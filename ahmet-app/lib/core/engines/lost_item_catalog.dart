/// Kayıp Eşya modunun şu an yüklü (BV40) modelle arayabildiği eşyalar.
///
/// Geçici: COCO modeli ve VLM katmanı (Aşama 1, 2. alt modül) gelince
/// `features/lost_item` katmanlarıyla değişecek. Eşya adlarını artık
/// [ItemQueryParser] çıkarır; burada yalnızca "şu an aranabilir mi" kararı var.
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
  static const String capabilitiesMessage =
      'Şu an $supportedListText arayabilirim. Ev eşyalarının çoğunu tanıyan model ve '
      'listede olmayan eşyalar için yerel akıllı tarama hazırlanıyor.';

  /// Desteklenmeyen eşya istendiğinde söylenecek cümle.
  static String unsupportedMessage(String item) =>
      'Henüz $item tanıyamıyorum. Şimdilik $supportedListText bulabilirim.';
}
