import '../models/depth_zone_summary.dart';
import '../models/detection_result.dart';
import '../models/obstacle_alert.dart';
import '../models/sensor_reading.dart';
import 'scene_tracker.dart';
import 'text_cleaner.dart';

/// YOLOv8n-OIV7 (601 sınıf) + MiDaS v2.1 Small Monoküler Derinlik +
/// ESP32 JSN-SR04T Ultrasonik Sensör Füzyonu + Zamansal Sahne Takipçisi (`SceneTracker`)
/// + Öncelik Kuyruğu Karar Motoru.
///
/// Görme engelli güvenliği için hız ve kesinlik odaklı koruma sağlar:
/// 1. **Kesintisiz & Kısa Ön-Yüklemeli Uyarılar:** *"Dikkat, önünde masa, 0.8 metre. Sağ taraf açık."*
/// 2. **Durgunluk 3-Tekrar-Sonra-Bekle Kuralı:** Sabit durulan aynı nesneyi kullanıcı
///    duyamamış olabilir diye en fazla 3 kez tekrarlar, ardından hareket veya mesafe
///    değişikliği olana kadar sessizce bekler.
/// 3. **Yapısal Tehlike & Dış Mekan Koruması:** Merdiven, kapı, trafik ışığı rengi
///    (kırmızı/sarı/yeşil) ve yaya geçidi doğrudan kamera akışında algılanır.
/// 4. **Serbest Yol Rehberi & Sınıfsız Derinlik:** Ön kapalıysa açık yan koridoru söyler;
///    YOLO tanıyamasa bile MiDaS Sol/Orta/Sağ yakın kütleyi "yakın nesne" olarak bildirir.
class DecisionEngine {
  DecisionEngine({
    this.criticalDistanceCm = 100,
    this.highDistanceCm = 250,
    this.mediumDistanceCm = 350,
    this.transparentObstacleThresholdCm = 120,
    this.stairConfidenceThreshold = 0.86,
    this.crosswalkConfidenceThreshold = 0.65,
    this.standardCooldown = const Duration(milliseconds: 3500),
    this.criticalCooldown = const Duration(milliseconds: 2200),
    SceneTracker? tracker,
  }) : _tracker = tracker ?? SceneTracker();

  final int criticalDistanceCm;
  final int highDistanceCm;
  final int mediumDistanceCm;
  final int transparentObstacleThresholdCm;
  final double stairConfidenceThreshold;
  final double crosswalkConfidenceThreshold;
  final Duration standardCooldown;
  final Duration criticalCooldown;
  final SceneTracker _tracker;

  SceneTracker get tracker => _tracker;

  /// Open Images V7 (601 sınıf) + COCO etiketleri için görme engelli Türkçe sözlüğü.
  static const Map<String, String> validMeaningfulObjects = <String, String>{
    // --- YÜKSEK ÖNCELİKLİ YAPISAL ENGELLER (MERDİVEN, KAPI, KORKULUK) ---
    'stairs': 'merdiven',
    'staircase': 'merdiven',
    'merdiven': 'merdiven',
    'ladder': 'merdiven',
    'door': 'kapı',
    'door handle': 'kapı',
    'kapi': 'kapı',
    'kapı': 'kapı',
    'window': 'pencere',
    'pencere': 'pencere',
    'elevator': 'asansör',
    'asansör': 'asansör',
    'porch': 'korkuluk',
    'fence': 'korkuluk',
    'korkuluk': 'korkuluk',
    'pagar': 'korkuluk',

    // --- BİLAL GITHUB YOLO (BV40) ABSORBE EDİLEN DIŞ MEKAN TEHLİKELERİ ---
    'cukur': 'çukur',
    'çukur': 'çukur',
    'lubang': 'çukur',
    'su_birikintisi': 'su birikintisi',
    'su birikintisi': 'su birikintisi',
    'genangan air': 'su birikintisi',
    'bozuk_yol': 'bozuk yol',
    'bozuk yol': 'bozuk yol',
    'jalan rusak': 'bozuk yol',
    'su_kanali': 'su kanalı',
    'su kanali': 'su kanalı',
    'su kanalı': 'su kanalı',
    'selokan': 'su kanalı',
    'yaya_gecidi': 'yaya geçidi',
    'yaya gecidi': 'yaya geçidi',
    'yaya geçidi': 'yaya geçidi',
    'zebra cross': 'yaya geçidi',
    'bariyer': 'bariyer',
    'palang gerbang': 'bariyer',
    'yol_engeli': 'yol engeli',
    'yol engeli': 'yol engeli',
    'penghalang jalan': 'yol engeli',
    'el_arabasi': 'el arabası',
    'el arabasi': 'el arabası',
    'gerobak': 'el arabası',
    'engel': 'engel',
    'hambatan': 'engel',
    'yon_donus': 'yol dönüşü',
    'belokan kanan': 'sağa dönüş',
    'belokan kiri': 'sola dönüş',
    'tangga': 'merdiven',
    'pintu': 'kapı',
    'kursi': 'sandalye',
    'tiang': 'direk',
    'pohon': 'ağaç',
    'pot': 'saksı',
    'kotak sampah': 'çöp kutusu',
    'orang': 'insan',
    'mobil': 'araba',
    'motor': 'motosiklet',

    // --- MASA, TEZGAH, SANDALYE, TABURE, RAF, DOLAP ---
    'table': 'masa',
    'desk': 'masa',
    'countertop': 'tezgah',
    'coffee table': 'sehpa',
    'kitchen & dining room table': 'masa',
    'dining table': 'masa',
    'yemek masasi': 'masa',
    'masa': 'masa',
    'chair': 'sandalye',
    'office chair': 'sandalye',
    'sandalye': 'sandalye',
    'stool': 'tabure',
    'tabure': 'tabure',
    'couch': 'koltuk',
    'sofa': 'koltuk',
    'loveseat': 'koltuk',
    'sofa bed': 'koltuk',
    'studio couch': 'koltuk',
    'koltuk': 'koltuk',
    'bench': 'bank',
    'training bench': 'bank',
    'bank': 'bank',
    'shelf': 'raf',
    'bookcase': 'raf',
    'raf': 'raf',
    'cabinetry': 'dolap',
    'bathroom cabinet': 'dolap',
    'wardrobe': 'dolap',
    'chest of drawers': 'dolap',
    'drawer': 'dolap',
    'filing cabinet': 'dolap',
    'cupboard': 'dolap',
    'closet': 'dolap',
    'furniture': 'mobilya',
    'cat furniture': 'mobilya',
    'dolap': 'dolap',
    'bed': 'yatak',
    'infant bed': 'yatak',
    'yatak': 'yatak',
    'pillow': 'yastık',
    'nightstand': 'komodin',
    'mirror': 'ayna',
    'whiteboard': 'tahta',
    'billiard table': 'masa',

    // --- İNSANLAR & CANLILAR ---
    'person': 'insan',
    'man': 'insan',
    'woman': 'insan',
    'boy': 'insan',
    'girl': 'insan',
    'human body': 'insan',
    'insan': 'insan',
    'dog': 'köpek',
    'kopek': 'köpek',
    'köpek': 'köpek',
    'cat': 'kedi',
    'kedi': 'kedi',

    // --- ARAÇLAR & DIŞ MEKAN TRAFİK ENGELLERİ ---
    'car': 'araba',
    'taxi': 'araba',
    'limousine': 'araba',
    'land vehicle': 'araç',
    'vehicle': 'araç',
    'araba': 'araba',
    'motorcycle': 'motosiklet',
    'motosiklet': 'motosiklet',
    'bus': 'otobüs',
    'otobus': 'otobüs',
    'otobüs': 'otobüs',
    'truck': 'kamyon',
    'van': 'minibüs',
    'kamyon': 'kamyon',
    'bicycle': 'bisiklet',
    'bisiklet': 'bisiklet',
    'wheelchair': 'tekerlekli sandalye',
    'cart': 'el arabası',
    'street light': 'direk',
    'direk': 'direk',
    'traffic light': 'trafik ışığı',
    'trafik isigi': 'trafik ışığı',
    'trafik_isigi': 'trafik ışığı',
    'yaya_kirmizi': 'kırmızı yaya ışığı',
    'kirmizi yaya isigi': 'kırmızı yaya ışığı',
    'kırmızı yaya ışığı': 'kırmızı yaya ışığı',
    'yaya_yesil': 'yeşil yaya ışığı',
    'yesil yaya isigi': 'yeşil yaya ışığı',
    'yeşil yaya ışığı': 'yeşil yaya ışığı',
    'traffic sign': 'tabela',
    'stop sign': 'dur tabelası',
    'dur tabelasi': 'dur tabelası',
    'dur_tabelasi': 'dur tabelası',
    'fire hydrant': 'yangın musluğu',
    'yangin muslugu': 'yangın musluğu',
    'parking meter': 'parkmetre',
    'waste container': 'çöp kutusu',
    'cop_kutusu': 'çöp kutusu',
    'barrel': 'varil',
    'tree': 'ağaç',
    'palm tree': 'ağaç',
    'plant': 'bitki',
    'bitki_agac': 'ağaç',
    'houseplant': 'saksı bitkisi',
    'flowerpot': 'saksı',
    'potted plant': 'saksı bitkisi',
    'saksi bitkisi': 'saksı bitkisi',

    // --- GÜNLÜK EŞYALAR & ENGEL OLABİLECEK NESNELER ---
    'box': 'kutu',
    'carton': 'kutu',
    'kutu': 'kutu',
    'suitcase': 'bavul',
    'luggage and bags': 'çanta',
    'bavul': 'bavul',
    'backpack': 'sırt çantası',
    'sirt cantasi': 'sırt çantası',
    'handbag': 'el çantası',
    'el cantasi': 'el çantası',
    'briefcase': 'çanta',
    'plastic bag': 'poşet',
    'canta': 'çanta',
    'çanta': 'çanta',
    'umbrella': 'şemsiye',
    'semsiye': 'şemsiye',
    'bottle': 'şişe',
    'sise': 'şişe',
    'şişe': 'şişe',
    'cup': 'bardak',
    'coffee cup': 'bardak',
    'measuring cup': 'bardak',
    'mug': 'bardak',
    'bardak': 'bardak',
    'bowl': 'kase',
    'plate': 'tabak',
    'mobile phone': 'telefon',
    'cell phone': 'telefon',
    'telephone': 'telefon',
    'corded phone': 'telefon',
    'cep telefonu': 'telefon',
    'telefon': 'telefon',
    'tablet computer': 'tablet',
    'laptop': 'bilgisayar',
    'computer monitor': 'ekran',
    'ekran_cihaz': 'ekran',
    'dizustu bilgisayar': 'bilgisayar',
    'bilgisayar': 'bilgisayar',
    'television': 'televizyon',
    'tv': 'televizyon',
    'televizyon': 'televizyon',
    'keyboard': 'klavye',
    'computer keyboard': 'klavye',
    'klavye': 'klavye',
    'mouse': 'fare',
    'computer mouse': 'fare',
    'fare': 'fare',
    'headphones': 'kulaklık',
    'microphone': 'mikrofon',
    'flashlight': 'el feneri',
    'light switch': 'elektrik anahtarı',
    'book': 'kitap',
    'kitap': 'kitap',
    'refrigerator': 'buzdolabı',
    'buzdolabi': 'buzdolabı',
    'oven': 'fırın',
    'microwave oven': 'mikrodalga',
    'dishwasher': 'bulaşık makinesi',
    'washing machine': 'çamaşır makinesi',
    'home appliance': 'ev aleti',
    'kitchen appliance': 'mutfak aleti',
    'heater': 'ısıtıcı',
    'mechanical fan': 'vantilatör',
    'sink': 'lavabo',
    'lavabo': 'lavabo',
    'toilet': 'tuvalet',
    'clock': 'saat',
    'wall clock': 'duvar saati',
    'alarm clock': 'saat',
    'digital clock': 'saat',
    'saat': 'saat',
    'vase': 'vazo',
    'vazo': 'vazo',
    'scissors': 'makas',
    'makas': 'makas',
    'teddy bear': 'oyuncak ayı',
    'oyuncak ayi': 'oyuncak ayı',
    'tanımlanamayan nesne': 'yakın nesne',
    'tanımlanamayan engel': 'yakın engel',
  };

  /// İnsan vücut parçası, kıyafet veya arka plan alt-etiketleri:
  /// Bunlar gerçek bağımsız engel olmadığı için "tanımlanamayan nesne" olarak
  /// anons edilmez (ör. bir insanın gömleğini "nesne" sanmamak için).
  static const Set<String> _ignoredSubLabels = <String>{
    'clothing',
    'footwear',
    'shoe',
    'boot',
    'sandal',
    'trousers',
    'jeans',
    'shorts',
    'shirt',
    'jacket',
    'coat',
    'dress',
    'skirt',
    'hat',
    'glasses',
    'sunglasses',
    'human face',
    'human head',
    'human hair',
    'human eye',
    'human nose',
    'human mouth',
    'human ear',
    'human hand',
    'human arm',
    'human leg',
    'human foot',
    'human beard',
    'fashion accessory',
    'building',
    'house',
    'skyscraper',
    'tower',
    'poster',
    'picture frame',
    'window blind',
    'curtain',
    'lighting',
    'lamp',
    'ceiling fan',
    'chandelier',
    'wheel',
    'tire',
    'auto part',
    'vehicle registration plate',
    'window shade',
  };

  /// Normal iç mekan mobilyaları (geometrik sahte merdiven bastırma kontrolü için).
  static const Set<String> _indoorFurnitureLabels = <String>{
    'masa',
    'tezgah',
    'sehpa',
    'sandalye',
    'tabure',
    'koltuk',
    'yatak',
    'dolap',
    'raf',
    'ekran',
    'bilgisayar',
    'televizyon',
  };

  /// Sınıf bazlı hassasiyet-öncelikli minimum güven eşiği ve geometri doğrulaması.
  /// Özellikle `merdiven` için düşük güvenli (0.24..0.44) sahte pozitifleri ve
  /// tavanda asılı küçük hayalet kutuları eler; `depthSummary` güçlü geometrik
  /// merdiven doğrulaması (`>= 0.72`) verirse sınırda kalan gerçek merdiveni korur.
  bool meetsConfidenceThreshold(
    DetectionResult det, {
    DepthZoneSummary? depthSummary,
  }) {
    final mapped = getDisplayLabel(det.label);
    if (mapped == null) return true;

    if (mapped == 'merdiven') {
      // Gerçek yürünebilir merdiven yalnızca tavanın üst %35'inde yüzen ince şerit olamaz
      if (det.bottom < 0.36 || det.boxAreaRatio < 0.022) {
        return false;
      }
      final geoBoost =
          depthSummary != null && depthSummary.stairConfidence >= 0.72;
      final minConf = geoBoost ? 0.36 : 0.46;
      return det.confidence >= minConf;
    }

    if (mapped == 'kırmızı yaya ışığı' || mapped == 'yeşil yaya ışığı') {
      return det.confidence >= 0.38;
    }
    if (mapped == 'çukur' ||
        mapped == 'su kanalı' ||
        mapped == 'bozuk yol' ||
        mapped == 'su birikintisi' ||
        mapped == 'yaya geçidi' ||
        mapped == 'yol engeli' ||
        mapped == 'bariyer') {
      return det.confidence >= 0.36;
    }
    if (mapped == 'yol dönüşü' || mapped == 'engel') {
      return det.confidence >= 0.42;
    }
    if (mapped == 'kutu' || mapped == 'pencere' || mapped == 'korkuluk') {
      return det.confidence >= 0.34;
    }
    return det.confidence >= 0.28;
  }

  /// Ham etiketi anlamlı Türkçe nesne adına çevirir.
  ///
  /// [allowUnknownFallback] true ise sözlükte olmayan ama vücut/kıyafet/arka plan
  /// olmayan bağımsız bir nesne tespitini `"nesne"` olarak döndürür.
  String? getDisplayLabel(
    String rawLabel, {
    bool allowUnknownFallback = false,
  }) {
    final key = rawLabel.toLowerCase().trim();
    if (key.isEmpty) return null;

    final mapped = validMeaningfulObjects[key];
    if (mapped != null) return mapped;

    if (allowUnknownFallback && !_ignoredSubLabels.contains(key)) {
      return 'nesne';
    }
    return null;
  }

  /// Anlık YOLO tespitleri, MiDaS monoküler derinlik özeti ve ESP32 ultrasonik
  /// sensör okuması üzerinden en yüksek öncelikli [ObstacleAlert] çıktısını üretir.
  ///
  /// [speechChannelBusy] `true` ise (herhangi bir cümle konuşuluyorsa) HİÇBİR
  /// uyarının tekrar sayacı veya bekleme süresi yakılmaz; mevcut cümle %100
  /// bittiği ilk karede en güncel engel eksiksiz okunur.
  ///
  /// [criticalSpeechChannelBusy] yalnızca ACİL adaylar için geçerli meşguliyettir.
  /// Normal bir anons sürerken `false` olabilir; o zaman acil uyarı yine üretilir
  /// ve ses hakemi normal anonsu keserek onu okur. Verilmezse
  /// [speechChannelBusy] ile aynı kabul edilir.
  ///
  /// [isNewFrame] `false`: [detections] daha önce değerlendirilmiş bir kareden
  /// geliyor (yalnızca sensör ölçümü yeni); kare onayı ilerletilmez.
  ObstacleAlert? evaluate({
    required List<DetectionResult> detections,
    SensorReading? sensorReading,
    DepthZoneSummary? depthSummary,
    DateTime? now,
    bool speechChannelBusy = false,
    bool? criticalSpeechChannelBusy,
    bool isNewFrame = true,
  }) {
    final currentTime = now ?? DateTime.now();
    final criticalBusy = criticalSpeechChannelBusy ?? speechChannelBusy;
    bool busyFor(AlertUrgency urgency) =>
        urgency == AlertUrgency.critical ? criticalBusy : speechChannelBusy;
    final hasFreshUltrasonic =
        sensorReading != null && sensorReading.isFresh(now: currentTime);
    final ultrasonicCm = hasFreshUltrasonic ? sensorReading.filteredCm : -1;

    // 1. Ham adayları sınıf-duyarlı eşiklerle topla
    final rawCandidates =
        <({DetectionResult detection, String turkishLabel, int rawDistanceCm})>[];

    for (final det in detections) {
      final isKnown = getDisplayLabel(det.label) != null;
      if (isKnown &&
          !meetsConfidenceThreshold(det, depthSummary: depthSummary)) {
        continue;
      }
      final isUnknownValid = !isKnown &&
          !det.isUnknownObstacle &&
          det.confidence >= 0.30 &&
          (det.boxAreaRatio >= 0.035 || (det.depthProximity ?? 0.0) >= 0.65);

      final turkishLabel = getDisplayLabel(
        det.label,
        allowUnknownFallback: isUnknownValid,
      );
      if (turkishLabel == null) continue;

      final isCenterCone =
          det.normalizedCenterX >= 0.30 && det.normalizedCenterX <= 0.70;
      final useUltrasonic = isCenterCone && hasFreshUltrasonic;

      final distanceCm = useUltrasonic
          ? ultrasonicCm
          : estimateDistance(
              areaRatio: det.boxAreaRatio,
              depthProximity: det.depthProximity,
            );

      // Trafik ışığı ve kırmızı/yeşil yaya ışığı karşı kaldırımda uzak (küçük kutu) olsa da bildir!
      final isPedestrianLight = turkishLabel == 'kırmızı yaya ışığı' ||
          turkishLabel == 'yeşil yaya ışığı';
      final isTrafficLightWithColor =
          turkishLabel == 'trafik ışığı' && det.trafficLightColor != null;
      if (!isTrafficLightWithColor &&
          !isPedestrianLight &&
          (distanceCm <= 0 || distanceCm > mediumDistanceCm)) {
        continue;
      }

      rawCandidates.add((
        detection: det,
        turkishLabel: turkishLabel,
        rawDistanceCm: distanceCm.clamp(25, 450),
      ));
    }

    // 2. Zamansal doğrulama + çakışan etiket birleştirme + EMA mesafe yumuşatma
    final tracked = _tracker.updateAndFilter(
      rawCandidates: rawCandidates,
      now: currentTime,
      isNewFrame: isNewFrame,
    );

    final candidates = <_ScoredCandidate>[];
    for (final item in tracked) {
      final det = item.detection;
      final turkishLabel = item.turkishLabel;
      final isCenterCone =
          det.normalizedCenterX >= 0.30 && det.normalizedCenterX <= 0.70;
      final useUltrasonic = isCenterCone && hasFreshUltrasonic;
      final distanceCm = useUltrasonic ? ultrasonicCm : item.smoothedDistanceCm;

      final isStairs = turkishLabel == 'merdiven';
      final isGroundDropHazard = turkishLabel == 'çukur' ||
          turkishLabel == 'su kanalı' ||
          turkishLabel == 'bozuk yol';
      final isStreetBarrierHazard = turkishLabel == 'su birikintisi' ||
          turkishLabel == 'bariyer' ||
          turkishLabel == 'yol engeli';
      final isCrosswalk = turkishLabel == 'yaya geçidi';
      final isRedPedLight = turkishLabel == 'kırmızı yaya ışığı';
      final isGreenPedLight = turkishLabel == 'yeşil yaya ışığı';
      final isColoredTrafficLight =
          turkishLabel == 'trafik ışığı' && det.trafficLightColor != null;
      var urgency = _urgencyForDistance(distanceCm);
      if (isStairs || isGroundDropHazard) {
        urgency = distanceCm <= 180 ? AlertUrgency.critical : AlertUrgency.high;
      } else if (isStreetBarrierHazard) {
        urgency = distanceCm <= 150 ? AlertUrgency.critical : AlertUrgency.high;
      } else if (isCrosswalk) {
        urgency = AlertUrgency.high;
      } else if (isRedPedLight) {
        urgency = AlertUrgency.critical;
      } else if (isGreenPedLight) {
        urgency = AlertUrgency.high;
      } else if (isColoredTrafficLight) {
        urgency = det.trafficLightColor == 'red'
            ? AlertUrgency.critical
            : AlertUrgency.high;
      }

      candidates.add(
        _ScoredCandidate(
          detection: det,
          turkishLabel: turkishLabel,
          distanceCm: distanceCm,
          urgency: urgency,
          isUltrasonicFused: useUltrasonic,
          isPriorityHazard: isStairs ||
              isGroundDropHazard ||
              isStreetBarrierHazard ||
              isCrosswalk ||
              isRedPedLight ||
              isGreenPedLight ||
              turkishLabel == 'kapı' ||
              isColoredTrafficLight,
        ),
      );
    }

    // 3. GEOMETRİK + DERİNLİK MERDİVEN KORUMASI (Yalnızca çok yüksek 3-kare onaylı skorda
    //    ve ortada normal oda mobilyası yokken çalışır -> normal zemin/raf/jaluzi sahte alarmı = 0)
    final yoloAlreadySawStairs =
        candidates.any((c) => c.turkishLabel == 'merdiven');
    final centerHasIndoorFurniture = candidates.any(
      (c) =>
          _indoorFurnitureLabels.contains(c.turkishLabel) &&
          c.detection.normalizedCenterX >= 0.22 &&
          c.detection.normalizedCenterX <= 0.78,
    );
    if (!yoloAlreadySawStairs &&
        !centerHasIndoorFurniture &&
        depthSummary != null &&
        depthSummary.stairConfidence >= stairConfidenceThreshold) {
      const stairKey = '__geo_stairs__';
      String? msg;
      if (!busyFor(AlertUrgency.critical) &&
          _tracker.canAnnounce(
            objectKey: stairKey,
            direction: 'Önünde',
            distanceCm: 95,
            cooldown: const Duration(milliseconds: 2600),
            now: currentTime,
          )) {
        _tracker.recordSpoken(
          objectKey: stairKey,
          direction: 'Önünde',
          distanceCm: 95,
          now: currentTime,
        );
        msg = 'Dikkat, önünde merdiven var.';
      } else {
        _tracker.markSeen(stairKey, currentTime);
      }
      return ObstacleAlert(
        objectLabel: 'merdiven',
        distanceCm: 95,
        azimuth: 0.0,
        directionText: 'Önünde',
        urgency: AlertUrgency.critical,
        shouldSpeak: msg != null,
        shouldVibrate: true,
        shouldPlaySonar: true,
        isUltrasonicFused: false,
        isTransparentObstacleWarning: false,
        spokenMessage: msg,
      );
    }

    // 4. ŞEFFAF ENGEL / KÖR NOKTA KORUMASI (ESP32 JSN-SR04T < 120 cm)
    final centerHasCameraCandidate = candidates.any(
      (c) =>
          c.detection.normalizedCenterX >= 0.30 &&
          c.detection.normalizedCenterX <= 0.70,
    );

    if (hasFreshUltrasonic &&
        ultrasonicCm <= transparentObstacleThresholdCm &&
        !centerHasCameraCandidate) {
      const transparentKey = '__transparent_obstacle__';
      _tracker.markSeen(transparentKey, currentTime);
      final urgency = _urgencyForDistance(ultrasonicCm);

      String? message;
      if (!busyFor(urgency) &&
          _tracker.canAnnounce(
            objectKey: transparentKey,
            direction: 'Önünde',
            distanceCm: ultrasonicCm,
            cooldown: criticalCooldown,
            now: currentTime,
          )) {
        _tracker.recordSpoken(
          objectKey: transparentKey,
          direction: 'Önünde',
          distanceCm: ultrasonicCm,
          now: currentTime,
        );
        final distText = formatTurkishDistance(ultrasonicCm);
        final sideHint = depthSummary?.sideClearanceHint;
        message = sideHint != null
            ? 'Dikkat, önünde engel, $distText. $sideHint'
            : 'Dikkat, önünde engel, $distText.';
      }

      return ObstacleAlert(
        objectLabel: 'şeffaf veya yakın engel',
        distanceCm: ultrasonicCm,
        azimuth: 0.0,
        directionText: 'Önünde',
        urgency: urgency,
        shouldSpeak: message != null,
        shouldVibrate: urgency == AlertUrgency.critical,
        shouldPlaySonar: true,
        isUltrasonicFused: true,
        isTransparentObstacleWarning: true,
        spokenMessage: message,
      );
    }

    // 5. Öncelik Kuyruğu Sıralaması:
    candidates.sort((a, b) {
      final urgencyCmp = b.urgency.weight.compareTo(a.urgency.weight);
      if (urgencyCmp != 0) return urgencyCmp;
      if (a.isPriorityHazard != b.isPriorityHazard) {
        return a.isPriorityHazard ? -1 : 1;
      }
      final distCmp = a.distanceCm.compareTo(b.distanceCm);
      if (distCmp != 0) return distCmp;
      return b.detection.boxAreaRatio.compareTo(a.detection.boxAreaRatio);
    });

    // 6. SINIFSIZ MİDAS DERİNLİK ENGEL ADAYI (henüz sayacı artırma)
    final depthFallback = depthSummary != null
        ? _evaluateUnknownDepthObstacle(
            depthSummary: depthSummary,
            yoloCandidates: candidates,
            now: currentTime,
            speechChannelBusy: speechChannelBusy,
            criticalSpeechChannelBusy: criticalBusy,
          )
        : null;

    // 6a. YOLO hiçbir nesne görmediyse: önce MiDaS yakın engel, yoksa yaya geçidi kontrolü
    if (candidates.isEmpty) {
      if (depthFallback != null) {
        if (depthFallback.shouldSpeak) {
          _tracker.recordSpoken(
            objectKey: '__depth_${depthFallback.directionText}__',
            direction: depthFallback.directionText,
            distanceCm: depthFallback.distanceCm,
            now: currentTime,
          );
        }
        return depthFallback;
      }
      return _evaluateCrosswalk(depthSummary, currentTime, speechChannelBusy);
    }

    // 6b. YOLO'da kritik (<100 cm) engel yokken MiDaS acil (<100 cm) çarpma görüyorsa
    final hasCriticalYolo =
        candidates.any((c) => c.urgency == AlertUrgency.critical);
    if (depthFallback != null &&
        depthFallback.urgency == AlertUrgency.critical &&
        depthFallback.shouldSpeak &&
        !hasCriticalYolo) {
      _tracker.recordSpoken(
        objectKey: '__depth_${depthFallback.directionText}__',
        direction: depthFallback.directionText,
        distanceCm: depthFallback.distanceCm,
        now: currentTime,
      );
      return depthFallback;
    }

    // 7. Konuşmaya hazır en yüksek öncelikli YOLO nesnesini seç (3-tekrar-sonra-bekle kuralı!)
    _ScoredCandidate? chosenForSpeech;
    String? spokenMessage;

    if (!speechChannelBusy || !criticalBusy) {
      for (final candidate in candidates) {
        final urgency = candidate.urgency;
        if (urgency != AlertUrgency.critical && urgency != AlertUrgency.high) {
          continue;
        }
        // Normal anons sürerken yalnızca acil adaylar konuşmaya aday olur.
        if (busyFor(urgency)) continue;

        final direction = candidate.detection.shortDirection;
        final requiredCooldown =
            urgency == AlertUrgency.critical ? criticalCooldown : standardCooldown;
        final objectKey = candidate.turkishLabel == 'trafik ışığı' &&
                candidate.detection.trafficLightColor != null
            ? 'trafik_isigi_${candidate.detection.trafficLightColor}'
            : candidate.turkishLabel;

        if (!_tracker.canAnnounce(
          objectKey: objectKey,
          direction: direction,
          distanceCm: candidate.distanceCm,
          cooldown: requiredCooldown,
          now: currentTime,
        )) {
          continue;
        }

        spokenMessage = _buildConciseAnnouncement(
          candidate: candidate,
          depthSummary: depthSummary,
        );
        chosenForSpeech = candidate;
        _tracker.recordSpoken(
          objectKey: objectKey,
          direction: direction,
          distanceCm: candidate.distanceCm,
          now: currentTime,
        );
        break;
      }
    }

    // Kadrajda görünmeye devam eden tüm adayları güncelle (yok olup dönme takibi için)
    for (final c in candidates) {
      _tracker.markSeen(c.turkishLabel, currentTime);
    }

    // Eğer hiçbir YOLO adayı konuşmayacaksa ve önde yaya geçidi varsa bildir
    if (spokenMessage == null) {
      final crosswalk =
          _evaluateCrosswalk(depthSummary, currentTime, speechChannelBusy);
      if (crosswalk != null && crosswalk.shouldSpeak) {
        return crosswalk;
      }
    }

    final selected = chosenForSpeech ?? candidates.first;
    final selectedDirection = selected.detection.shortDirection;
    final selectedUrgency = selected.urgency;

    return ObstacleAlert(
      objectLabel: selected.turkishLabel,
      distanceCm: selected.distanceCm,
      azimuth: selected.detection.azimuth,
      directionText: selectedDirection,
      urgency: selectedUrgency,
      shouldSpeak: spokenMessage != null,
      shouldVibrate: selectedUrgency == AlertUrgency.critical,
      shouldPlaySonar: selectedUrgency != AlertUrgency.low,
      isUltrasonicFused: selected.isUltrasonicFused,
      isTransparentObstacleWarning: false,
      spokenMessage: spokenMessage,
    );
  }

  /// Hızlı, kısa ve ön-yüklemeli normal seyir Türkçe anonsu üretir:
  /// - Merdiven: `"Dikkat, önünde merdiven!"`
  /// - Trafik ışığı: `"Karşıda kırmızı ışık, bekle."`
  /// - Yakın/normal engel: `"Dikkat, önünde masa, 0.8 metre. Sağ taraf açık."`
  String _buildConciseAnnouncement({
    required _ScoredCandidate candidate,
    required DepthZoneSummary? depthSummary,
  }) {
    final det = candidate.detection;
    final label = candidate.turkishLabel;
    final direction = det.shortDirection;

    // Kırmızı / Yeşil Yaya Trafik Işığı (Yaya öncelikli — araç ışığıyla asla karıştırılmaz!)
    if (label == 'kırmızı yaya ışığı') {
      return 'Yaya ışığı kırmızı, bekle!';
    }
    // Yeşilde geçiş izni verilmez: model yanılabilir, dönen araç olabilir.
    if (label == 'yeşil yaya ışığı') {
      return 'Yaya ışığı yeşil görünüyor. Geçmeden önce trafiği dinle.';
    }

    // Araç trafik ışığı rengi (araç yeşilinde kör kullanıcıyı yola sokmamak için açıkça "araç ışığı" der)
    if (label == 'trafik ışığı' && det.trafficLightColor != null) {
      switch (det.trafficLightColor) {
        case 'red':
          return 'Karşıda kırmızı ışık, bekle.';
        case 'green':
          return 'Karşıda araç ışığı yeşil.';
        case 'yellow':
          return 'Karşıda sarı ışık, dikkat.';
      }
    }

    // Merdiven acil uyarısı
    if (label == 'merdiven' && candidate.urgency == AlertUrgency.critical) {
      return 'Dikkat, ${direction.toLowerCase()} merdiven!';
    }

    final distText = formatTurkishDistance(candidate.distanceCm);
    final vertical = det.verticalHint;
    final locationPart = vertical != null ? '$direction $vertical' : direction;
    final prefix = candidate.urgency == AlertUrgency.critical ? 'Dikkat, ' : '';
    final locFormatted = prefix.isNotEmpty
        ? locationPart.toLowerCase()
        : locationPart;

    // Serbest Yol Rehberi (#1): Önümüz yakında kapalıysa yürümeye açık yan tarafı hemen ekle
    final isFrontBlocked = direction == 'Önünde' && candidate.distanceCm <= 150;
    final sideHint = isFrontBlocked ? depthSummary?.sideClearanceHint : null;

    if (sideHint != null) {
      return '$prefix$locFormatted $label, $distText. $sideHint';
    }
    return '$prefix$locFormatted $label, $distText.';
  }

  ObstacleAlert? _evaluateCrosswalk(
    DepthZoneSummary? depthSummary,
    DateTime now,
    bool speechChannelBusy,
  ) {
    if (depthSummary == null ||
        depthSummary.crosswalkConfidence < crosswalkConfidenceThreshold) {
      return null;
    }
    const key = '__crosswalk__';
    _tracker.markSeen(key, now);
    String? msg;
    if (!speechChannelBusy &&
        _tracker.canAnnounce(
          objectKey: key,
          direction: 'Önünde',
          distanceCm: 150,
          cooldown: const Duration(seconds: 5),
          now: now,
        )) {
      _tracker.recordSpoken(
        objectKey: key,
        direction: 'Önünde',
        distanceCm: 150,
        now: now,
      );
      msg = 'Önünde yaya geçidi var.';
    }
    return ObstacleAlert(
      objectLabel: 'yaya geçidi',
      distanceCm: 150,
      azimuth: 0.0,
      directionText: 'Önünde',
      urgency: AlertUrgency.high,
      shouldSpeak: msg != null,
      shouldVibrate: false,
      shouldPlaySonar: false,
      isUltrasonicFused: false,
      isTransparentObstacleWarning: false,
      spokenMessage: msg,
    );
  }

  /// **%100 Çevrimdışı Detaylı Çevre Tarifi (#2):**
  /// Harici bulut/VLM API'sine ihtiyaç duymadan YOLO 601-sınıf + saat yönü +
  /// dikey konum (`yerde`/`üstte`) + MiDaS açık koridor + OCR + GPS bilgisini
  /// akıcı Türkçe paragraf olarak özetler.
  ///
  /// [sceneAvailable] `false` ise (kamera/analiz durmuş) veya mercek kapalıysa
  /// "engel yok" ya da "yol açık" denmez; görülmediği açıkça söylenir.
  String buildDetailedSceneDescription({
    required List<DetectionResult> detections,
    DepthZoneSummary? depthSummary,
    SensorReading? sensorReading,
    String? ocrRawText,
    String? currentAddress,
    DateTime? now,
    bool includeAddress = false,
    bool sceneAvailable = true,
  }) {
    final currentTime = now ?? DateTime.now();
    final hasSensor =
        sensorReading != null && sensorReading.isFresh(now: currentTime);
    final parts = <String>[];

    final blindReason = cannotSeeReason(
      sceneAvailable: sceneAvailable,
      depthSummary: depthSummary,
    );
    if (blindReason != null) {
      parts.add(blindReason);
      if (hasSensor && sensorReading.filteredCm <= 150) {
        parts.add(
          'Sensör tam önünde ${sensorReading.meters.toStringAsFixed(1)} metrede bir engel algılıyor.',
        );
      }
      if (includeAddress &&
          currentAddress != null &&
          currentAddress.trim().isNotEmpty) {
        parts.add('Konumun: $currentAddress.');
      }
      return parts.join(' ');
    }
    final isDark = depthSummary?.isDarkEnvironment ?? false;
    if (isDark) parts.add('Ortam karanlık, çevreyi net göremiyorum.');

    // 1. Acil merdiven / yaya geçidi / trafik ışığı özeti
    if (depthSummary != null &&
        depthSummary.stairConfidence >= stairConfidenceThreshold &&
        !detections.any((d) => getDisplayLabel(d.label) == 'merdiven')) {
      parts.add('Dikkat, tam önünde merdiven görünüyor.');
    }

    // 2. Anlamlı nesneleri tekilleştirip en yakından uzağa saat yönüyle listele
    final rawItems = nearestObjects(
      detections: detections,
      depthSummary: depthSummary,
      sensorReading: sensorReading,
      now: currentTime,
    );
    final seenLabelDir = <String>{};
    final describedObjects = <String>[];
    for (final item in rawItems) {
      final key = '${item.label}|${item.det.shortDirection}';
      if (!seenLabelDir.add(key)) continue;

      if (item.label == 'trafik ışığı' && item.det.trafficLightColor != null) {
        final cTr = switch (item.det.trafficLightColor) {
          'red' => 'kırmızı',
          'green' => 'yeşil',
          'yellow' => 'sarı',
          _ => '',
        };
        if (cTr.isNotEmpty) {
          describedObjects.add('${item.det.clockDirection} $cTr trafik ışığı');
          continue;
        }
      }

      final distText = formatTurkishDistance(item.distCm);
      final vHint = item.det.verticalHint;
      final vPart = vHint != null ? ' $vHint' : '';
      describedObjects.add(
        '${item.det.clockDirection}$vPart $distText mesafede ${item.label}',
      );
      if (describedObjects.length >= 4) break;
    }

    if (describedObjects.isNotEmpty) {
      parts.add('Çevrende ${describedObjects.join(', ')} var.');
    } else if (hasSensor && sensorReading.filteredCm <= 150) {
      parts.add(
        'Kamera nesne seçemedi ama sensör tam önünde ${sensorReading.meters.toStringAsFixed(1)} metrede bir engel algılıyor. Cam kapı veya duvar olabilir.',
      );
    } else if (depthSummary != null &&
        (depthSummary.hasCloseCenter ||
            depthSummary.hasCloseLeft ||
            depthSummary.hasCloseRight)) {
      final closeSides = <String>[];
      if (depthSummary.hasCloseCenter) closeSides.add('önünde');
      if (depthSummary.hasCloseLeft) closeSides.add('solunda');
      if (depthSummary.hasCloseRight) closeSides.add('sağında');
      parts.add(
        '${closeSides.join(' ve ')} tanımlanamayan yakın bir katı engel bulunuyor.',
      );
    } else {
      parts.add(
        isDark
            ? 'Seçebildiğim bir engel yok ama emin olamam.'
            : 'Önünde belirgin bir engel görünmüyor.',
      );
    }

    // 3. Yaya geçidi + Serbest Yol / Açık Koridor Rehberi (#1)
    if (depthSummary != null) {
      if (depthSummary.crosswalkConfidence >= crosswalkConfidenceThreshold) {
        parts.add('Zeminde yaya geçidi çizgileri görünüyor.');
      }
      // Yakında bir engel sayılmışken veya karanlıkta "ön taraf açık" denmez.
      final frontOccupied = rawItems.any(
            (i) =>
                i.distCm <= 200 &&
                i.det.normalizedCenterX >= 0.30 &&
                i.det.normalizedCenterX <= 0.70,
          ) ||
          (hasSensor && sensorReading.filteredCm <= 200);
      switch (isDark ? 'unknown' : depthSummary.openDirection) {
        case 'center':
          if (!frontOccupied) parts.add('Ön taraf açık görünüyor.');
          break;
        case 'right':
          parts.add('Önün dar veya kapalı, sağ taraf açık görünüyor.');
          break;
        case 'left':
          parts.add('Önün dar veya kapalı, sol taraf açık görünüyor.');
          break;
        case 'none':
          parts.add('Önün ve yanların kapalı, yavaş ilerle.');
          break;
      }
    }

    // 4. Canlı OCR metin özeti (varsa)
    if (ocrRawText != null && ocrRawText.trim().isNotEmpty) {
      final cleanText = TextCleaner.cleanAndValidate(ocrRawText);
      if (cleanText != null && cleanText.length >= 3) {
        final snippet =
            cleanText.length > 60 ? '${cleanText.substring(0, 60)}...' : cleanText;
        parts.add('Görüş alanında şu yazı var: $snippet.');
      }
    }

    // 5. İstenirse GPS adres bilgisi
    if (includeAddress &&
        currentAddress != null &&
        currentAddress.trim().isNotEmpty) {
      parts.add('Konumun: $currentAddress.');
    }

    return parts.join(' ');
  }

  /// Kamera şu an güvenilir görmüyorsa söylenecek cümle, görüyorsa `null`.
  static String? cannotSeeReason({
    required bool sceneAvailable,
    DepthZoneSummary? depthSummary,
  }) {
    if (!sceneAvailable) {
      return 'Kamera şu an çevreyi göremiyor, önünün açık olup olmadığını söyleyemem.';
    }
    if (depthSummary?.isLensLikelyBlocked ?? false) {
      return 'Kamera önü kapalı görünüyor, çevreyi göremiyorum. Elini veya kılıfı kontrol et.';
    }
    return null;
  }

  /// Kadrajdaki anlamlı nesneler, en yakından uzağa. Durumsuzdur: uyarıların
  /// tekrar sayacına ve bekleme süresine dokunmaz (kullanıcı sorularında güvenli).
  List<({DetectionResult det, String label, int distCm})> nearestObjects({
    required List<DetectionResult> detections,
    DepthZoneSummary? depthSummary,
    SensorReading? sensorReading,
    DateTime? now,
  }) {
    final hasSensor =
        sensorReading != null && sensorReading.isFresh(now: now ?? DateTime.now());
    final items = <({DetectionResult det, String label, int distCm})>[];
    for (final det in detections) {
      final isKnown = getDisplayLabel(det.label) != null;
      // Uyarı olarak söylenmeyecek kadar zayıf tespit özette de söylenmez.
      if (isKnown &&
          !meetsConfidenceThreshold(det, depthSummary: depthSummary)) {
        continue;
      }
      final label = getDisplayLabel(
        det.label,
        allowUnknownFallback: !isKnown &&
            !det.isUnknownObstacle &&
            det.confidence >= 0.28 &&
            det.boxAreaRatio >= 0.04,
      );
      if (label == null) continue;
      final isCenter =
          det.normalizedCenterX >= 0.30 && det.normalizedCenterX <= 0.70;
      final distCm = (isCenter && hasSensor)
          ? sensorReading.filteredCm
          : estimateDistance(
              areaRatio: det.boxAreaRatio,
              depthProximity: det.depthProximity,
            );
      items.add((det: det, label: label, distCm: distCm));
    }
    items.sort((a, b) => a.distCm.compareTo(b.distCm));
    return items;
  }

  /// [AudioCoordinator] konuşmayı meşguliyet nedeniyle elediyse, o uyarının
  /// boşa yanmış tekrar sayacını geri alır; kanal açılınca anında yeniden konuşur.
  void rollbackSpoken(ObstacleAlert alert) {
    if (!alert.shouldSpeak) return;
    if (alert.isTransparentObstacleWarning) {
      _tracker.rollbackSpoken('__transparent_obstacle__');
    } else if (alert.objectLabel == 'yakın nesne') {
      _tracker.rollbackSpoken('__depth_${alert.directionText}__');
    } else if (alert.objectLabel == 'yaya geçidi') {
      // Geometrik algılama ile YOLO'nun gördüğü yaya geçidi ayrı sayılır.
      _tracker.rollbackSpoken(
        alert.spokenMessage == 'Önünde yaya geçidi var.'
            ? '__crosswalk__'
            : alert.objectLabel,
      );
    } else if (alert.objectLabel == 'merdiven' &&
        alert.spokenMessage == 'Dikkat, önünde merdiven var.') {
      _tracker.rollbackSpoken('__geo_stairs__');
    } else if (alert.objectLabel != 'trafik ışığı') {
      _tracker.rollbackSpoken(alert.objectLabel);
    } else {
      _tracker.rollbackSpoken(alert.objectLabel);
      _tracker.rollbackSpoken('trafik_isigi_red');
      _tracker.rollbackSpoken('trafik_isigi_green');
      _tracker.rollbackSpoken('trafik_isigi_yellow');
    }
  }

  ObstacleAlert? _evaluateUnknownDepthObstacle({
    required DepthZoneSummary depthSummary,
    required List<_ScoredCandidate> yoloCandidates,
    required DateTime now,
    bool speechChannelBusy = false,
    bool? criticalSpeechChannelBusy,
  }) {
    final zones = <({
      String direction,
      double azimuth,
      double proximity,
      bool isClose,
      bool coveredByYolo,
    })>[
      (
        direction: 'Önünde',
        azimuth: 0.0,
        proximity: depthSummary.centerProximity,
        isClose: depthSummary.hasCloseCenter,
        coveredByYolo: yoloCandidates.any(
          (c) =>
              c.detection.normalizedCenterX >= 0.33 &&
              c.detection.normalizedCenterX <= 0.66,
        ),
      ),
      (
        direction: 'Solunda',
        azimuth: -0.72,
        proximity: depthSummary.leftProximity,
        isClose: depthSummary.hasCloseLeft,
        coveredByYolo:
            yoloCandidates.any((c) => c.detection.normalizedCenterX < 0.33),
      ),
      (
        direction: 'Sağında',
        azimuth: 0.72,
        proximity: depthSummary.rightProximity,
        isClose: depthSummary.hasCloseRight,
        coveredByYolo:
            yoloCandidates.any((c) => c.detection.normalizedCenterX > 0.66),
      ),
    ];

    final uncoveredClose =
        zones.where((z) => z.isClose && !z.coveredByYolo).toList();
    if (uncoveredClose.isEmpty) return null;

    uncoveredClose.sort((a, b) => b.proximity.compareTo(a.proximity));
    final closest = uncoveredClose.first;

    final estimatedCm = _distanceFromDepthProximity(closest.proximity);
    // MiDaS yalnız çok belirgin yakınlıkta (`>= 0.85` -> <100 cm) acil olur
    final urgency = closest.proximity >= 0.85
        ? AlertUrgency.critical
        : AlertUrgency.high;

    final depthKey = '__depth_${closest.direction}__';
    _tracker.markSeen(depthKey, now);

    final channelBusy = urgency == AlertUrgency.critical
        ? (criticalSpeechChannelBusy ?? speechChannelBusy)
        : speechChannelBusy;
    final canSpeak = !channelBusy &&
        _tracker.canAnnounce(
          objectKey: depthKey,
          direction: closest.direction,
          distanceCm: estimatedCm,
          cooldown: const Duration(milliseconds: 3000),
          now: now,
        );

    String? msg;
    if (canSpeak) {
      final prefix = urgency == AlertUrgency.critical ? 'Dikkat, ' : '';
      final dirPart =
          prefix.isNotEmpty ? closest.direction.toLowerCase() : closest.direction;
      final sideHint = closest.direction == 'Önünde'
          ? depthSummary.sideClearanceHint
          : null;
      msg = sideHint != null
          ? '$prefix$dirPart yakın nesne var. $sideHint'
          : '$prefix$dirPart yakın nesne var.';
    }

    return ObstacleAlert(
      objectLabel: 'yakın nesne',
      distanceCm: estimatedCm,
      azimuth: closest.azimuth,
      directionText: closest.direction,
      urgency: urgency,
      shouldSpeak: msg != null,
      shouldVibrate: urgency == AlertUrgency.critical,
      shouldPlaySonar: true,
      isUltrasonicFused: false,
      isTransparentObstacleWarning: false,
      spokenMessage: msg,
    );
  }

  AlertUrgency _urgencyForDistance(int distanceCm) {
    if (distanceCm < criticalDistanceCm) return AlertUrgency.critical;
    if (distanceCm <= highDistanceCm) return AlertUrgency.high;
    if (distanceCm <= mediumDistanceCm) return AlertUrgency.medium;
    return AlertUrgency.low;
  }

  /// Doğal ve kısa Türkçe mesafe biçimlendirmesi (`0.9 metre`, `1 metre`, `1.5 metre`).
  static String formatTurkishDistance(int distanceCm) {
    final tenths = (distanceCm / 10.0).round();
    if (tenths % 10 == 0) {
      return '${tenths ~/ 10} metre';
    }
    return '${(tenths / 10.0).toStringAsFixed(1)} metre';
  }

  /// MiDaS monoküler derinlik yakınlığı mevcutsa kutu alanıyla harmanlayarak
  /// çok daha gerçekçi mesafe tahmini üretir (yakın masa/raf kenarlarını kaçırmaz).
  static int estimateDistance({
    required double areaRatio,
    double? depthProximity,
  }) {
    final boxCm = estimateDistanceFromBox(areaRatio);
    if (depthProximity == null || depthProximity <= 0.0) {
      return boxCm;
    }
    final depthCm = _distanceFromDepthProximity(depthProximity);
    // Güvenlik odaklı füzyon: yakındaki nesnede daha temkinli (yakın) tahmine ağırlık ver
    if (depthProximity >= 0.78) {
      return ((depthCm * 0.7) + (boxCm * 0.3)).round();
    }
    return ((depthCm * 0.55) + (boxCm * 0.45)).round();
  }

  static int _distanceFromDepthProximity(double proximity) {
    final p = proximity.clamp(0.0, 1.0);
    if (p >= 0.88) return 65;
    if (p >= 0.78) return 95;
    if (p >= 0.65) return 145;
    if (p >= 0.50) return 210;
    if (p >= 0.35) return 280;
    return 350;
  }

  /// Ultrasonik ve derinlik verisi yokken sınırlayıcı kutu alan oranından yaklaşık mesafe (cm).
  static int estimateDistanceFromBox(double areaRatio) {
    if (areaRatio > 0.35) return 55;
    if (areaRatio > 0.18) return 90;
    if (areaRatio > 0.08) return 140;
    if (areaRatio > 0.03) return 185;
    if (areaRatio > 0.012) return 280;
    return 360;
  }

  void resetCooldowns() {
    _tracker.reset();
  }
}

class _ScoredCandidate {
  const _ScoredCandidate({
    required this.detection,
    required this.turkishLabel,
    required this.distanceCm,
    required this.urgency,
    required this.isUltrasonicFused,
    this.isPriorityHazard = false,
  });

  final DetectionResult detection;
  final String turkishLabel;
  final int distanceCm;
  final AlertUrgency urgency;
  final bool isUltrasonicFused;
  final bool isPriorityHazard;
}
