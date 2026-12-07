import '../models/depth_zone_summary.dart';
import '../models/detection_result.dart';
import '../models/obstacle_alert.dart';
import '../models/sensor_reading.dart';

/// YOLOv8n-OIV7 (601 sınıf) + MiDaS v2.1 Small Monoküler Derinlik +
/// ESP32 JSN-SR04T Ultrasonik Sensör Füzyonu + Öncelik Kuyruğu Karar Motoru.
///
/// Görme engelli güvenliği için 4 katmanlı koruma sağlar:
/// 1. **Yapısal Tehlike Önceliği:** Merdiven (`Stairs` + geometrik basamak
///    analizi), kapı, masa/tezgah, raf, tırabzan ve direkler en üst önceliktedir.
/// 2. **Sınıfsız Bilinmeyen Engel Koruması:** YOLO hiçbir sınıfı tanıyamasa bile
///    MiDaS derinlik haritası Sol/Orta/Sağ bölgede yaklaşan her katı kütleyi
///    "yakın nesne/engel" olarak bildirir (yanındaki masa, duvar, raf dahil).
/// 3. **Kısmi/Bilinmeyen YOLO Sınıfı Yedeği:** Sözlükte olmayan ama yakın/büyük
///    bir nesne tespit edilirse (vücut parçası/kıyafet alt etiketleri hariç)
///    "nesne" olarak kullanıcıya bildirilir.
/// 4. **ESP32 JSN-SR04T Cam/Şeffaf Engel Füzyonu:** Bağlıysa merkez mesafeyi
///    gerçek santimetreyle kalibre eder ve cam kapıları yakalar.
class DecisionEngine {
  DecisionEngine({
    this.criticalDistanceCm = 100,
    this.highDistanceCm = 250,
    this.mediumDistanceCm = 350,
    this.transparentObstacleThresholdCm = 120,
    this.stairConfidenceThreshold = 0.65,
    this.standardCooldown = const Duration(milliseconds: 3500),
    this.criticalCooldown = const Duration(milliseconds: 1200),
  });

  final int criticalDistanceCm;
  final int highDistanceCm;
  final int mediumDistanceCm;
  final int transparentObstacleThresholdCm;
  final double stairConfidenceThreshold;
  final Duration standardCooldown;
  final Duration criticalCooldown;

  final Map<String, DateTime> _lastSpokenByObject = <String, DateTime>{};
  DateTime? _lastTransparentAlertTime;
  DateTime? _lastStairAlertTime;
  DateTime? _lastUnknownDepthAlertTime;
  String? _lastSpokenAnnouncement;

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
    'traffic light': 'trafik ışığı',
    'trafik isigi': 'trafik ışığı',
    'traffic sign': 'tabela',
    'stop sign': 'dur tabelası',
    'dur tabelasi': 'dur tabelası',
    'fire hydrant': 'yangın musluğu',
    'yangin muslugu': 'yangın musluğu',
    'parking meter': 'parkmetre',
    'waste container': 'çöp kutusu',
    'barrel': 'varil',
    'tree': 'ağaç',
    'palm tree': 'ağaç',
    'plant': 'bitki',
    'houseplant': 'saksı bitkisi',
    'flowerpot': 'saksı',
    'potted plant': 'saksı bitkisi',
    'saksi bitkisi': 'saksı bitkisi',

    // --- GÜNLÜK EŞYALAR & ENGEL OLABİLECEK NESNELER ---
    'box': 'kutu',
    'carton': 'kutu',
    'suitcase': 'bavul',
    'luggage and bags': 'çanta',
    'bavul': 'bavul',
    'backpack': 'sırt çantası',
    'sirt cantasi': 'sırt çantası',
    'handbag': 'el çantası',
    'el cantasi': 'el çantası',
    'briefcase': 'çanta',
    'plastic bag': 'poşet',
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
  /// [speechChannelBusy] `true` ise (başka bir cümle konuşuluyorsa) acil olmayan
  /// nesnelerin bekleme süresi (cooldown) boşa yakılmaz; ses kanalı boşaldığı
  /// ilk karede kullanıcıya hemen bildirilir.
  ObstacleAlert? evaluate({
    required List<DetectionResult> detections,
    SensorReading? sensorReading,
    DepthZoneSummary? depthSummary,
    DateTime? now,
    bool speechChannelBusy = false,
  }) {
    final currentTime = now ?? DateTime.now();
    final hasFreshUltrasonic =
        sensorReading != null && sensorReading.isFresh(now: currentTime);
    final ultrasonicCm = hasFreshUltrasonic ? sensorReading.filteredCm : -1;

    // 1. Aday listesini oluştur (Bilinen sınıflar + güvenilir bilinmeyen YOLO nesneleri)
    final candidates = <_ScoredCandidate>[];

    for (final det in detections) {
      final isKnown = getDisplayLabel(det.label) != null;
      final isUnknownValid = !isKnown &&
          !det.isUnknownObstacle &&
          det.confidence >= 0.25 &&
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

      if (distanceCm <= 0 || distanceCm > mediumDistanceCm) continue;

      final isStairs = turkishLabel == 'merdiven';
      var urgency = _urgencyForDistance(distanceCm);
      // Merdiven tespit edildiğinde (3.5 metreye kadar bile olsa) en az YÜKSEK,
      // 1.8 metreden yakınsa ACİL öncelik ver.
      if (isStairs) {
        urgency = distanceCm <= 180 ? AlertUrgency.critical : AlertUrgency.high;
      }

      candidates.add(
        _ScoredCandidate(
          detection: det,
          turkishLabel: turkishLabel,
          distanceCm: distanceCm,
          urgency: urgency,
          isUltrasonicFused: useUltrasonic,
          isPriorityHazard: isStairs || turkishLabel == 'kapı',
        ),
      );
    }

    // 2. GEOMETRİK + DERİNLİK MERDİVEN KORUMASI:
    // YOLO henüz merdiven kutusu çizemese bile (ör. doğrudan aşağı bakarken)
    // basamak kenar + derinlik gradyan dedektörü yüksek güven veriyorsa ACİL uyar!
    final yoloAlreadySawStairs =
        candidates.any((c) => c.turkishLabel == 'merdiven');
    if (!yoloAlreadySawStairs &&
        depthSummary != null &&
        depthSummary.stairConfidence >= stairConfidenceThreshold) {
      final canSpeak = _lastStairAlertTime == null ||
          currentTime.difference(_lastStairAlertTime!) >=
              const Duration(milliseconds: 2500);
      String? msg;
      if (canSpeak) {
        _lastStairAlertTime = currentTime;
        msg = 'Dikkat! Önünde merdiven veya basamak var';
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

    // 3. ŞEFFAF ENGEL / KÖR NOKTA KORUMASI (ESP32 JSN-SR04T < 120 cm)
    final centerHasCameraCandidate = candidates.any(
      (c) =>
          c.detection.normalizedCenterX >= 0.30 &&
          c.detection.normalizedCenterX <= 0.70,
    );

    if (hasFreshUltrasonic &&
        ultrasonicCm <= transparentObstacleThresholdCm &&
        !centerHasCameraCandidate) {
      final urgency = _urgencyForDistance(ultrasonicCm);
      final allowSpeech = urgency == AlertUrgency.critical || !speechChannelBusy;
      final canSpeak = allowSpeech &&
          (_lastTransparentAlertTime == null ||
              currentTime.difference(_lastTransparentAlertTime!) >=
                  criticalCooldown);

      String? message;
      if (canSpeak) {
        _lastTransparentAlertTime = currentTime;
        final metersText = _formatMeters(ultrasonicCm);
        message = 'Dikkat! Önünde $metersText metrede engel var';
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

    // 4. Öncelik Kuyruğu Sıralaması (Tanınan YOLO nesneleri her zaman değerlendirilir):
    // 1) En yüksek tehlike seviyesi (critical > high > medium)
    // 2) Yapısal tehlike önceliği (merdiven / kapı)
    // 3) En yakın mesafe (cm)
    // 4) Kamerada en fazla alan kaplayan nesne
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

    // 5. SINIFSIZ MİDAS DERİNLİK ENGEL ADAYINI HESAPLA (henüz cooldown yakma):
    final depthFallback = depthSummary != null
        ? _evaluateUnknownDepthObstacle(
            depthSummary: depthSummary,
            yoloCandidates: candidates,
            now: currentTime,
            speechChannelBusy: speechChannelBusy,
          )
        : null;

    // 5a. YOLO hiçbir nesne görmediyse doğrudan MiDaS bilinmeyen engel uyarısını dön
    if (candidates.isEmpty) {
      if (depthFallback != null && depthFallback.shouldSpeak) {
        _lastUnknownDepthAlertTime = currentTime;
      }
      return depthFallback;
    }

    // 5b. YOLO'da kritik (<100 cm) bir engel yokken MiDaS acil çarpma (<100 cm)
    //     görüyorsa ve konuşmaya hazırsa öncelik ver; sessiz cooldown derinliği
    //     asla tanınan YOLO nesnesini bastırmaz!
    final hasCriticalYolo =
        candidates.any((c) => c.urgency == AlertUrgency.critical);
    if (depthFallback != null &&
        depthFallback.urgency == AlertUrgency.critical &&
        depthFallback.shouldSpeak &&
        !hasCriticalYolo) {
      _lastUnknownDepthAlertTime = currentTime;
      return depthFallback;
    }

    // 6. Konuşmaya hazır en yüksek öncelikli YOLO nesnesini seç:
    //    İlk nesne cooldown içindeyse sıradaki diğer tanınan nesneleri de (örn.
    //    soldaki masa ardından öndeki kapı veya sağdaki sandalye) kullanıcıya bildir.
    _ScoredCandidate? chosenForSpeech;
    String? spokenMessage;

    for (final candidate in candidates) {
      final urgency = candidate.urgency;
      if (urgency != AlertUrgency.critical && urgency != AlertUrgency.high) {
        continue;
      }
      if (speechChannelBusy && urgency != AlertUrgency.critical) {
        // Ses kanalı meşgulken normal anonsun cooldown'ını yakmadan bekle
        break;
      }

      final requiredCooldown =
          urgency == AlertUrgency.critical ? criticalCooldown : standardCooldown;
      final lastSpoken = _lastSpokenByObject[candidate.turkishLabel];
      final cooldownPassed = lastSpoken == null ||
          currentTime.difference(lastSpoken) >= requiredCooldown;
      if (!cooldownPassed) continue;

      final direction = candidate.detection.shortDirection;
      final metersText = _formatMeters(candidate.distanceCm);
      final prefix = urgency == AlertUrgency.critical ? 'Dikkat! ' : '';
      final candidateAnnouncement =
          '$prefix$direction, $metersText metrede ${candidate.turkishLabel}';

      final isDuplicateRecent =
          candidateAnnouncement == _lastSpokenAnnouncement &&
              lastSpoken != null &&
              currentTime.difference(lastSpoken) < requiredCooldown * 2;
      if (isDuplicateRecent) continue;

      chosenForSpeech = candidate;
      spokenMessage = candidateAnnouncement;
      _lastSpokenByObject[candidate.turkishLabel] = currentTime;
      _lastSpokenAnnouncement = candidateAnnouncement;
      break;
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

  /// [AudioCoordinator] konuşmayı meşguliyet nedeniyle elediyse, o uyarının
  /// boşa yanmış bekleme süresini (cooldown) geri alır; böylece ses kanalı
  /// boşaldığı an kullanıcıya mutlaka duyurulur.
  void rollbackSpoken(ObstacleAlert alert) {
    if (!alert.shouldSpeak) return;
    if (alert.isTransparentObstacleWarning) {
      _lastTransparentAlertTime = null;
    } else if (alert.objectLabel == 'yakın nesne') {
      _lastUnknownDepthAlertTime = null;
    } else if (alert.objectLabel == 'merdiven' &&
        alert.spokenMessage == 'Dikkat! Önünde merdiven veya basamak var') {
      _lastStairAlertTime = null;
    } else {
      _lastSpokenByObject.remove(alert.objectLabel);
      if (alert.spokenMessage == _lastSpokenAnnouncement) {
        _lastSpokenAnnouncement = null;
      }
    }
  }

  ObstacleAlert? _evaluateUnknownDepthObstacle({
    required DepthZoneSummary depthSummary,
    required List<_ScoredCandidate> yoloCandidates,
    required DateTime now,
    bool speechChannelBusy = false,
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

    // En yakın (en yüksek proximity) bölgeyi seç
    uncoveredClose.sort((a, b) => b.proximity.compareTo(a.proximity));
    final closest = uncoveredClose.first;

    final estimatedCm = _distanceFromDepthProximity(closest.proximity);
    final urgency =
        estimatedCm < criticalDistanceCm ? AlertUrgency.critical : AlertUrgency.high;

    final allowSpeech = urgency == AlertUrgency.critical || !speechChannelBusy;
    final canSpeak = allowSpeech &&
        (_lastUnknownDepthAlertTime == null ||
            now.difference(_lastUnknownDepthAlertTime!) >=
                const Duration(milliseconds: 2800));

    String? msg;
    if (canSpeak) {
      final prefix = urgency == AlertUrgency.critical ? 'Dikkat! ' : '';
      msg = '$prefix${closest.direction} yakın nesne var';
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

  /// IEEE-754 yuvarlama sapmasını (0.85 -> 0.8) önleyerek cm değerini metreye çevirir.
  static String _formatMeters(int distanceCm) {
    final tenths = (distanceCm / 10.0).round();
    return (tenths / 10.0).toStringAsFixed(1);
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
    _lastSpokenByObject.clear();
    _lastTransparentAlertTime = null;
    _lastStairAlertTime = null;
    _lastUnknownDepthAlertTime = null;
    _lastSpokenAnnouncement = null;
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
