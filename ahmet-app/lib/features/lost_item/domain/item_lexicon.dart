import '../../../core/text/turkish_text.dart';

/// Sözlükteki bir eşya.
class LexiconEntry {
  const LexiconEntry({
    required this.display,
    required this.english,
    required this.stems,
    this.cocoClasses = const <int>[],
    this.searchable = true,
  });

  /// Sese giden Türkçe ad.
  final String display;

  /// VLM istemi için İngilizce ad.
  final String english;

  /// Sadeleştirilmiş kökler ([normalizeTurkish] çıktısı). Kök kelime başında
  /// eşleşir ve eki kabul eder: "bardag" → "bardağımı". 3 harf ve altındaki
  /// kökler yalnızca tam kelime olarak eşleşir ("at" ≠ "atkı").
  final List<String> stems;

  /// `assets/models/labels.txt` (COCO) sınıf numaraları. Boşsa eşya cihaz içi
  /// modelde yok, VLM katmanına gider.
  final List<int> cocoClasses;

  /// Kayıp eşya araması başlatabilir mi? İnsan, araç, hayvan ve sokak
  /// nesneleri sözlükte (sahne özeti için) var ama aranmaz.
  final bool searchable;

  bool get inModelVocabulary => cocoClasses.isNotEmpty;
}

/// Sözlükte bulunan eşya ve cümlede kapladığı kelimeler.
class LexiconMatch {
  const LexiconMatch(this.entry, this.firstWord, this.wordCount);

  final LexiconEntry entry;

  /// Sadeleştirilmiş cümlede eşleşmenin başladığı kelime sırası.
  final int firstWord;
  final int wordCount;
}

/// Cihaz içi COCO modelinin 80 etiketini ve modelde olmayan kişisel eşyaları
/// Türkçe eşanlamlılarıyla tek kaynakta toplayan sözlük.
///
/// COCO sıra numaraları `assets/models/labels.txt` ile birebir aynıdır
/// (test/item_lexicon_test.dart bunu doğrular).
class ItemLexicon {
  const ItemLexicon._();

  /// COCO'nun 80 sınıfı, `labels.txt` sırasıyla.
  static const List<LexiconEntry> coco = <LexiconEntry>[
    LexiconEntry(display: 'insan', english: 'person', stems: ['insan', 'kisi', 'adam', 'kadin'], cocoClasses: [0], searchable: false),
    LexiconEntry(display: 'bisiklet', english: 'bicycle', stems: ['bisiklet'], cocoClasses: [1], searchable: false),
    LexiconEntry(display: 'araba', english: 'car', stems: ['araba', 'otomobil'], cocoClasses: [2], searchable: false),
    LexiconEntry(display: 'motosiklet', english: 'motorcycle', stems: ['motosiklet', 'motor'], cocoClasses: [3], searchable: false),
    LexiconEntry(display: 'uçak', english: 'airplane', stems: ['ucak'], cocoClasses: [4], searchable: false),
    LexiconEntry(display: 'otobüs', english: 'bus', stems: ['otobus'], cocoClasses: [5], searchable: false),
    LexiconEntry(display: 'tren', english: 'train', stems: ['tren'], cocoClasses: [6], searchable: false),
    LexiconEntry(display: 'kamyon', english: 'truck', stems: ['kamyon'], cocoClasses: [7], searchable: false),
    LexiconEntry(display: 'tekne', english: 'boat', stems: ['tekne', 'kayik'], cocoClasses: [8], searchable: false),
    LexiconEntry(display: 'trafik ışığı', english: 'traffic light', stems: ['trafik isig', 'trafik lamba'], cocoClasses: [9], searchable: false),
    LexiconEntry(display: 'yangın musluğu', english: 'fire hydrant', stems: ['yangin muslug'], cocoClasses: [10], searchable: false),
    LexiconEntry(display: 'dur tabelası', english: 'stop sign', stems: ['dur tabela'], cocoClasses: [11], searchable: false),
    LexiconEntry(display: 'parkmetre', english: 'parking meter', stems: ['parkmetre'], cocoClasses: [12], searchable: false),
    LexiconEntry(display: 'bank', english: 'bench', stems: ['bank'], cocoClasses: [13], searchable: false),
    LexiconEntry(display: 'kuş', english: 'bird', stems: ['kus'], cocoClasses: [14], searchable: false),
    LexiconEntry(display: 'kedi', english: 'cat', stems: ['kedi'], cocoClasses: [15], searchable: false),
    LexiconEntry(display: 'köpek', english: 'dog', stems: ['kopek'], cocoClasses: [16], searchable: false),
    LexiconEntry(display: 'at', english: 'horse', stems: ['at'], cocoClasses: [17], searchable: false),
    LexiconEntry(display: 'koyun', english: 'sheep', stems: ['koyun'], cocoClasses: [18], searchable: false),
    LexiconEntry(display: 'inek', english: 'cow', stems: ['inek'], cocoClasses: [19], searchable: false),
    LexiconEntry(display: 'fil', english: 'elephant', stems: ['fil'], cocoClasses: [20], searchable: false),
    LexiconEntry(display: 'ayı', english: 'bear', stems: ['ayi'], cocoClasses: [21], searchable: false),
    LexiconEntry(display: 'zebra', english: 'zebra', stems: ['zebra'], cocoClasses: [22], searchable: false),
    LexiconEntry(display: 'zürafa', english: 'giraffe', stems: ['zurafa'], cocoClasses: [23], searchable: false),
    LexiconEntry(display: 'sırt çantası', english: 'backpack', stems: ['sirt canta', 'okul canta'], cocoClasses: [24]),
    LexiconEntry(display: 'şemsiye', english: 'umbrella', stems: ['semsiye'], cocoClasses: [25]),
    LexiconEntry(display: 'el çantası', english: 'handbag', stems: ['el canta', 'kadin canta', 'omuz canta'], cocoClasses: [26]),
    LexiconEntry(display: 'kravat', english: 'tie', stems: ['kravat'], cocoClasses: [27]),
    LexiconEntry(display: 'bavul', english: 'suitcase', stems: ['bavul', 'valiz'], cocoClasses: [28]),
    LexiconEntry(display: 'frizbi', english: 'frisbee', stems: ['frizbi'], cocoClasses: [29]),
    LexiconEntry(display: 'kayak', english: 'skis', stems: ['kayak'], cocoClasses: [30]),
    LexiconEntry(display: 'snowboard', english: 'snowboard', stems: ['snowboard'], cocoClasses: [31]),
    LexiconEntry(display: 'top', english: 'sports ball', stems: ['top', 'futbol top', 'basketbol top'], cocoClasses: [32]),
    LexiconEntry(display: 'uçurtma', english: 'kite', stems: ['ucurtma'], cocoClasses: [33]),
    LexiconEntry(display: 'beyzbol sopası', english: 'baseball bat', stems: ['beyzbol sopa'], cocoClasses: [34]),
    LexiconEntry(display: 'beyzbol eldiveni', english: 'baseball glove', stems: ['beyzbol eldiven'], cocoClasses: [35]),
    LexiconEntry(display: 'kaykay', english: 'skateboard', stems: ['kaykay'], cocoClasses: [36]),
    LexiconEntry(display: 'sörf tahtası', english: 'surfboard', stems: ['sorf tahta'], cocoClasses: [37]),
    LexiconEntry(display: 'tenis raketi', english: 'tennis racket', stems: ['raket', 'tenis raket'], cocoClasses: [38]),
    LexiconEntry(display: 'şişe', english: 'bottle', stems: ['sise', 'su sise', 'pet sise', 'matara', 'termos'], cocoClasses: [39]),
    LexiconEntry(display: 'kadeh', english: 'wine glass', stems: ['kadeh', 'sarap kadeh'], cocoClasses: [40]),
    LexiconEntry(display: 'bardak', english: 'cup', stems: ['bardak', 'bardag', 'kupa', 'fincan', 'kahve fincan', 'su bardag', 'cay bardag'], cocoClasses: [41]),
    LexiconEntry(display: 'çatal', english: 'fork', stems: ['catal'], cocoClasses: [42]),
    LexiconEntry(display: 'bıçak', english: 'knife', stems: ['bicak', 'bicag'], cocoClasses: [43]),
    LexiconEntry(display: 'kaşık', english: 'spoon', stems: ['kasik', 'kasig'], cocoClasses: [44]),
    LexiconEntry(display: 'kase', english: 'bowl', stems: ['kase', 'canak'], cocoClasses: [45]),
    LexiconEntry(display: 'muz', english: 'banana', stems: ['muz'], cocoClasses: [46]),
    LexiconEntry(display: 'elma', english: 'apple', stems: ['elma'], cocoClasses: [47]),
    LexiconEntry(display: 'sandviç', english: 'sandwich', stems: ['sandvic', 'tost'], cocoClasses: [48]),
    LexiconEntry(display: 'portakal', english: 'orange', stems: ['portakal', 'mandalina'], cocoClasses: [49]),
    LexiconEntry(display: 'brokoli', english: 'broccoli', stems: ['brokoli'], cocoClasses: [50]),
    LexiconEntry(display: 'havuç', english: 'carrot', stems: ['havuc'], cocoClasses: [51]),
    LexiconEntry(display: 'sosisli', english: 'hot dog', stems: ['sosisli'], cocoClasses: [52]),
    LexiconEntry(display: 'pizza', english: 'pizza', stems: ['pizza'], cocoClasses: [53]),
    LexiconEntry(display: 'çörek', english: 'donut', stems: ['corek', 'donut'], cocoClasses: [54]),
    LexiconEntry(display: 'pasta', english: 'cake', stems: ['pasta', 'kek'], cocoClasses: [55]),
    LexiconEntry(display: 'sandalye', english: 'chair', stems: ['sandalye', 'tabure'], cocoClasses: [56]),
    LexiconEntry(display: 'koltuk', english: 'couch', stems: ['koltuk', 'kanepe', 'divan'], cocoClasses: [57]),
    LexiconEntry(display: 'saksı', english: 'potted plant', stems: ['saksi', 'cicek', 'bitki'], cocoClasses: [58]),
    LexiconEntry(display: 'yatak', english: 'bed', stems: ['yatak', 'yatag'], cocoClasses: [59]),
    LexiconEntry(display: 'masa', english: 'dining table', stems: ['masa', 'yemek masa', 'sehpa'], cocoClasses: [60]),
    LexiconEntry(display: 'tuvalet', english: 'toilet', stems: ['tuvalet', 'klozet'], cocoClasses: [61]),
    LexiconEntry(display: 'televizyon', english: 'tv', stems: ['televizyon', 'tv', 'monitor'], cocoClasses: [62]),
    LexiconEntry(display: 'dizüstü bilgisayar', english: 'laptop', stems: ['dizustu', 'laptop', 'bilgisayar', 'notebook'], cocoClasses: [63]),
    LexiconEntry(display: 'fare', english: 'computer mouse', stems: ['fare', 'mouse'], cocoClasses: [64]),
    LexiconEntry(display: 'kumanda', english: 'remote control', stems: ['kumanda', 'uzaktan kumanda', 'tv kumanda', 'televizyon kumanda'], cocoClasses: [65]),
    LexiconEntry(display: 'klavye', english: 'keyboard', stems: ['klavye'], cocoClasses: [66]),
    LexiconEntry(display: 'telefon', english: 'cell phone', stems: ['telefon', 'cep telefon', 'akilli telefon', 'cep'], cocoClasses: [67]),
    LexiconEntry(display: 'mikrodalga', english: 'microwave', stems: ['mikrodalga'], cocoClasses: [68]),
    LexiconEntry(display: 'fırın', english: 'oven', stems: ['firin'], cocoClasses: [69]),
    LexiconEntry(display: 'ekmek kızartma makinesi', english: 'toaster', stems: ['ekmek kizartma', 'tost makine'], cocoClasses: [70]),
    LexiconEntry(display: 'lavabo', english: 'sink', stems: ['lavabo', 'evye'], cocoClasses: [71]),
    LexiconEntry(display: 'buzdolabı', english: 'refrigerator', stems: ['buzdolab'], cocoClasses: [72]),
    LexiconEntry(display: 'kitap', english: 'book', stems: ['kitap', 'kitab'], cocoClasses: [73]),
    LexiconEntry(display: 'saat', english: 'clock', stems: ['saat', 'duvar saat', 'calar saat'], cocoClasses: [74]),
    LexiconEntry(display: 'vazo', english: 'vase', stems: ['vazo'], cocoClasses: [75]),
    LexiconEntry(display: 'makas', english: 'scissors', stems: ['makas'], cocoClasses: [76]),
    LexiconEntry(display: 'oyuncak ayı', english: 'teddy bear', stems: ['oyuncak ayi', 'pelus'], cocoClasses: [77]),
    LexiconEntry(display: 'saç kurutma makinesi', english: 'hair drier', stems: ['sac kurutma', 'fon makine'], cocoClasses: [78]),
    LexiconEntry(display: 'diş fırçası', english: 'toothbrush', stems: ['dis fircas'], cocoClasses: [79]),
  ];

  /// Modelde olmayan, VLM katmanına giden kişisel eşyalar.
  static const List<LexiconEntry> personal = <LexiconEntry>[
    LexiconEntry(display: 'anahtar', english: 'keys', stems: ['anahtar', 'ev anahtar', 'araba anahtar']),
    LexiconEntry(display: 'cüzdan', english: 'wallet', stems: ['cuzdan']),
    LexiconEntry(display: 'güneş gözlüğü', english: 'sunglasses', stems: ['gunes gozlug']),
    LexiconEntry(display: 'gözlük', english: 'eyeglasses', stems: ['gozluk', 'gozlug']),
    LexiconEntry(display: 'şarj kablosu', english: 'charging cable', stems: ['sarj kablo', 'kablo']),
    LexiconEntry(display: 'şarj aleti', english: 'phone charger', stems: ['sarj', 'sarj alet', 'sarj cihaz', 'sarj adaptor', 'adaptor']),
    LexiconEntry(display: 'powerbank', english: 'power bank', stems: ['powerbank', 'tasinabilir sarj']),
    LexiconEntry(display: 'ilaç kutusu', english: 'medicine box', stems: ['ilac kutu']),
    LexiconEntry(display: 'ilaç', english: 'medicine (pill box or blister pack)', stems: ['ilac', 'hap']),
    LexiconEntry(display: 'kulaklık', english: 'earphones or headphones', stems: ['kulaklik', 'kulaklig']),
    LexiconEntry(display: 'kol saati', english: 'wristwatch', stems: ['kol saat']),
    LexiconEntry(display: 'yüzük', english: 'ring', stems: ['yuzuk', 'yuzug', 'alyans']),
    LexiconEntry(display: 'kolye', english: 'necklace', stems: ['kolye']),
    LexiconEntry(display: 'küpe', english: 'earring', stems: ['kupe']),
    LexiconEntry(display: 'bilezik', english: 'bracelet', stems: ['bilezik', 'bileklik']),
    LexiconEntry(display: 'kalem', english: 'pen', stems: ['kalem']),
    LexiconEntry(display: 'defter', english: 'notebook', stems: ['defter']),
    LexiconEntry(display: 'baston', english: 'white cane', stems: ['baston']),
    LexiconEntry(display: 'kart', english: 'card (ID or bank card)', stems: ['kart', 'kimlik', 'kredi kart', 'banka kart']),
    LexiconEntry(display: 'tablet', english: 'tablet', stems: ['tablet']),
    LexiconEntry(display: 'tarak', english: 'comb', stems: ['tarak', 'tarag']),
    LexiconEntry(display: 'toka', english: 'hair clip', stems: ['toka']),
    LexiconEntry(display: 'çakmak', english: 'lighter', stems: ['cakmak']),
    LexiconEntry(display: 'pil', english: 'battery', stems: ['pil']),
    LexiconEntry(display: 'şapka', english: 'hat', stems: ['sapka', 'bere']),
    LexiconEntry(display: 'atkı', english: 'scarf', stems: ['atki', 'esarp']),
    LexiconEntry(display: 'eldiven', english: 'gloves', stems: ['eldiven']),
    LexiconEntry(display: 'ayakkabı', english: 'shoes', stems: ['ayakkabi', 'terlik', 'bot']),
    LexiconEntry(display: 'mont', english: 'jacket', stems: ['mont', 'ceket', 'kaban', 'hirka']),
    LexiconEntry(display: 'poşet', english: 'plastic bag', stems: ['poset']),
    LexiconEntry(display: 'kutu', english: 'box', stems: ['kutu']),
    LexiconEntry(display: 'çanta', english: 'bag', stems: ['canta'], cocoClasses: [24, 26]),
    LexiconEntry(display: 'maske', english: 'face mask', stems: ['maske']),
    LexiconEntry(display: 'tespih', english: 'prayer beads', stems: ['tespih']),
  ];

  /// Tüm kayıtlar: kişisel eşyalar önce, böylece "ilaç kutusu", "kol saati",
  /// "çanta" gibi kayıtlar COCO'daki kısa kökten ("kutu", "saat") önce gelir.
  static final List<LexiconEntry> all = <LexiconEntry>[...personal, ...coco];

  /// Cümlede geçen en uzun eşya adını bulur ([normalizedText] sadeleştirilmiş
  /// olmalı). Eşit uzunlukta önce gelen kayıt kazanır.
  static LexiconMatch? match(String normalizedText) {
    final words = normalizedText.split(' ').where((w) => w.isNotEmpty).toList();
    LexiconMatch? best;
    var bestLength = 0;
    for (final entry in all) {
      for (final stem in entry.stems) {
        final stemWords = stem.split(' ');
        for (var i = 0; i + stemWords.length <= words.length; i++) {
          if (!_matchesAt(words, i, stemWords)) continue;
          if (stem.length > bestLength) {
            best = LexiconMatch(entry, i, stemWords.length);
            bestLength = stem.length;
          }
          break;
        }
      }
    }
    return best;
  }

  static bool _matchesAt(List<String> words, int start, List<String> stemWords) {
    for (var j = 0; j < stemWords.length; j++) {
      final word = words[start + j];
      final stem = stemWords[j];
      final isLast = j == stemWords.length - 1;
      if (!isLast || stem.length <= 3) {
        // Ara kelimeler ve kısa kökler: tam kelime ("at" ≠ "atki"). Son
        // kelimede kısa kök için yaygın iyelik/hâl ekleri kabul edilir.
        if (word == stem) continue;
        if (isLast && _shortSuffixes.any((s) => word == '$stem$s')) continue;
        if (!isLast && word.startsWith(stem) && stem.length >= 4) continue;
        return false;
      }
      if (!word.startsWith(stem)) return false;
    }
    return true;
  }

  static const List<String> _shortSuffixes = <String>[
    'u', 'i', 'a', 'e', 'um', 'im', 'umu', 'imi', 'lar', 'ler', 'lari', 'leri', 'larim', 'lerim',
  ];

  /// Cihaz içi modelin tanıdığı, aranabilir eşyaların adları (sesli liste için).
  static List<String> get searchableModelItems => <String>[
        for (final e in coco)
          if (e.searchable) e.display,
      ];

  /// COCO sınıf numarasının Türkçe adı ("Etrafımda neler var?" özeti için).
  static String displayForClass(int classIndex) =>
      classIndex >= 0 && classIndex < coco.length ? coco[classIndex].display : 'nesne';

  /// Ham metinden doğrudan eşleşme ([normalizeTurkish] uygulanır).
  static LexiconMatch? matchRaw(String text) => match(normalizeTurkish(text));
}
