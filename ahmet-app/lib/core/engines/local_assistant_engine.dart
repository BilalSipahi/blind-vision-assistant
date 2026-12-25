import '../models/depth_zone_summary.dart';
import '../models/detection_result.dart';
import '../models/sensor_reading.dart';
import '../text/turkish_text.dart';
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
    this.sceneAvailable = true,
  });

  final List<DetectionResult> detections;
  final String? ocrRawText;
  final SensorReading? sensorReading;
  final DepthZoneSummary? depthSummary;
  final String? currentAddress;
  final DateTime? timestamp;

  /// Kamera analizi güncel mi? Değilse boş [detections] "engel yok" sayılmaz.
  final bool sceneAvailable;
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

  static final RegExp _moneyQuestion = RegExp(
    r'\bkac (lira|para|tl)\b|\bbanknot|\bpara(yi|m|mi|lar|lari|nin)?\b'
    r'|\bne kadar (para|lira|eder|ediyor)\b|^((bu|bunlar|hepsi|tamami)( toplam)? )?ne kadar$',
  );
  static final RegExp _textQuestion = RegExp(
    r'ne yaziyor|\btabela|\byazi|\bmetin|\boku(?!l)|\bfiyat|\betiket',
  );
  static final RegExp _expirationQuestion = RegExp(
    r'son kullanma|\bskt\b|\btett\b|\btarih|\bilac',
  );
  static final RegExp _distanceQuestion = RegExp(
    r'kac (metre|adim)|mesafe|uzak|yakin(im)?(da|daki)? (engel|nesne)|yakin engel',
  );

  /// Soru elde tutulan parayla mı ilgili ("bu kaç lira")? "Ne kadar uzakta"
  /// ve "fiyatı kaç lira" değildir.
  static bool isMoneyQuestion(String question) {
    final q = normalizeTurkish(question);
    return _moneyQuestion.hasMatch(q) &&
        !_distanceQuestion.hasMatch(q) &&
        !_textQuestion.hasMatch(q);
  }

  /// Cevap için yazı okumak gerekiyor mu? Gerekmiyorsa fotoğraf çekilmez ve
  /// engel algılama kesilmez.
  static bool needsText(String question) {
    final q = normalizeTurkish(question);
    return _expirationQuestion.hasMatch(q) ||
        _textQuestion.hasMatch(q) ||
        _moneyQuestion.hasMatch(q);
  }

  /// Kullanıcının Türkçe sorusunu anlık sahne verileriyle yanıtlar.
  String answerQuestion(String question, SceneSnapshot snapshot) {
    final q = normalizeTurkish(question);
    final now = snapshot.timestamp ?? DateTime.now();

    if (q.isEmpty) {
      return 'Seni duyamadım, soruyu tekrar eder misin?';
    }

    // 1. İlaç / Ürün Son Kullanma Tarihi (SKT) Sorgusu
    if (_expirationQuestion.hasMatch(q)) {
      return _answerExpirationQuery(snapshot.ocrRawText);
    }

    // 2. Para / Banknot Sorgusu
    if (isMoneyQuestion(question)) {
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
    if (_textQuestion.hasMatch(q)) {
      return _answerTextQuery(snapshot.ocrRawText);
    }

    // 5. Belirli Bir Nesne ("Kapı nerede?", "Kapı ne kadar uzakta?")
    final asksDistance = _distanceQuestion.hasMatch(q);
    if (asksDistance || q.contains('nerede') || q.contains('var mi')) {
      final specificAnswer = _answerObjectSearch(q, snapshot, now);
      if (specificAnswer != null) return specificAnswer;
    }

    // 6. Mesafe / En Yakın Engel Sorgusu
    if (asksDistance) return _answerDistanceQuery(snapshot, now);

    // 7. Genel Çevre Betimleme ("Önümde ne var?", "Etrafımda ne var?", "Anlat")
    return _answerSceneSummary(snapshot, now);
  }

  String _answerExpirationQuery(String? ocrRawText) {
    if (ocrRawText == null || ocrRawText.trim().isEmpty) {
      return 'Kamerada okunabilir bir yazı görünmüyor. İlaç kutusunu kameraya biraz daha yaklaştırıp sabit tut.';
    }

    final expiry = TextCleaner.describeExpiration(ocrRawText);
    if (expiry != null) return expiry;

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

    final depth = snapshot.depthSummary;
    final blindReason = DecisionEngine.cannotSeeReason(
      sceneAvailable: snapshot.sceneAvailable,
      depthSummary: depth,
    );
    if (blindReason != null) return blindReason;

    // `evaluate` burada kullanılmaz: canlı uyarıların tekrar sayacını yakardı.
    final items = _decisionEngine.nearestObjects(
      detections: snapshot.detections,
      depthSummary: depth,
      now: now,
    );
    if (items.isNotEmpty) {
      final nearest = items.first;
      return 'En yakın nesne ${nearest.det.shortDirection.toLowerCase()}, yaklaşık '
          '${DecisionEngine.formatTurkishDistance(nearest.distCm)} mesafede: ${nearest.label}.';
    }
    final closeSides = <String>[
      if (depth?.hasCloseCenter ?? false) 'önünde',
      if (depth?.hasCloseLeft ?? false) 'solunda',
      if (depth?.hasCloseRight ?? false) 'sağında',
    ];
    if (closeSides.isNotEmpty) {
      return 'Dikkat, ${closeSides.join(' ve ')} tanımlayamadığım yakın bir engel var.';
    }
    return 'Yakınında seçebildiğim bir engel yok, yine de dikkatli ilerle.';
  }

  static const Set<String> _fallHazards = <String>{
    'merdiven', 'çukur', 'su kanalı',
  };

  /// Nesne adı sayılmayan genel etiketler ("en yakın engel kaç metre").
  static const Set<String> _genericNames = <String>{
    'engel', 'nesne', 'yakin nesne', 'yakin engel', 'mobilya',
  };

  String? _answerObjectSearch(String normalizedQuestion, SceneSnapshot snapshot, DateTime now) {
    // En uzun ad kazanır ("tekerlekli sandalye" > "sandalye") ve ad kelime
    // başında aranır ("saat" sorusunda "at" bulunmaz).
    String? targetTurkish;
    var bestLength = 0;
    for (final turkishName in DecisionEngine.validMeaningfulObjects.values.toSet()) {
      final name = normalizeTurkish(turkishName);
      if (_genericNames.contains(name) || name.length <= bestLength) continue;
      if (' $normalizedQuestion'.contains(' $name')) {
        targetTurkish = turkishName;
        bestLength = name.length;
      }
    }
    if (targetTurkish == null) return null;

    final blindReason = DecisionEngine.cannotSeeReason(
      sceneAvailable: snapshot.sceneAvailable,
      depthSummary: snapshot.depthSummary,
    );
    if (blindReason != null) return blindReason;

    final matches = snapshot.detections
        .where((d) => _decisionEngine.getDisplayLabel(d.label) == targetTurkish)
        .toList();

    // Merdiveni model görmese de derinlik + basamak çizgileri yakalayabilir.
    if (matches.isEmpty &&
        targetTurkish == 'merdiven' &&
        (snapshot.depthSummary?.stairConfidence ?? 0) >=
            _decisionEngine.stairConfidenceThreshold) {
      return 'Dikkat, önünde merdiven görünüyor.';
    }
    // Model bunları kaçırabilir; "görünmüyor" güvence gibi anlaşılmasın.
    if (matches.isEmpty && _fallHazards.contains(targetTurkish)) {
      return 'Şu an $targetTurkish görmüyorum ama kaçırmış olabilirim, bastonunla kontrol et.';
    }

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
        : DecisionEngine.estimateDistance(
            areaRatio: best.boxAreaRatio,
            depthProximity: best.depthProximity,
          );
    final meters = (distCm / 100.0).toStringAsFixed(1);

    return '$targetTurkish ${best.clockDirection}, yaklaşık $meters metre mesafede.';
  }

  String _answerSceneSummary(SceneSnapshot snapshot, DateTime now) {
    return _decisionEngine.buildDetailedSceneDescription(
      detections: snapshot.detections,
      depthSummary: snapshot.depthSummary,
      sensorReading: snapshot.sensorReading,
      ocrRawText: snapshot.ocrRawText,
      currentAddress: snapshot.currentAddress,
      now: now,
      includeAddress: true,
      sceneAvailable: snapshot.sceneAvailable,
    );
  }
}
