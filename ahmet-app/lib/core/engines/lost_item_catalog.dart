/// Kayıp Eşya modunun bu aşamada tanıyabildiği ve tanıyamadığı eşyalar.
///
/// Model bugün çanta, şişe, bardak ve kutuyu tanıyor. Anahtar, cüzdan,
/// telefon ve gözlük sınıfları modelde yok; bunlar istenince kullanıcıya
/// açıkça "henüz tanıyamıyorum" denir (sessiz kalınmaz).
class LostItemCatalog {
  const LostItemCatalog._();

  /// Aranabilir eşya → [DecisionEngine.getDisplayLabel] çıktısında eşleşen etiketler.
  static const Map<String, Set<String>> supportedItems = <String, Set<String>>{
    'çanta': <String>{'çanta', 'sırt çantası', 'el çantası'},
    'şişe': <String>{'şişe'},
    'bardak': <String>{'bardak'},
    'kutu': <String>{'kutu'},
  };

  /// Kullanıcının sorabileceği ama modelin henüz tanımadığı eşyalar.
  static const List<String> unsupportedItems = <String>[
    'anahtar',
    'cüzdan',
    'telefon',
    'gözlük',
  ];

  static const String supportedListText = 'çanta, şişe, bardak ve kutu';

  // Aksansız (normalize edilmiş) kök → eşya adı. Uzun kökler önce denenir.
  static const List<({String stem, String item, bool supported})> _stems =
      <({String stem, String item, bool supported})>[
    (stem: 'canta', item: 'çanta', supported: true),
    (stem: 'sise', item: 'şişe', supported: true),
    (stem: 'bardag', item: 'bardak', supported: true),
    (stem: 'bardak', item: 'bardak', supported: true),
    (stem: 'kutu', item: 'kutu', supported: true),
    (stem: 'anahtar', item: 'anahtar', supported: false),
    (stem: 'cuzdan', item: 'cüzdan', supported: false),
    (stem: 'telefon', item: 'telefon', supported: false),
    (stem: 'gozlug', item: 'gözlük', supported: false),
    (stem: 'gozluk', item: 'gözlük', supported: false),
  ];

  /// Aksansız küçük harfli metinde geçen eşyayı bulur (yoksa `null`).
  static ({String item, bool supported})? resolve(String normalizedText) {
    for (final entry in _stems) {
      if (normalizedText.contains(entry.stem)) {
        return (item: entry.item, supported: entry.supported);
      }
    }
    return null;
  }

  /// Desteklenmeyen eşya istendiğinde söylenecek cümle.
  static String unsupportedMessage(String item) =>
      'Henüz $item tanıyamıyorum. Şimdilik $supportedListText bulabilirim.';
}
