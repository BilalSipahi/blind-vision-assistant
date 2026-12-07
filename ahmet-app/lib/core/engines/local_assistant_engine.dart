import '../models/depth_zone_summary.dart';
import '../models/detection_result.dart';
import '../models/sensor_reading.dart';
import 'currency_parser.dart';
import 'decision_engine.dart';
import 'text_cleaner.dart';

/// Kullanıcının Bas-Konuş sorusunu yanıtlarken sisteme verilen anlık çevre özeti.
class SceneSnapshot {
  const SceneSnapshot({
    this.detections = const <DetectionResult>[],
    this.ocrRawText,
    this.sensorReading,
    this.depthSummary,
    this.currentAddress,
    this.timestamp,
  });

  final List<DetectionResult> detections;
  final String? ocrRawText;
  final SensorReading? sensorReading;
  final DepthZoneSummary? depthSummary;
  final String? currentAddress;
  final DateTime? timestamp;
}

/// PC'ye veya internete bağlı kalmadan tamamen telefon üzerinde çalışan
/// Yerel Türkçe Akıllı Soru-Cevap (Offline VQA / Yorumlayıcı) motoru.
///
/// Kullanıcının STT ile söylediği soruyu analiz edip o anki YOLO tespitleri,
/// ML Kit OCR metni, TL para algılaması, ESP32 JSN-SR04T mesafesi ve
/// GPS adres bilgisini birleştirerek doğal Türkçe yanıt üretir.
class LocalAssistantEngine {
  LocalAssistantEngine({DecisionEngine? decisionEngine})
      : _decisionEngine = decisionEngine ?? DecisionEngine();

  final DecisionEngine _decisionEngine;

  /// Kullanıcının Türkçe sorusunu anlık sahne verileriyle yanıtlar.
  String answerQuestion(String question, SceneSnapshot snapshot) {
    final q = _normalizeTurkish(question);
    final now = snapshot.timestamp ?? DateTime.now();

    if (q.isEmpty) {
      return 'Seni duyamadım, soruyu tekrar eder misin?';
    }

    // 1. İlaç / Ürün Son Kullanma Tarihi (SKT) Sorgusu
    if (q.contains('son kullanma') ||
        q.contains('skt') ||
        q.contains('tett') ||
        q.contains('tarih') ||
        q.contains('ilac')) {
      return _answerExpirationQuery(snapshot.ocrRawText);
    }

    // 2. Para / Banknot Sorgusu
    if (q.contains('kac lira') ||
        q.contains('ne kadar') ||
        q.contains('para') ||
        q.contains('banknot')) {
      return _answerCurrencyQuery(snapshot.ocrRawText);
    }

    // 3. Konum / Harita / Neredeyim Sorgusu
    if (q.contains('neredeyim') ||
        q.contains('konum') ||
        q.contains('adres') ||
        q.contains('hangi sokak') ||
        q.contains('hangi cadde')) {
      return _answerLocationQuery(snapshot.currentAddress);
    }

    // 4. Metin / Tabela Okuma Sorgusu
    if (q.contains('ne yaziyor') ||
        q.contains('oku') ||
        q.contains('tabela') ||
        q.contains('yazi') ||
        q.contains('metin')) {
      return _answerTextQuery(snapshot.ocrRawText);
    }

    // 5. Mesafe / En Yakın Engel Sorgusu
    if (q.contains('kac metre') ||
        q.contains('mesafe') ||
        q.contains('uzaklik') ||
        q.contains('yakin engel')) {
      return _answerDistanceQuery(snapshot, now);
    }

    // 6. Belirli Bir Nesne Arama ("Kapı nerede?", "Sandalye nerede?", "Telefon nerede?")
    if (q.contains('nerede') || q.contains('var mi')) {
      final specificAnswer = _answerObjectSearch(q, snapshot, now);
      if (specificAnswer != null) return specificAnswer;
    }

    // 7. Genel Çevre Betimleme ("Önümde ne var?", "Etrafımda ne var?", "Anlat")
    return _answerSceneSummary(snapshot, now);
  }

  String _answerExpirationQuery(String? ocrRawText) {
    if (ocrRawText == null || ocrRawText.trim().isEmpty) {
      return 'Kamerada okunabilir bir yazı görünmüyor. İlaç kutusunu kameraya biraz daha yaklaştırıp sabit tut.';
    }

    final expiry = TextCleaner.extractExpirationDate(ocrRawText);
    if (expiry != null) {
      return 'Bulunan son kullanma tarihi $expiry.';
    }

    final cleaned = TextCleaner.cleanAndValidate(ocrRawText);
    if (cleaned != null) {
      return 'Tarih bilgisi net görünmüyor ancak kutuda şu yazıyor: $cleaned. Kutuyu biraz çevirip tekrar deneyebilirsin.';
    }

    return 'Son kullanma tarihini okuyamadım, kutuyu biraz çevirip ışığa doğru tutar mısın?';
  }

  String _answerCurrencyQuery(String? ocrRawText) {
    if (ocrRawText == null || ocrRawText.trim().isEmpty) {
      return 'Elimdeki parayı göremedim. Banknotu düz tutup kameraya biraz yaklaştır.';
    }
    final withContext = CurrencyParser.parseFromText(ocrRawText, requireContext: true);
    if (withContext != null) {
      return 'Elindeki para $withContext.';
    }
    final loose = CurrencyParser.parseFromText(ocrRawText, requireContext: false);
    if (loose != null) {
      return 'Tam emin değilim ama $loose gibi görünüyor. Parayı biraz daha net tutabilir misin?';
    }
    return 'Banknot değeri okunamadı. Paranın rakam kısmını kameraya çevirip tekrar dene.';
  }

  String _answerLocationQuery(String? address) {
    if (address == null || address.trim().isEmpty) {
      return 'Konum bilgisi henüz alınamadı. Konum izninin ve GPS bağlantısının açık olduğundan emin ol.';
    }
    return 'Şu an bulunduğun konum: $address.';
  }

  String _answerTextQuery(String? ocrRawText) {
    if (ocrRawText == null || ocrRawText.trim().isEmpty) {
      return 'Önünde okunabilir bir yazı tespit edemedim.';
    }
    final cleaned = TextCleaner.cleanAndValidate(ocrRawText);
    if (cleaned == null) {
      return 'Yazı çok bulanık, kamerayı biraz sabit tutup tekrar dene.';
    }
    return 'Okunan metin: $cleaned.';
  }

  String _answerDistanceQuery(SceneSnapshot snapshot, DateTime now) {
    final sensor = snapshot.sensorReading;
    if (sensor != null && sensor.isFresh(now: now)) {
      final meters = sensor.meters.toStringAsFixed(1);
      return 'Ultrasonik sensöre göre tam önünde $meters metre mesafede engel var.';
    }

    final alert = _decisionEngine.evaluate(
      detections: snapshot.detections,
      sensorReading: sensor,
      now: now,
    );
    if (alert != null) {
      final meters = alert.distanceMeters.toStringAsFixed(1);
      return 'En yakın nesne ${alert.directionText.toLowerCase()}, yaklaşık $meters metredeki ${alert.objectLabel}.';
    }

    return 'Yakınında herhangi bir engel tespit edilmedi, önün açık görünüyor.';
  }

  String? _answerObjectSearch(String normalizedQuestion, SceneSnapshot snapshot, DateTime now) {
    String? targetTurkish;
    for (final turkishName in DecisionEngine.validMeaningfulObjects.values.toSet()) {
      if (normalizedQuestion.contains(_normalizeTurkish(turkishName))) {
        targetTurkish = turkishName;
        break;
      }
    }
    if (targetTurkish == null) return null;

    final matches = snapshot.detections
        .where((d) => _decisionEngine.getDisplayLabel(d.label) == targetTurkish)
        .toList();

    if (matches.isEmpty) {
      return 'Şu an görüş açısında $targetTurkish görünmüyor. Gövdeni yavaşça sağa sola çevirip tekrar sorabilirsin.';
    }

    matches.sort((a, b) => b.boxAreaRatio.compareTo(a.boxAreaRatio));
    final best = matches.first;
    final sensor = snapshot.sensorReading;
    final isCenter =
        best.normalizedCenterX >= 0.30 && best.normalizedCenterX <= 0.70;
    final distCm = (isCenter && sensor != null && sensor.isFresh(now: now))
        ? sensor.filteredCm
        : DecisionEngine.estimateDistanceFromBox(best.boxAreaRatio);
    final meters = (distCm / 100.0).toStringAsFixed(1);

    return '$targetTurkish ${best.clockDirection}, yaklaşık $meters metre mesafede.';
  }

  String _answerSceneSummary(SceneSnapshot snapshot, DateTime now) {
    final meaningful = <MapEntry<DetectionResult, String>>[];
    for (final det in snapshot.detections) {
      final label = _decisionEngine.getDisplayLabel(det.label);
      if (label != null) {
        meaningful.add(MapEntry(det, label));
      }
    }

    final sensor = snapshot.sensorReading;
    final hasSensor = sensor != null && sensor.isFresh(now: now);
    final depth = snapshot.depthSummary;

    if (depth != null && depth.stairConfidence >= 0.65 &&
        !meaningful.any((m) => m.value == 'merdiven')) {
      return 'Dikkat! Tam önünde merdiven veya basamak görünüyor, yavaş ilerle.';
    }

    if (meaningful.isEmpty) {
      if (hasSensor && sensor.filteredCm <= 150) {
        return 'Kamera nesne seçemedi ama sensör tam önünde ${sensor.meters.toStringAsFixed(1)} metrede bir engel algılıyor. Cam kapı veya duvar olabilir.';
      }
      if (depth != null) {
        if (depth.hasCloseCenter) {
          return 'Tam önünde tanımlanamayan yakın bir nesne veya engel var, dikkatli ol.';
        }
        if (depth.hasCloseLeft) {
          return 'Sol tarafında yakın bir nesne veya masa kenarı gibi bir engel var.';
        }
        if (depth.hasCloseRight) {
          return 'Sağ tarafında yakın bir nesne veya engel var.';
        }
      }
      return 'Önünde belirgin bir engel görünmüyor, yol açık.';
    }

    meaningful.sort((a, b) => b.key.boxAreaRatio.compareTo(a.key.boxAreaRatio));
    final topItems = meaningful.take(3).map((entry) {
      final det = entry.key;
      final label = entry.value;
      final isCenter =
          det.normalizedCenterX >= 0.30 && det.normalizedCenterX <= 0.70;
      final distCm = (isCenter && hasSensor)
          ? sensor.filteredCm
          : DecisionEngine.estimateDistanceFromBox(det.boxAreaRatio);
      final meters = (distCm / 100.0).toStringAsFixed(1);
      return '${det.clockDirection} $meters metrede $label';
    }).join('; ');

    return 'Çevrende şunlar var: $topItems.';
  }

  static String _normalizeTurkish(String input) {
    return input
        .toLowerCase()
        .replaceAll('ç', 'c')
        .replaceAll('ğ', 'g')
        .replaceAll('ı', 'i')
        .replaceAll('İ', 'i')
        .replaceAll('ö', 'o')
        .replaceAll('ş', 's')
        .replaceAll('ü', 'u')
        .trim();
  }
}
