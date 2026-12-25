import 'dart:async';

import 'package:para_tanima/para_tanima.dart';

import '../../../core/engines/currency_parser.dart';
import '../../../core/models/app_mode.dart';
import '../../../core/models/detection_result.dart';
import '../../../services/audio/audio_coordinator.dart';
import '../../../services/audio/binaural_synthesizer.dart' show Earcon;
import '../../../services/vision/ocr_vision_service.dart';
import '../mode_controller.dart';

/// Para ve Ödeme: madeni para + banknot modelleri, OCR ile tamamlanır.
///
/// Asıl motor Bilal'in `para_tanima` paketidir ([onMoneyResult]): madeni
/// paralar dahil tüm paraları tanır, [MoneySession] son okumaları birleştirip
/// ne söyleneceğine karar verir ve "tek tek say" oturumunu yürütür.
/// Paket yüklenemezse eski Kotlin motoru ([onCurrencyDetections]) çalışır.
///
/// Doğrulanmamış tutar ne söylenir ne ekrana yazılır ("tekrar et" ekrandaki
/// yazıyı okur).
class MoneyMode extends ModeController {
  MoneyMode(super.services, super.host, {MoneySession? session})
      : session = session ?? MoneySession();

  /// Bilal'in sayma ve konuşma kararı oturumu.
  final MoneySession session;

  /// Ekranda tutar yerine gösterilen bekleme metni.
  static const String verifyingText = CurrencyEvaluation.verifyingText;

  /// Para modeli bu süre içinde para bulduysa OCR aynı şeyi tekrar söylemez.
  static const Duration ocrQuietAfterVisionHit = Duration(milliseconds: 2500);

  /// Para görünmüyorsa "taranıyor" yazısı için beklenecek süre.
  static const Duration scanningBannerDelay = Duration(milliseconds: 2200);

  DateTime _lastVisionHitAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// Son karenin sonucu. Özet bunu okur; aynı kareyi yeniden değerlendirmek
  /// onu ikinci kare sayıp tutarı erken doğrulardı.
  CurrencyEvaluation? _lastEvaluation;

  /// `para_tanima` motorundan bir sonuç geldi mi? (Özet ve komutlar buna bakar.)
  bool _usesParaTanima = false;

  /// Kameradaki para için [session]'ın son cümlesi (ekranda ve özette tutulur).
  /// Para kaldırılınca silinir; yeni paraya eski tutar söylenmesin.
  String? _lastSaid;

  /// Ses kanalı meşgulken söylenemeyen cümle. Oturum her cümleyi bir kez verir;
  /// sonraki karelerde yeniden denenmezse kullanıcı tutarı hiç duymaz.
  String? _pendingSpeech;
  bool _speechInFlight = false;

  int _emptyFrames = 0;

  @override
  AppMode get mode => AppMode.money;

  @override
  Earcon get earcon => Earcon.modeMoney;

  @override
  void onCurrencyDetections(List<DetectionResult> detections, DateTime now) {
    final eval = services.currencyEngine.evaluate(
      detections: detections,
      ocrRawText: services.scene.latestOcrRawText,
      now: now,
      speechChannelBusy: services.audio.isSpeechBusy,
    );
    _lastEvaluation = eval;
    // Reddedilen banknot da sayılır: OCR, kuralın söylemediği tutarı söylemesin.
    if (eval.items.isNotEmpty) _lastVisionHitAt = now;

    host.showDetections(eval.items.map((e) => e.detection).toList());
    host.showAlert(null);
    if (eval.items.isNotEmpty) {
      host.showStatus(eval.safeText);
    } else if (!host.isListening &&
        !host.isDropBeaconActive &&
        now.difference(_lastVisionHitAt) >= scanningBannerDelay) {
      host.showStatus('TL Madeni Para ve Banknot taranıyor...');
    }

    if (!feedbackSuppressed && eval.shouldSpeak) {
      unawaited(services.haptics.triggerModeSwitch());
      unawaited(
        services.audio.speak(
          eval.summaryText,
          priority: AudioPriority.normalAnnouncement,
        ),
      );
    }
  }

  @override
  void onMoneyResult(MoneyResult result, DateTime now) {
    _usesParaTanima = true;
    if (result.items.isNotEmpty) _lastVisionHitAt = now;

    host.showDetections(result.items.map(toDetection).toList());
    host.showAlert(null);

    _emptyFrames = result.isEmpty ? _emptyFrames + 1 : 0;
    if (_emptyFrames >= session.neededEmpty && !session.isCounting) {
      _lastSaid = null;
      _pendingSpeech = null;
    }

    final say = session.add(result);
    if (say != null) {
      if (result.items.isNotEmpty || session.isCounting) _lastSaid = say;
      host.showStatus(say);
    } else if (result.items.isNotEmpty) {
      // Oturum henüz karar vermedi: doğrulanmamış tutar ekrana yazılmaz.
      host.showStatus(_lastSaid ?? verifyingText);
    } else if (!host.isListening &&
        !host.isDropBeaconActive &&
        now.difference(_lastVisionHitAt) >= scanningBannerDelay) {
      host.showStatus('TL Madeni Para ve Banknot taranıyor...');
    }

    if (feedbackSuppressed) {
      _pendingSpeech = null;
      return;
    }
    if (say != null) {
      unawaited(services.haptics.triggerModeSwitch());
      // Saymada her cümle ayrı bir adımdır, kaybolmaz; toplamda yenisi geçerlidir.
      final waiting = _pendingSpeech;
      _pendingSpeech = session.isCounting && waiting != null ? '$waiting $say' : say;
    }
    unawaited(_speakPending());
  }

  Future<void> _speakPending() async {
    final text = _pendingSpeech;
    if (text == null || _speechInFlight) return;
    _speechInFlight = true; // istek sonuçlanmadan aynı cümle yeniden gönderilmez
    try {
      final spoken = await services.audio.speak(
        text,
        priority: AudioPriority.normalAnnouncement,
      );
      if (spoken && _pendingSpeech == text) _pendingSpeech = null;
    } finally {
      _speechInFlight = false;
    }
  }

  /// Kutu çizimi için: etiketler eski motorla aynı (`coin_50`, `banknote_100`).
  static DetectionResult toDetection(MoneyItem item) {
    final label = item.isCoin ? 'coin_${item.kurus}' : 'banknote_${item.kurus ~/ 100}';
    return DetectionResult(
      label: label,
      confidence: item.confidence,
      left: item.box.left,
      top: item.box.top,
      right: item.box.right,
      bottom: item.box.bottom,
    );
  }

  // --- "Tek tek say" sesli komutları (Bilal'in MoneySession'ı) ---

  /// "Saymaya başla": her para tek tek gösterilip toplama eklenir.
  String startCounting() => _remember(session.startCounting());

  /// "Saymayı bitir": toplamı söyler ve saymayı kapatır.
  String finishCounting() => _remember(session.finishCounting());

  /// "Sonuncuyu sil": son eklenen parayı toplamdan çıkarır.
  String undoLast() => session.isCounting
      ? _remember(session.undo())
      : 'Tek tek sayma açık değil. Saymaya başla de.';

  /// "Toplam ne kadar": sayma sürüyorsa ara toplam, değilse son okunan toplam.
  String describeTotal() {
    if (session.isCounting) {
      if (session.steps == 0) return 'Henüz para eklenmedi. Parayı kameranın altına koyun.';
      return 'Şu ana kadar toplam ${moneyText(session.sumKurus)}. ${describe(session.sumCounts)}.';
    }
    return buildSummary();
  }

  /// "Sıfırla": sayılanları ve son okumayı unutur.
  String resetCounting() {
    session.reset();
    _lastSaid = null;
    _pendingSpeech = null;
    return 'Sayma sıfırlandı.';
  }

  String _remember(String text) {
    _lastSaid = text;
    _pendingSpeech = null; // komutun cevabı güncel durumu zaten söylüyor
    host.showStatus(text);
    return text;
  }

  @override
  void onOcrResult(OcrScanResult result, DateTime now) {
    if (feedbackSuppressed) return;
    // para_tanima tutarı kendi doğrular; OCR'ın doğrulanmamış tutarı karışmasın.
    if (_usesParaTanima) return;
    if (now.difference(_lastVisionHitAt) < ocrQuietAfterVisionHit) return;
    final currency = result.currencyText;
    if (currency == null) return;
    host.showStatus('Para: $currency');
    unawaited(
      services.audio.speak(
        currency,
        priority: AudioPriority.normalAnnouncement,
      ),
    );
  }

  @override
  void onExit() {
    _lastEvaluation = null;
    _lastSaid = null;
    _pendingSpeech = null;
    _emptyFrames = 0;
    session.reset();
  }

  @override
  String buildSummary() {
    if (_usesParaTanima) {
      if (session.isCounting) return describeTotal();
      return _lastSaid ??
          'Kamera önünde henüz Türk lirası algılanmadı. Telefonu paranın otuz santim üstünde tut.';
    }
    final eval = _lastEvaluation;
    return eval != null && eval.items.isNotEmpty
        ? eval.safeText
        : 'Kamera önünde henüz Türk lirası algılanmadı. Paraları kameraya yaklaştır.';
  }
}
