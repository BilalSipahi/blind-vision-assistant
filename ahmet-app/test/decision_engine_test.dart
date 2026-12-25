import 'package:blindvision/core/engines/decision_engine.dart';
import 'package:blindvision/core/models/depth_zone_summary.dart';
import 'package:blindvision/core/models/detection_result.dart';
import 'package:blindvision/core/models/obstacle_alert.dart';
import 'package:blindvision/core/models/sensor_reading.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('DecisionEngine (YOLO + JSN-SR04T Füzyonu & Öncelik Kuyruğu)', () {
    test('merkezdeki nesne için kutu tahmini yerine gerçek JSN-SR04T mesafesini kullanır', () {
      final engine = DecisionEngine();
      final now = DateTime(2026, 12, 5, 15, 0, 0);

      final chairCenter = DetectionResult.fromCenter(
        label: 'sandalye',
        confidence: 0.85,
        cx: 0.50,
        cy: 0.55,
        w: 0.20,
        h: 0.25,
      );

      final ultrasonic = SensorReading(
        rawCm: 85,
        filteredCm: 85,
        source: SensorSource.usbSerial,
        timestamp: now,
      );

      final alert = engine.evaluate(
        detections: <DetectionResult>[chairCenter],
        sensorReading: ultrasonic,
        now: now,
      );

      expect(alert, isNotNull);
      expect(alert!.isUltrasonicFused, isTrue);
      expect(alert.distanceCm, 85);
      expect(alert.urgency, AlertUrgency.critical);
      expect(alert.shouldVibrate, isTrue);
      expect(alert.shouldSpeak, isTrue);
      expect(alert.spokenMessage, contains('Dikkat'));
      expect(alert.spokenMessage, contains('sandalye'));
      expect(alert.spokenMessage, contains('0.9 metre'));
    });

    test('kamera hiçbir nesne görmese bile JSN-SR04T < 120 cm okuyunca cam kapı / şeffaf engel uyarısı verir', () {
      final engine = DecisionEngine();
      final now = DateTime(2026, 12, 5, 15, 0, 0);

      final glassDoorSensor = SensorReading(
        rawCm: 70,
        filteredCm: 70,
        source: SensorSource.bluetoothSpp,
        timestamp: now,
      );

      final alert = engine.evaluate(
        detections: const <DetectionResult>[],
        sensorReading: glassDoorSensor,
        now: now,
      );

      expect(alert, isNotNull);
      expect(alert!.isTransparentObstacleWarning, isTrue);
      expect(alert.urgency, AlertUrgency.critical);
      expect(alert.shouldVibrate, isTrue);
      expect(alert.shouldPlaySonar, isTrue);
      expect(alert.azimuth, 0.0);
      expect(alert.spokenMessage, contains('engel'));
      expect(alert.spokenMessage, contains('0.7 metre'));
    });

    test('orta mesafe (200–350 cm) nesnelerde bilişsel yük için konuşmaz, sadece 3B sonar üretir', () {
      final engine = DecisionEngine();
      final now = DateTime(2026, 12, 5, 15, 0, 0);

      final farRightPerson = DetectionResult.fromCenter(
        label: 'insan',
        confidence: 0.90,
        cx: 0.85,
        cy: 0.50,
        w: 0.15,
        h: 0.15, // boxAreaRatio = 0.0225 -> ~280 cm (medium)
      );

      final alert = engine.evaluate(
        detections: <DetectionResult>[farRightPerson],
        now: now,
      );

      expect(alert, isNotNull);
      expect(alert!.urgency, AlertUrgency.medium);
      expect(alert.shouldPlaySonar, isTrue);
      expect(alert.shouldSpeak, isFalse);
      expect(alert.shouldVibrate, isFalse);
      expect(alert.azimuth, greaterThan(0.5));
    });

    test('öncelik kuyruğu aynı karede uzaktaki nesne yerine en yakın kritik engeli seçer', () {
      final engine = DecisionEngine();
      final now = DateTime(2026, 12, 5, 15, 0, 0);

      final farTable = DetectionResult.fromCenter(
        label: 'yemek masasi',
        confidence: 0.80,
        cx: 0.80,
        cy: 0.50,
        w: 0.20,
        h: 0.20, // 0.04 -> 210 cm (medium)
      );
      final closeCar = DetectionResult.fromCenter(
        label: 'araba',
        confidence: 0.88,
        cx: 0.22,
        cy: 0.50,
        w: 0.44,
        h: 0.85, // sol tarafta [0.0, 0.44] -> centerX=0.22 (azimuth=-0.56), area=0.374 -> 55 cm (critical)
      );

      final alert = engine.evaluate(
        detections: <DetectionResult>[farTable, closeCar],
        now: now,
      );

      expect(alert, isNotNull);
      expect(alert!.objectLabel, 'araba');
      expect(alert.urgency, AlertUrgency.critical);
      expect(alert.directionText, 'Solunda');
      expect(alert.azimuth, lessThan(-0.5));
    });

    test('aynı sabit nesne en fazla 3 kez tekrar edilir sonra beklenir; yön veya mesafe değişince tekrar konuşur', () {
      final engine = DecisionEngine();
      final t0 = DateTime(2026, 12, 5, 15, 0, 0);
      final t1 = t0.add(const Duration(seconds: 1));
      final t2 = t0.add(const Duration(seconds: 4));
      final t3 = t0.add(const Duration(seconds: 8));
      final t4 = t0.add(const Duration(seconds: 12));
      final t5 = t0.add(const Duration(seconds: 16));

      final cup = DetectionResult.fromCenter(
        label: 'bardak',
        confidence: 0.75,
        cx: 0.50,
        cy: 0.50,
        w: 0.35,
        h: 0.35, // 140 cm (high)
      );
      final cupMovedLeft = DetectionResult.fromCenter(
        label: 'bardak',
        confidence: 0.75,
        cx: 0.20,
        cy: 0.50,
        w: 0.35,
        h: 0.35,
      );

      final first = engine.evaluate(detections: <DetectionResult>[cup], now: t0);
      final tooSoon = engine.evaluate(detections: <DetectionResult>[cup], now: t1);
      final second = engine.evaluate(detections: <DetectionResult>[cup], now: t2);
      final third = engine.evaluate(detections: <DetectionResult>[cup], now: t3);
      final fourthSilenced = engine.evaluate(detections: <DetectionResult>[cup], now: t4);
      final movedResets = engine.evaluate(detections: <DetectionResult>[cupMovedLeft], now: t5);

      expect(first!.shouldSpeak, isTrue);
      expect(tooSoon!.shouldSpeak, isFalse);
      expect(second!.shouldSpeak, isTrue); // 2. tekrar
      expect(third!.shouldSpeak, isTrue); // 3. tekrar
      expect(fourthSilenced!.shouldSpeak, isFalse); // 3 tekrardan sonra kullanıcı beklenir!
      expect(movedResets!.shouldSpeak, isTrue); // yön değişince tekrar konuşur!
    });

    test('Open Images V7 merdiven, kapı, masa, tabure ve raf sınıflarını doğru tanır ve merdivene kritik öncelik verir', () {
      final engine = DecisionEngine();
      final now = DateTime(2026, 12, 7, 16, 30, 0);

      expect(engine.getDisplayLabel('Stairs'), 'merdiven');
      expect(engine.getDisplayLabel('Door'), 'kapı');
      expect(engine.getDisplayLabel('Desk'), 'masa');
      expect(engine.getDisplayLabel('Countertop'), 'tezgah');
      expect(engine.getDisplayLabel('Stool'), 'tabure');
      expect(engine.getDisplayLabel('Shelf'), 'raf');

      final stairs = DetectionResult.fromCenter(
        label: 'Stairs',
        confidence: 0.62,
        cx: 0.50,
        cy: 0.65,
        w: 0.45,
        h: 0.40,
      );
      final alert = engine.evaluate(detections: <DetectionResult>[stairs], now: now);

      expect(alert, isNotNull);
      expect(alert!.objectLabel, 'merdiven');
      expect(alert.urgency, AlertUrgency.critical);
      expect(alert.shouldVibrate, isTrue);
      expect(alert.spokenMessage, contains('merdiven'));
    });

    test('YOLO merdiven göremediğinde çok yüksek (3-kare onaylı) geometrik basamak+derinlik dedektörü kritik merdiven uyarısı verir; normal oda mobilyasında sahte alarm vermez', () {
      final engine = DecisionEngine();
      final now = DateTime(2026, 12, 7, 16, 30, 0);

      // 1) Normal oda zeminindeki düşük/orta (0.72) geometrik gürültü sahte merdiven ÜRETMEZ!
      final noisyFloor = engine.evaluate(
        detections: const <DetectionResult>[],
        depthSummary: const DepthZoneSummary(
          leftProximity: 0.4,
          centerProximity: 0.5,
          rightProximity: 0.4,
          hasCloseLeft: false,
          hasCloseCenter: false,
          hasCloseRight: false,
          stairConfidence: 0.72,
        ),
        now: now,
      );
      expect(noisyFloor, isNull);

      // 2) Ortada normal oda masası varken geometrik merdiven masayı EZMEZ!
      final desk = DetectionResult.fromCenter(
        label: 'masa',
        confidence: 0.74,
        cx: 0.50,
        cy: 0.55,
        w: 0.35,
        h: 0.35,
      );
      final roomWithDesk = engine.evaluate(
        detections: <DetectionResult>[desk],
        depthSummary: const DepthZoneSummary(
          leftProximity: 0.4,
          centerProximity: 0.6,
          rightProximity: 0.4,
          hasCloseLeft: false,
          hasCloseCenter: false,
          hasCloseRight: false,
          stairConfidence: 0.90,
        ),
        now: now.add(const Duration(milliseconds: 200)),
      );
      expect(roomWithDesk, isNotNull);
      expect(roomWithDesk!.objectLabel, 'masa');

      // 3) Mobilya yokken çok yüksek (0.90) 3-kare onaylı geometrik merdiven kritik uyarı verir
      final realGeoStairs = engine.evaluate(
        detections: const <DetectionResult>[],
        depthSummary: const DepthZoneSummary(
          leftProximity: 0.4,
          centerProximity: 0.6,
          rightProximity: 0.4,
          hasCloseLeft: false,
          hasCloseCenter: false,
          hasCloseRight: false,
          stairConfidence: 0.90,
        ),
        now: now.add(const Duration(seconds: 1)),
      );

      expect(realGeoStairs, isNotNull);
      expect(realGeoStairs!.objectLabel, 'merdiven');
      expect(realGeoStairs.urgency, AlertUrgency.critical);
      expect(realGeoStairs.shouldVibrate, isTrue);
      expect(realGeoStairs.spokenMessage, contains('merdiven'));
    });

    test('YOLO hiçbir nesne tanımasa bile MiDaS derinlik haritası soldaki yakın masa/engeli "yakın nesne" olarak bildirir', () {
      final engine = DecisionEngine();
      final now = DateTime(2026, 12, 7, 16, 30, 0);

      final alert = engine.evaluate(
        detections: const <DetectionResult>[],
        depthSummary: const DepthZoneSummary(
          leftProximity: 0.89,
          centerProximity: 0.40,
          rightProximity: 0.35,
          hasCloseLeft: true,
          hasCloseCenter: false,
          hasCloseRight: false,
        ),
        now: now,
      );

      expect(alert, isNotNull);
      expect(alert!.objectLabel, 'yakın nesne');
      expect(alert.directionText, 'Solunda');
      expect(alert.azimuth, lessThan(-0.5));
      expect(alert.spokenMessage!.toLowerCase(), contains('solunda yakın nesne var'));
    });

    test('sözlükte olmayan büyük bir YOLO nesnesi "nesne" olarak bildirilir, kıyafet/yüz alt etiketleri filtrelenir', () {
      final engine = DecisionEngine();
      final now = DateTime(2026, 12, 7, 16, 30, 0);

      expect(engine.getDisplayLabel('Clothing', allowUnknownFallback: true), isNull);
      expect(engine.getDisplayLabel('Human face', allowUnknownFallback: true), isNull);
      expect(engine.getDisplayLabel('Treadmill', allowUnknownFallback: true), 'nesne');

      final unknownSolid = DetectionResult.fromCenter(
        label: 'Treadmill',
        confidence: 0.55,
        cx: 0.25,
        cy: 0.55,
        w: 0.40,
        h: 0.40,
      );
      final alert = engine.evaluate(
        detections: <DetectionResult>[unknownSolid],
        now: now,
      );

      expect(alert, isNotNull);
      expect(alert!.objectLabel, 'nesne');
      expect(alert.spokenMessage, contains('nesne'));
    });

    test('ses kanalı meşgulken (speechChannelBusy) nesne cooldownı boşa yanmaz; kanal boşalınca hemen söylenir', () {
      final engine = DecisionEngine();
      final t0 = DateTime(2026, 12, 7, 19, 0, 0);
      final t1 = t0.add(const Duration(milliseconds: 500));

      final desk = DetectionResult.fromCenter(
        label: 'Desk',
        confidence: 0.55,
        cx: 0.50,
        cy: 0.55,
        w: 0.30,
        h: 0.30, // 140 cm (high)
      );

      // İlk karede TTS "BlindVision hazır..." konuştuğu için meşgul
      final duringBusy = engine.evaluate(
        detections: <DetectionResult>[desk],
        now: t0,
        speechChannelBusy: true,
      );
      expect(duringBusy, isNotNull);
      expect(duringBusy!.shouldSpeak, isFalse);

      // 0.5 sn sonra ses kanalı boşalınca hemen masayı söylemeli
      final afterFree = engine.evaluate(
        detections: <DetectionResult>[desk],
        now: t1,
        speechChannelBusy: false,
      );
      expect(afterFree, isNotNull);
      expect(afterFree!.shouldSpeak, isTrue);
      expect(afterFree.spokenMessage, contains('masa'));
    });

    test('normal anons sürerken (yalnızca kritik kanal boş) acil engel yine üretilir, yüksek öncelikli nesne üretilmez', () {
      final now = DateTime(2026, 12, 22, 10, 0, 0);
      final ultrasonic = SensorReading(
        rawCm: 85,
        filteredCm: 85,
        source: SensorSource.usbSerial,
        timestamp: now,
      );
      final chairCenter = DetectionResult.fromCenter(
        label: 'sandalye',
        confidence: 0.85,
        cx: 0.50,
        cy: 0.55,
        w: 0.20,
        h: 0.25,
      );

      // Normal anons sürüyor: genel kanal meşgul, acil kanal boş -> acil uyarı konuşulur
      final critical = DecisionEngine().evaluate(
        detections: <DetectionResult>[chairCenter],
        sensorReading: ultrasonic,
        now: now,
        speechChannelBusy: true,
        criticalSpeechChannelBusy: false,
      );
      expect(critical, isNotNull);
      expect(critical!.urgency, AlertUrgency.critical);
      expect(critical.shouldSpeak, isTrue);
      expect(critical.spokenMessage, contains('Dikkat'));

      // Acil kanal da meşgul (ör. başka bir acil uyarı okunuyor) -> konuşulmaz
      final blocked = DecisionEngine().evaluate(
        detections: <DetectionResult>[chairCenter],
        sensorReading: ultrasonic,
        now: now,
        speechChannelBusy: true,
        criticalSpeechChannelBusy: true,
      );
      expect(blocked, isNotNull);
      expect(blocked!.shouldSpeak, isFalse);

      // Yüksek (kritik olmayan) masa, acil kanal boş olsa da normal anonsu beklemelidir
      final desk = DetectionResult.fromCenter(
        label: 'Desk',
        confidence: 0.55,
        cx: 0.50,
        cy: 0.55,
        w: 0.30,
        h: 0.30, // 140 cm (high)
      );
      final high = DecisionEngine().evaluate(
        detections: <DetectionResult>[desk],
        now: now,
        speechChannelBusy: true,
        criticalSpeechChannelBusy: false,
      );
      expect(high, isNotNull);
      expect(high!.urgency, AlertUrgency.high);
      expect(high.shouldSpeak, isFalse);
    });

    test('normal anons sürerken kamera görmediği acil şeffaf engel (ultrasonik) yine üretilir', () {
      final now = DateTime(2026, 12, 22, 10, 0, 0);
      final alert = DecisionEngine().evaluate(
        detections: const <DetectionResult>[],
        sensorReading: SensorReading(
          rawCm: 70,
          filteredCm: 70,
          source: SensorSource.bluetoothSpp,
          timestamp: now,
        ),
        now: now,
        speechChannelBusy: true,
        criticalSpeechChannelBusy: false,
      );
      expect(alert, isNotNull);
      expect(alert!.isTransparentObstacleWarning, isTrue);
      expect(alert.shouldSpeak, isTrue);
    });

    test('sessiz cooldown içindeki MiDaS yakın engel uyarısı tanınan YOLO nesnesini asla bastırmaz', () {
      final engine = DecisionEngine();
      final t0 = DateTime(2026, 12, 7, 19, 0, 0);
      final t1 = t0.add(const Duration(milliseconds: 600));

      const leftWallDepth = DepthZoneSummary(
        leftProximity: 0.72,
        centerProximity: 0.35,
        rightProximity: 0.30,
        hasCloseLeft: true,
        hasCloseCenter: false,
        hasCloseRight: false,
      );

      // t0: YOLO boş, MiDaS sol duvarı anons eder ve 2.8 sn cooldown'a girer
      final first = engine.evaluate(
        detections: const <DetectionResult>[],
        depthSummary: leftWallDepth,
        now: t0,
      );
      expect(first!.objectLabel, 'yakın nesne');
      expect(first.shouldSpeak, isTrue);

      // t1 (0.6 sn sonra): YOLO sağda kapı tanır; MiDaS cooldown'da olsa bile kapı mutlaka söylenir!
      final door = DetectionResult.fromCenter(
        label: 'Door',
        confidence: 0.50,
        cx: 0.80,
        cy: 0.50,
        w: 0.28,
        h: 0.35,
      );
      final second = engine.evaluate(
        detections: <DetectionResult>[door],
        depthSummary: leftWallDepth,
        now: t1,
      );
      expect(second, isNotNull);
      expect(second!.objectLabel, 'kapı');
      expect(second.shouldSpeak, isTrue);
      expect(second.spokenMessage, contains('Sağında'));
      expect(second.spokenMessage, contains('kapı'));
    });

    test('ilk nesne cooldown içindeyken sahnedeki diğer tanınan nesneler de sırayla bildirilir', () {
      final engine = DecisionEngine();
      final t0 = DateTime(2026, 12, 7, 19, 0, 0);
      final t1 = t0.add(const Duration(seconds: 1));

      final table = DetectionResult.fromCenter(
        label: 'Table',
        confidence: 0.70,
        cx: 0.25,
        cy: 0.55,
        w: 0.35,
        h: 0.35, // solunda 140 cm
      );
      final chair = DetectionResult.fromCenter(
        label: 'Chair',
        confidence: 0.65,
        cx: 0.78,
        cy: 0.55,
        w: 0.25,
        h: 0.25, // sağında 185 cm
      );

      final first = engine.evaluate(
        detections: <DetectionResult>[table, chair],
        now: t0,
      );
      expect(first!.objectLabel, 'masa');
      expect(first.shouldSpeak, isTrue);

      final second = engine.evaluate(
        detections: <DetectionResult>[table, chair],
        now: t1,
      );
      expect(second!.objectLabel, 'sandalye');
      expect(second.shouldSpeak, isTrue);
      expect(second.spokenMessage, contains('Sağında'));
      expect(second.spokenMessage, contains('sandalye'));
    });

    test('Serbest Yol Rehberi (#1): ön kapalıyken açık yan koridoru kısa cümleye ekler', () {
      final engine = DecisionEngine();
      final now = DateTime(2026, 12, 7, 19, 30, 0);

      final frontDesk = DetectionResult.fromCenter(
        label: 'Desk',
        confidence: 0.72,
        cx: 0.50,
        cy: 0.55,
        w: 0.45,
        h: 0.45, // critical <100 cm
      );
      const rightOpenDepth = DepthZoneSummary(
        leftProximity: 0.72,
        centerProximity: 0.78,
        rightProximity: 0.30,
        hasCloseLeft: true,
        hasCloseCenter: true,
        hasCloseRight: false,
        openDirection: 'right',
      );

      final alert = engine.evaluate(
        detections: <DetectionResult>[frontDesk],
        depthSummary: rightOpenDepth,
        now: now,
      );
      expect(alert, isNotNull);
      expect(alert!.spokenMessage, contains('masa'));
      expect(alert.spokenMessage, contains('Sağ taraf açık'));
    });

    test('Trafik ışığı rengi ve yaya geçidi (#5) ek mod olmadan doğrudan anons edilir', () {
      final engine = DecisionEngine();
      final t0 = DateTime(2026, 12, 7, 19, 30, 0);
      final t1 = t0.add(const Duration(seconds: 1));

      final redLight = DetectionResult.fromCenter(
        label: 'Traffic light',
        confidence: 0.65,
        cx: 0.50,
        cy: 0.25,
        w: 0.08,
        h: 0.16,
        trafficLightColor: 'red',
      );
      final redAlert = engine.evaluate(detections: <DetectionResult>[redLight], now: t0);
      expect(redAlert!.spokenMessage, 'Karşıda kırmızı ışık, bekle.');
      expect(redAlert.urgency, AlertUrgency.critical);

      final crosswalkAlert = engine.evaluate(
        detections: const <DetectionResult>[],
        depthSummary: const DepthZoneSummary(
          leftProximity: 0.2,
          centerProximity: 0.2,
          rightProximity: 0.2,
          hasCloseLeft: false,
          hasCloseCenter: false,
          hasCloseRight: false,
          crosswalkConfidence: 0.80,
        ),
        now: t1,
      );
      expect(crosswalkAlert!.spokenMessage, contains('yaya geçidi'));
    });

    test('Detaylı Çevre Tarifi (#2) %100 çevrimdışı saat yönü, açık koridor ve OCR özeti üretir', () {
      final engine = DecisionEngine();
      final now = DateTime(2026, 12, 7, 19, 30, 0);

      final summary = engine.buildDetailedSceneDescription(
        detections: <DetectionResult>[
          DetectionResult.fromCenter(
            label: 'Table',
            confidence: 0.80,
            cx: 0.20,
            cy: 0.55,
            w: 0.30,
            h: 0.30,
          ),
          DetectionResult.fromCenter(
            label: 'Door',
            confidence: 0.70,
            cx: 0.52,
            cy: 0.50,
            w: 0.25,
            h: 0.40,
          ),
        ],
        depthSummary: const DepthZoneSummary(
          leftProximity: 0.70,
          centerProximity: 0.68,
          rightProximity: 0.28,
          hasCloseLeft: true,
          hasCloseCenter: true,
          hasCloseRight: false,
          openDirection: 'right',
        ),
        ocrRawText: 'ÇIKIŞ KAPISI',
        now: now,
      );

      expect(summary, contains('masa'));
      expect(summary, contains('kapı'));
      expect(summary, contains('sağ taraf açık görünüyor'));
      expect(summary, contains('ÇIKIŞ KAPISI'));
    });

    test('RTX 3050 Ti özel eğitimli YOLO11s-30 (labels_bv30.txt) tüm 30 sınıfı + kırmızı/yeşil yaya ışığı + merdiven sahte alarm filtresini doğrular', () {
      final engine = DecisionEngine();
      const bv30Labels = <String>[
        'merdiven', 'kapi', 'pencere', 'masa', 'sandalye', 'koltuk', 'raf',
        'dolap', 'yatak', 'korkuluk', 'direk', 'trafik_isigi', 'dur_tabelasi',
        'cop_kutusu', 'insan', 'araba', 'otobus', 'kamyon', 'bisiklet',
        'motosiklet', 'kopek', 'kedi', 'canta', 'kutu', 'sise', 'bardak',
        'ekran_cihaz', 'bitki_agac', 'yaya_kirmizi', 'yaya_yesil',
      ];
      for (final raw in bv30Labels) {
        final mapped = engine.getDisplayLabel(raw);
        expect(mapped, isNotNull, reason: 'Eksik BV30 sınıf eşleşmesi: $raw');
      }

      final t0 = DateTime(2026, 12, 13, 14, 50, 0);

      // 1) Düşük güvenli (%29) ve tavan şeridi hayalet merdivenler elenir!
      final lowConfStairs = DetectionResult.fromCenter(
        label: 'merdiven',
        confidence: 0.29,
        cx: 0.50,
        cy: 0.65,
        w: 0.40,
        h: 0.35,
      );
      final ceilingStairs = DetectionResult.fromCenter(
        label: 'merdiven',
        confidence: 0.70,
        cx: 0.50,
        cy: 0.15,
        w: 0.30,
        h: 0.15,
      );
      expect(
        engine.evaluate(detections: <DetectionResult>[lowConfStairs, ceilingStairs], now: t0),
        isNull,
      );

      // 2) Kırmızı yaya ışığı (karşı kaldırımda küçük kutu olsa da) kritik "bekle" verir!
      final redPed = DetectionResult.fromCenter(
        label: 'yaya_kirmizi',
        confidence: 0.68,
        cx: 0.50,
        cy: 0.30,
        w: 0.05,
        h: 0.10,
      );
      final redPedAlert = engine.evaluate(
        detections: <DetectionResult>[redPed],
        now: t0.add(const Duration(seconds: 1)),
      );
      expect(redPedAlert, isNotNull);
      expect(redPedAlert!.urgency, AlertUrgency.critical);
      expect(redPedAlert.shouldVibrate, isTrue);
      expect(redPedAlert.spokenMessage, 'Yaya ışığı kırmızı, bekle!');

      // 3) Yeşil yaya ışığı görüleni söyler, geçiş izni vermez.
      final greenPed = DetectionResult.fromCenter(
        label: 'yaya_yesil',
        confidence: 0.68,
        cx: 0.50,
        cy: 0.30,
        w: 0.05,
        h: 0.10,
      );
      final greenPedAlert = engine.evaluate(
        detections: <DetectionResult>[greenPed],
        now: t0.add(const Duration(seconds: 2)),
      );
      expect(greenPedAlert, isNotNull);
      expect(greenPedAlert!.urgency, AlertUrgency.high);
      expect(greenPedAlert.spokenMessage, 'Yaya ışığı yeşil görünüyor. Geçmeden önce trafiği dinle.');

      // 4) Araç yeşil ışığı yaya ışığıyla karıştırılmaz ("araç ışığı yeşil")
      final vehicleGreen = engine.evaluate(
        detections: <DetectionResult>[
          DetectionResult.fromCenter(
            label: 'trafik_isigi',
            confidence: 0.72,
            cx: 0.50,
            cy: 0.25,
            w: 0.08,
            h: 0.16,
            trafficLightColor: 'green',
          ),
        ],
        now: t0.add(const Duration(seconds: 3)),
      );
      expect(vehicleGreen, isNotNull);
      expect(vehicleGreen!.spokenMessage, 'Karşıda araç ışığı yeşil.');
    });

    test('Bilal GitHub YOLO (BV40) dış mekan tehlike sınıflarını (çukur, su kanalı, yaya geçidi, yol engeli) yüksek öncelikle bildirir', () {
      final engine = DecisionEngine();
      final t0 = DateTime(2026, 12, 15, 13, 0, 0);

      expect(engine.getDisplayLabel('cukur'), 'çukur');
      expect(engine.getDisplayLabel('lubang'), 'çukur');
      expect(engine.getDisplayLabel('su_birikintisi'), 'su birikintisi');
      expect(engine.getDisplayLabel('bozuk_yol'), 'bozuk yol');
      expect(engine.getDisplayLabel('su_kanali'), 'su kanalı');
      expect(engine.getDisplayLabel('yaya_gecidi'), 'yaya geçidi');
      expect(engine.getDisplayLabel('yol_engeli'), 'yol engeli');
      expect(engine.getDisplayLabel('bariyer'), 'bariyer');

      final pothole = DetectionResult.fromCenter(
        label: 'cukur',
        confidence: 0.72,
        cx: 0.50,
        cy: 0.72,
        w: 0.36,
        h: 0.26,
      );
      final alert = engine.evaluate(
        detections: <DetectionResult>[pothole],
        now: t0,
      );
      expect(alert, isNotNull);
      expect(alert!.objectLabel, 'çukur');
      expect(alert.urgency, AlertUrgency.critical);
      expect(alert.shouldVibrate, isTrue);
      expect(alert.spokenMessage!.toLowerCase(), contains('çukur'));
    });
  });
}
