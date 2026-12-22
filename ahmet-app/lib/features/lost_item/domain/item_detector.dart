import '../../../services/vision/frame_source.dart';

/// Kayıp eşyayı hangi algılama katmanının bulduğu (test kaydında da bu adlar
/// kullanılır).
enum DetectorLayer {
  /// Cihaz içi COCO modeli (çevrimdışı, hızlı).
  onDevice('on_device'),

  /// Cihaz içi model + kutu içi renk süzgeci ("mavi bardak").
  onDeviceColorFilter('on_device_color_filter'),

  /// Yerel ağdaki OpenAI uyumlu görsel dil modeli (Qwen2-VL, LLaVA…).
  localVlm('local_vlm');

  const DetectorLayer(this.logName);

  /// CSV/JSON kayıtlarındaki ad.
  final String logName;
}

/// Kullanıcının aradığı şey ("mavi kupa", "şarj cihazım").
class ItemQuery {
  const ItemQuery({
    required this.rawText,
    required this.target,
    this.cocoClasses = const <int>[],
    this.englishHint,
    this.color,
    this.attributes = const <ItemAttribute>[],
    this.fromLexicon = true,
  });

  /// Kullanıcının söylediği cümle (VLM istemine aynen eklenir).
  final String rawText;

  /// Sese ve ekrana giden ad ("bardak", "şarj aleti", sözlük dışıysa
  /// kullanıcının sözü: "tespihim").
  final String target;

  /// Cihaz içi modeldeki sınıf numaraları (`labels.txt` sırası). Boşsa eşya
  /// modelin listesinde yoktur ve VLM katmanı gerekir.
  final List<int> cocoClasses;

  /// VLM istemi için İngilizce karşılık ("cup", "car key").
  final String? englishHint;

  /// İstenen renk ("mavi bardak").
  final ItemColor? color;

  /// Renk dışı nitelikler ("büyük", "plastik").
  final List<ItemAttribute> attributes;

  /// Ad sözlükten mi geldi, yoksa kullanıcının sözünden mi çıkarıldı?
  final bool fromLexicon;

  /// Cihaz içi model bu eşyayı tanıyor mu?
  bool get inModelVocabulary => cocoClasses.isNotEmpty;

  /// Renk dışında bir nitelik var mı? (Varsa yerel model yetmez, VLM gerekir.)
  bool get hasNonColorAttributes => attributes.isNotEmpty;

  /// "mavi bardak", "büyük kırmızı çanta".
  String get spokenName => <String>[
        for (final a in attributes) a.turkish,
        if (color != null) color!.turkish,
        target,
      ].join(' ');

  @override
  String toString() => 'ItemQuery($spokenName, classes: $cocoClasses)';
}

/// Aramalarda kullanılabilen renkler. [hue] HSV renk tonu (derece), renksizler
/// için `null`; ayrımı [isAchromatic] ve parlaklık yapar.
enum ItemColor {
  red('kırmızı', 'red', hue: 0),
  orange('turuncu', 'orange', hue: 30),
  yellow('sarı', 'yellow', hue: 55),
  green('yeşil', 'green', hue: 120),
  blue('mavi', 'blue', hue: 220),
  navy('lacivert', 'navy blue', hue: 230),
  purple('mor', 'purple', hue: 280),
  pink('pembe', 'pink', hue: 330),
  brown('kahverengi', 'brown', hue: 25),
  beige('bej', 'beige', hue: 40),
  gold('altın rengi', 'gold', hue: 48),
  black('siyah', 'black'),
  white('beyaz', 'white'),
  gray('gri', 'gray'),
  silver('gümüş rengi', 'silver');

  const ItemColor(this.turkish, this.english, {this.hue});

  final String turkish;
  final String english;
  final double? hue;

  bool get isAchromatic => hue == null;
}

/// Renk dışı nitelikler.
enum ItemAttribute {
  big('büyük', 'big'),
  small('küçük', 'small'),
  long('uzun', 'long'),
  short('kısa', 'short'),
  newItem('yeni', 'new'),
  old('eski', 'old'),
  empty('boş', 'empty'),
  full('dolu', 'full'),
  plastic('plastik', 'plastic'),
  metal('metal', 'metal'),
  glass('cam', 'glass'),
  leather('deri', 'leather'),
  fabric('kumaş', 'fabric'),
  round('yuvarlak', 'round'),
  square('kare', 'square'),
  striped('çizgili', 'striped'),
  patterned('desenli', 'patterned');

  const ItemAttribute(this.turkish, this.english);

  final String turkish;
  final String english;
}

/// Görüntüdeki tek bir aday. Koordinatlar 0–1 arasında, görüntünün kullanıcıya
/// göre dik (döndürülmüş) haline göredir.
class ItemDetection {
  const ItemDetection({
    required this.label,
    required this.confidence,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
    required this.layer,
    this.classIndex,
    this.description,
  });

  final String label;

  /// 0–1. VLM'in "high/medium/low" cevabı 0,9 / 0,6 / 0,3 olarak çevrilir.
  final double confidence;
  final double left;
  final double top;
  final double right;
  final double bottom;
  final DetectorLayer layer;
  final int? classIndex;

  /// VLM'in kısa betimlemesi ("masanın üstünde, kupanın yanında").
  final String? description;

  double get xCenter => (left + right) / 2;
  double get yCenter => (top + bottom) / 2;
  double get area => ((right - left) * (bottom - top)).clamp(0.0, 1.0);
}

/// Karenin kalitesi yetersizse VLM'e hiç sorulmaz ("var" uydurmasın).
enum FrameQualityIssue {
  dark('Ortam çok karanlık. Feneri açmayı ya da ışığı yakmayı dene.'),
  blurry('Görüntü bulanık. Telefonu biraz daha yavaş çevir.'),
  occluded('Kamera kapanmış gibi. Parmağın merceğin önünde olabilir.');

  const FrameQualityIssue(this.message);

  /// Kullanıcıya söylenecek kısa uyarı.
  final String message;
}

/// Bir algılama denemesinin sonucu.
class ItemDetectionResult {
  const ItemDetectionResult({
    required this.layer,
    this.detections = const <ItemDetection>[],
    this.qualityIssue,
    this.latency = Duration.zero,
    this.error,
    this.pending = false,
  });

  final DetectorLayer layer;

  /// Hedefle eşleşen adaylar, güvene göre azalan sırada.
  final List<ItemDetection> detections;
  final FrameQualityIssue? qualityIssue;
  final Duration latency;

  /// Ağ kopması, zaman aşımı, bozuk yanıt… (kullanıcıya söylenecek değil,
  /// kayıt ve geri dönüş kararı için).
  final String? error;

  /// Yavaş katman (VLM) hâlâ cevap bekliyor; bu karede yeni bilgi yok.
  final bool pending;

  ItemDetection? get best => detections.isEmpty ? null : detections.first;
  bool get failed => error != null;
}

/// Bir katmanın şu anki durumu.
enum DetectorAvailability {
  /// Kullanılabilir.
  ready,

  /// Henüz yüklenmedi (model dosyası yok, ayar yapılmadı).
  notConfigured,

  /// Ağ / sunucu şu an erişilemiyor.
  unreachable,
}

/// Algılama katmanı soyutlaması. Cihaz içi model, renk süzgeci ve VLM aynı
/// arayüzü uygular; [HybridItemDetector] (2. alt modül) hangisinin
/// kullanılacağına karar verir.
abstract interface class ItemDetector {
  DetectorLayer get layer;

  DetectorAvailability get availability;

  /// Bu katman sorguyu tek başına karşılayabilir mi?
  bool canHandle(ItemQuery query);

  /// Karede hedefi arar. Hata fırlatmaz; sorunlar [ItemDetectionResult.error]
  /// ve [ItemDetectionResult.qualityIssue] ile döner.
  Future<ItemDetectionResult> detect(ItemQuery query, VisionFrame frame);

  Future<void> dispose();
}
