import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:para_tanima/para_tanima.dart';

import '../../../core/engines/currency_parser.dart';
import '../../../core/models/app_mode.dart';
import '../../../core/models/detection_result.dart';
import '../../../core/models/money.dart';
import '../../../services/audio/audio_coordinator.dart';
import '../../../services/audio/binaural_synthesizer.dart' show Earcon;
import '../../../services/vision/ocr_vision_service.dart';
import '../../market/domain/consensus.dart';
import '../../market/domain/packaging_text.dart';
import '../../money/domain/change_question.dart';
import '../../money/domain/denomination.dart';
import '../../money/domain/money_privacy.dart';
import '../../money/domain/money_tally.dart';
import '../../money/domain/receipt_text_reader.dart';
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

  /// Ekrandaki toplam paneli bunu dinler.
  ValueListenable<MoneyTally> get tally => _tally;
  final ValueNotifier<MoneyTally> _tally = ValueNotifier<MoneyTally>(const MoneyTally());

  /// Biten saymanın sonucu; yeni para doğrulanınca silinir.
  MoneyTally? _finished;

  /// [frame] az önce okunan karedir: içinde yeni para varsa doğrulanmadan önce
  /// "okunuyor" diye gösterilir. Tek karede kaçan para toplamı düşürmez.
  void _updateTally([MoneyResult? frame]) {
    if (frame != null && !_receipt && !session.isCounting) {
      final visible = session.visibleCounts;
      final shown = visible.isEmpty ? _finished?.counts ?? visible : visible;
      if (frame.counts.entries.any((e) => e.value > (shown[e.key] ?? 0))) {
        _tally.value = MoneyTally(phase: TallyPhase.reading, kurus: frame.totalKurus, counts: frame.counts);
        return;
      }
    }
    if (session.visibleCounts.isNotEmpty) _finished = null;
    _tally.value = _receipt
        ? const MoneyTally(phase: TallyPhase.receipt)
        : session.isCounting
        ? MoneyTally(phase: TallyPhase.counting, kurus: session.sumKurus, counts: session.sumCounts)
        : _finished ?? MoneyTally(kurus: session.visibleKurus, counts: session.visibleCounts);
  }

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

  /// Canlıda madeni paralar da sayılır; "madeni paraları kapat" ile kapanır.
  /// (Ölçüm yalnızca banknotları sayar: [MoneyFeatureFlags.defaults].)
  MoneyFeatureFlags flags = const MoneyFeatureFlags(coinsEnabled: true);
  DateTime _lastCoinNoticeAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastQualityHintAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// Fiş / POS ekranı okuma açık mı?
  bool _receipt = false;
  final ReadingConsensus<Money> _receiptTotals = ReadingConsensus<Money>();
  Money? _spokenReceipt;
  DateTime? _receiptSince;

  /// "100 verdim, tutar 65" sorusundan beklenen para üstü; sayım bitince denetlenir.
  Money? _expectedChange;

  /// Kullanıcının kendi söylediği tutarlardan çıkan cevap; gizlenmesi gerekmez.
  String? publicAnswer;

  static const String coinNotice = 'Madeni paraları saymıyorum. Saymam için madeni paraları aç de.';

  @override
  List<String> get subFunctions => const <String>['Tek okuma', 'Toplam sayma', 'Fiş ve POS'];

  @override
  int get subFunctionIndex => _receipt ? 2 : (session.isCounting ? 1 : 0);

  @override
  Future<String> selectSubFunction(int index) async {
    final counted = index != 1 && session.isCounting && session.steps > 0 ? '${finishCounting()} ' : '';
    if (index != 1 && session.isCounting) session.reset();
    _setReceipt(index == 2);
    return switch (index) {
      1 => startCounting(),
      2 => '${counted}Fiş ve POS. Fişin toplam yazan yerini ya da POS ekranını kameraya tutun.',
      _ => '${counted}Tek okuma. Parayı kameraya gösterin.',
    };
  }

  void _setReceipt(bool on) {
    _receipt = on;
    _receiptTotals.clear();
    _spokenReceipt = null;
    _receiptSince = null;
    _lastSaid = null;
    _pendingSpeech = null;
    services.setMoneyScanning?.call(!on);
    _updateTally();
  }

  @override
  String? stopActive() {
    if (_receipt) {
      _setReceipt(false);
      return 'Fiş okuma kapandı.';
    }
    return session.isCounting ? finishCounting() : null;
  }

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
    if (_receipt) return;
    if (_isUnclear(result)) {
      // Karanlık ya da bulanık karedeki tutara güvenilmez. Kare oturuma hiç
      // verilmez: "para kaldırıldı" sanılırsa aynı banknot iki kez sayılırdı.
      _guide(result, now);
      return;
    }
    result = _withoutCoins(result, now);
    if (result.items.isNotEmpty) _lastVisionHitAt = now;

    host.showDetections(result.items.map(toDetection).toList());
    host.showAlert(null);

    _emptyFrames = result.isEmpty ? _emptyFrames + 1 : 0;
    if (_emptyFrames >= session.neededEmpty && !session.isCounting) {
      _lastSaid = null;
      _pendingSpeech = null;
    }

    final say = session.add(result);
    _updateTally(result);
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

  /// `para_tanima`'nın kendi yönlendirmesinde kullandığı sınırlar.
  static bool _isUnclear(MoneyResult r) => r.items.isNotEmpty && (r.brightness < 45 || r.sharpness < 5);

  void _guide(MoneyResult r, DateTime now) {
    if (feedbackSuppressed || now.difference(_lastQualityHintAt) < const Duration(seconds: 6)) return;
    _lastQualityHintAt = now;
    final hint = r.brightness < 45
        ? 'Para var ama ortam karanlık, tutarı söyleyemem. Feneri aç de ya da ışığa yaklaşın.'
        : 'Para var ama görüntü bulanık, tutarı söyleyemem. Telefonu sabit tutun.';
    host.showStatus(hint);
    unawaited(services.audio.speak(hint, priority: AudioPriority.normalAnnouncement));
  }

  MoneyResult _withoutCoins(MoneyResult r, DateTime now) {
    if (flags.coinsEnabled || !r.items.any((i) => i.isCoin)) return r;
    if (!feedbackSuppressed && now.difference(_lastCoinNoticeAt) > const Duration(seconds: 20)) {
      _lastCoinNoticeAt = now;
      unawaited(services.audio.speak(coinNotice, priority: AudioPriority.normalAnnouncement));
    }
    return MoneyResult(
      items: <MoneyItem>[for (final i in r.items) if (!i.isCoin) i],
      brightness: r.brightness,
      sharpness: r.sharpness,
      elapsed: r.elapsed,
      stages: r.stages,
      stacked: r.stacked,
      unexplained: r.unexplained,
    );
  }

  Future<void> _speakPending() async {
    final text = _pendingSpeech;
    if (text == null || _speechInFlight) return;
    _speechInFlight = true; // istek sonuçlanmadan aynı cümle yeniden gönderilmez
    try {
      final spoken = await services.audio.speak(
        text,
        priority: MoneyPrivacy.mentionsAmount(text)
            ? AudioPriority.criticalResult
            : AudioPriority.normalAnnouncement,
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
  String startCounting() {
    if (_receipt) _setReceipt(false);
    _finished = null;
    return _remember(session.startCounting());
  }

  /// "Saymayı bitir": toplamı söyler ve saymayı kapatır.
  String finishCounting() {
    final counted = Money(session.sumKurus);
    final expected = session.steps > 0 ? _expectedChange : null;
    if (session.steps > 0) {
      _expectedChange = null;
      _finished = MoneyTally(phase: TallyPhase.finished, kurus: session.sumKurus, counts: session.sumCounts);
    }
    final text = session.finishCounting();
    if (expected == null) return _remember(text);
    final verdict = counted == expected
        ? 'Para üstü doğru.'
        : counted.kurus < expected.kurus
        ? 'Dikkat, ${Money(expected.kurus - counted.kurus).spoken} eksik.'
        : 'Dikkat, ${Money(counted.kurus - expected.kurus).spoken} fazla.';
    return _remember('$text $verdict');
  }

  /// "100 verdim, tutar 65, para üstü kaç?"
  String answerChange(String question) {
    final parsed = ChangeQuestion.parse(question);
    if (parsed == null) {
      return publicAnswer = 'Ne verdiğinizi ve tutarı birlikte söyleyin. Örneğin, 200 verdim, tutar 130.';
    }
    _expectedChange = parsed.change;
    return publicAnswer = parsed.answer;
  }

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
    _finished = null;
    _lastSaid = null;
    _pendingSpeech = null;
    _updateTally();
    return 'Sayma sıfırlandı.';
  }

  String _remember(String text) {
    _lastSaid = text;
    _pendingSpeech = null; // komutun cevabı güncel durumu zaten söylüyor
    _updateTally();
    host.showStatus(text);
    return text;
  }

  @override
  void onOcrResult(OcrScanResult result, DateTime now) {
    if (_receipt) {
      _readReceipt(result, now);
      return;
    }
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

  /// Toplam, iki ayrı karede aynı okunmadan söylenmez.
  void _readReceipt(OcrScanResult result, DateTime now) {
    final since = _receiptSince ??= now;
    final reading = ReceiptTextReader.parse(
      PackagingText(
        lines: <PackagingLine>[
          for (final l in result.lines)
            PackagingLine(l.text, left: l.left, top: l.top, right: l.right, bottom: l.bottom, confidence: l.confidence),
        ],
      ),
    );
    final total = reading.total;
    if (total != null) _receiptTotals.add(total, now);
    final confirmed = _receiptTotals.confirmed(now);
    if (confirmed != null) {
      _receiptSince = now;
      if (confirmed == _spokenReceipt) return;
      _spokenReceipt = confirmed;
      _lastSaid = 'Toplam tutar ${confirmed.spoken} yazıyor.';
      host.showStatus(_lastSaid!);
      if (feedbackSuppressed) return;
      _pendingSpeech = _lastSaid;
      unawaited(services.haptics.triggerModeSwitch());
      unawaited(_speakPending());
      return;
    }
    if (_pendingSpeech != null) unawaited(_speakPending());
    if (feedbackSuppressed || _spokenReceipt != null || now.difference(since) < const Duration(seconds: 8)) return;
    _receiptSince = now;
    final hint = reading.problem == ReceiptProblem.ambiguous
        ? 'Birden fazla toplam görüyorum, hangisi emin değilim. Yalnızca son toplam satırını gösterin.'
        : 'Toplam tutarı net okuyamadım. Fişi düz tutup biraz yaklaştırın.';
    host.showStatus(hint);
    unawaited(services.audio.speak(hint, priority: AudioPriority.normalAnnouncement));
  }

  @override
  void onExit() {
    if (_receipt) _setReceipt(false);
    _expectedChange = null;
    publicAnswer = null;
    _lastEvaluation = null;
    _lastSaid = null;
    _pendingSpeech = null;
    _emptyFrames = 0;
    _finished = null;
    session.reset();
    _updateTally();
  }

  @override
  String buildSummary() {
    if (_receipt) return _lastSaid ?? 'Fiş okuma açık. Toplam yazan yeri kameraya tutun.';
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
