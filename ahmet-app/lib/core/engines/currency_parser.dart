import 'dart:math' as math;

import '../../features/money/domain/banknote_decision.dart';
import '../models/detection_result.dart';

/// Tek bir tespit edilen Türk Lirası madeni parası veya banknotu.
class CurrencyItem {
  const CurrencyItem({
    required this.code,
    required this.shortTag,
    required this.spokenSingular,
    required this.spokenPluralUnit,
    required this.valueKurus,
    required this.isCoin,
    required this.detection,
  });

  final String code;
  final String shortTag;
  final String spokenSingular;
  final String spokenPluralUnit;
  final int valueKurus;
  final bool isCoin;
  final DetectionResult detection;
}

/// Çift YOLO (madeni para + banknot) değerlendirme çıktısı.
class CurrencyEvaluation {
  const CurrencyEvaluation({
    required this.items,
    required this.totalKurus,
    required this.summaryText,
    required this.shouldSpeak,
    this.isConfirmed = false,
    this.banknoteOutcome = DecisionOutcome.none,
  });

  /// Kutuları çizilecek paralar. [isBlocked] iken de doludur.
  final List<CurrencyItem> items;

  /// Söylenebilir toplam; [isBlocked] iken 0.
  final int totalKurus;

  /// Tutar cümlesi; [isBlocked] iken tutar içermeyen yönlendirme.
  final String summaryText;
  final bool shouldSpeak;

  /// Aynı sonuç yeterince karede görüldü mü? Tutar bundan önce gösterilmez.
  final bool isConfirmed;

  /// Banknotlar için güvenlik kuralının ([BanknoteDecider]) sonucu.
  final DecisionOutcome banknoteOutcome;

  /// Banknot görünüyor ama kural tutarın söylenmesine izin vermiyor.
  bool get isBlocked =>
      banknoteOutcome != DecisionOutcome.none &&
      banknoteOutcome != DecisionOutcome.accepted;

  static const String verifyingText = 'Para doğrulanıyor, telefonu sabit tut.';

  /// Ekranda ve özette kullanılacak, doğrulanmamış tutar içermeyen metin.
  String get safeText => isBlocked || isConfirmed ? summaryText : verifyingText;

  bool get isEmpty => items.isEmpty;
}

/// Türk Lirası banknot OCR ayrıştırıcısı (5, 10, 20, 50, 100, 200 TL + madeni 5 TL ipucu).
///
/// Ekip reposundaki `CurrencyRecognizer.kt` mantığını temel alır ve
/// sahte pozitifleri azaltmak için bağlam + cooldown doğrulaması uygular.
class CurrencyParser {
  CurrencyParser({
    this.cooldown = const Duration(milliseconds: 3500),
  });

  final Duration cooldown;

  static const Set<String> validDenominations = <String>{
    '200',
    '100',
    '50',
    '20',
    '10',
    '5',
  };

  static const List<String> _banknoteContextHints = <String>[
    'TÜRK',
    'TURK',
    'LİRA',
    'LIRA',
    'MERKEZ',
    'BANKASI',
    'BANK',
    'TL',
    '₺',
  ];

  String? _lastSpoken;
  DateTime? _lastSpokenAt;

  /// OCR metninden Türk Lirası kupürünü ayıklar.
  ///
  /// [requireContext] true ise metinde "TÜRK / LİRA / MERKEZ / BANKASI / TL / ₺"
  /// ipuçlarından en az biri aranır (rastgele tabeladaki "50" sayısını para sanmamak için).
  static String? parseFromText(
    String rawText, {
    bool requireContext = true,
  }) {
    if (rawText.trim().isEmpty) return null;

    final upper = rawText.toUpperCase();
    final hasContext = _banknoteContextHints.any(upper.contains);

    if (requireContext && !hasContext) {
      return null;
    }

    // Büyük kupürleri önce kontrol et ("200" içindeki "20"yi yanlış seçmemek için).
    final match = RegExp(r'\b(200|100|50|20|10|5)\b').firstMatch(upper);
    if (match != null) {
      return '${match.group(1)} Türk Lirası';
    }

    // Ayrık token taraması
    for (final token in upper.split(RegExp(r'\s+'))) {
      final digits = token.replaceAll(RegExp(r'[^0-9]'), '');
      if (validDenominations.contains(digits)) {
        return '$digits Türk Lirası';
      }
    }

    return null;
  }

  /// Cooldown kontrolüyle seslendirilecek banknot bilgisini döner.
  String? evaluateWithCooldown(
    String rawText, {
    bool requireContext = true,
    DateTime? now,
  }) {
    final parsed = parseFromText(rawText, requireContext: requireContext);
    if (parsed == null) return null;

    final currentTime = now ?? DateTime.now();
    if (parsed == _lastSpoken &&
        _lastSpokenAt != null &&
        currentTime.difference(_lastSpokenAt!) < cooldown) {
      return null;
    }

    _lastSpoken = parsed;
    _lastSpokenAt = currentTime;
    return parsed;
  }

  void reset() {
    _lastSpoken = null;
    _lastSpokenAt = null;
  }
}

/// Çift YOLO (`tr_coins_yolov8_640.tflite` + `tr_banknotes_yolov8.tflite`) +
/// akıllı 5 TL madeni para ayrıştırıcısı + banknot içi sahte madeni para filtresi +
/// 2-kare kararlılık ve Türkçe toplam tutar seslendirme motoru.
///
/// Banknot tutarı yalnızca [BanknoteDecider] kabul ederse ve iki kare üst üste
/// aynı sonuç çıkarsa söylenir. Kabul edilmeyen banknot varken madeni para
/// toplamı da söylenmez, çünkü toplam eksik olurdu.
class CurrencyVisionEngine {
  CurrencyVisionEngine({
    this.repeatCooldown = const Duration(milliseconds: 3800),
    this.immediateConfidence = 0.72,
    this.stabilityWindow = const Duration(milliseconds: 1600),
    this.banknoteDecider = const BanknoteDecider(),
  });

  final Duration repeatCooldown;

  /// Bu güvenin üstünde yalnızca madeni para olan kare tek başına yeter.
  /// Banknot varsa kullanılmaz; banknot her zaman iki kare ister.
  final double immediateConfidence;
  final Duration stabilityWindow;
  final BanknoteDecider banknoteDecider;

  String? _pendingSignature;
  int _pendingFrames = 0;
  DateTime _pendingAt = DateTime.fromMillisecondsSinceEpoch(0);

  String? _lastSpokenSignature;
  DateTime _lastSpokenAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// Ham madeni para / banknot YOLO etiketini standart [CurrencyItem]'a çevirir.
  static CurrencyItem? parseDetection(DetectionResult det) {
    final raw = det.label.trim().toLowerCase();
    final isCoinPrefix = raw.startsWith('coin_');
    final isBankPrefix = raw.startsWith('banknote_');
    final core = isCoinPrefix
        ? raw.substring(5)
        : isBankPrefix
            ? raw.substring(9)
            : raw;

    if (isCoinPrefix || (!isBankPrefix && _coinMeta.containsKey(core))) {
      final spec = _coinMeta[core];
      if (spec == null) return null;
      return CurrencyItem(
        code: spec.code,
        shortTag: spec.shortTag,
        spokenSingular: spec.spokenSingular,
        spokenPluralUnit: spec.spokenPluralUnit,
        valueKurus: spec.valueKurus,
        isCoin: true,
        detection: det,
      );
    }

    final bankSpec = _banknoteMeta[core];
    if (bankSpec == null) return null;
    return CurrencyItem(
      code: bankSpec.code,
      shortTag: bankSpec.shortTag,
      spokenSingular: bankSpec.spokenSingular,
      spokenPluralUnit: bankSpec.spokenPluralUnit,
      valueKurus: bankSpec.valueKurus,
      isCoin: false,
      detection: det,
    );
  }

  /// Ekrandaki kutu etiketi için kısa Türkçe etiket (`1 TL`, `50 kr`, `100 TL`, `5 TL MADENİ`).
  static String? formatOverlayLabel(DetectionResult det) {
    final item = parseDetection(det);
    if (item == null) return null;
    final pct = (det.confidence * 100).round();
    return '${item.shortTag} %$pct';
  }

  static bool isCurrencyDetection(DetectionResult det) =>
      parseDetection(det) != null;

  /// Kuruş cinsinden toplam tutarı doğal Türkçeye çevirir.
  /// Örn: `100` -> `1 Türk Lirası`, `250` -> `2 lira 50 kuruş`, `75` -> `75 kuruş`.
  static String formatTurkishAmount(int totalKurus) {
    if (totalKurus <= 0) return '0 kuruş';
    final liras = totalKurus ~/ 100;
    final kurus = totalKurus % 100;
    if (liras > 0 && kurus > 0) {
      return '$liras lira $kurus kuruş';
    }
    if (liras > 0) {
      return '$liras Türk Lirası';
    }
    return '$kurus kuruş';
  }

  /// Tek kamera karesindeki madeni para + banknot tespitlerini filtreler,
  /// gerekirse 5 TL madeni para terfisini uygular ve seslendirilecek özeti döner.
  CurrencyEvaluation evaluate({
    required List<DetectionResult> detections,
    String? ocrRawText,
    DateTime? now,
    bool speechChannelBusy = false,
  }) {
    final currentTime = now ?? DateTime.now();

    final parsedCoins = <CurrencyItem>[];
    final parsedBanknotes = <CurrencyItem>[];
    for (final det in detections) {
      final item = parseDetection(det);
      if (item == null) continue;
      if (item.isCoin) {
        parsedCoins.add(item);
      } else {
        parsedBanknotes.add(item);
      }
    }

    // 1. Banknot içi sahte madeni para filtresi (banknot üzerindeki yuvarlak amblem/filigran elenir)
    final cleanCoins = parsedCoins.where((coin) {
      final cx = coin.detection.normalizedCenterX;
      final cy = coin.detection.normalizedCenterY;
      for (final bn in parsedBanknotes) {
        final d = bn.detection;
        if (cx >= d.left && cx <= d.right && cy >= d.top && cy <= d.bottom) {
          return false;
        }
      }
      return true;
    }).toList();

    // 2. Akıllı 5 TL madeni para terfisi:
    //    a) Aynı karede 1 TL ve 5 TL madeni para birlikteyse resmi çap oranı (28.15 / 26.15 = 1.0765)
    //       nedeniyle 5 TL >= 1.055x daha büyük görünür.
    //    b) Banknot yokken OCR "5" + "TÜRK/LİRA/CUMHURİYET/TL" okursa merkezdeki 1 TL -> 5 TL madeni para.
    final refinedCoins = _promoteMetallic5TL(
      cleanCoins,
      hasAnyBanknote: parsedBanknotes.isNotEmpty,
      ocrRawText: ocrRawText,
    );

    // 3. Banknot güvenlik kuralı: emin değilsek tutar söylenmez.
    if (parsedBanknotes.isNotEmpty) {
      final decision = banknoteDecider.decide(
        parsedBanknotes.map((e) => e.detection).toList(),
      );
      if (!decision.isAccepted) {
        return _blocked(
          // Tanınmayan bir banknot etiketi de reddedilir, sessizce geçmez.
          outcome: decision.outcome == DecisionOutcome.none
              ? DecisionOutcome.lowConfidence
              : decision.outcome,
          items: <CurrencyItem>[...parsedBanknotes, ...refinedCoins],
          now: currentTime,
          speechChannelBusy: speechChannelBusy,
        );
      }
      // Kabul edilen tek banknot sayılır; zayıf ikinci adaylar toplama girmez.
      final accepted = decision.best!.detection;
      parsedBanknotes.removeWhere((e) => !identical(e.detection, accepted));
    }

    final allItems = <CurrencyItem>[...parsedBanknotes, ...refinedCoins]
      ..sort((a, b) => b.valueKurus.compareTo(a.valueKurus));

    if (allItems.isEmpty) {
      _pendingSignature = null;
      _pendingFrames = 0;
      return const CurrencyEvaluation(
        items: <CurrencyItem>[],
        totalKurus: 0,
        summaryText: '',
        shouldSpeak: false,
      );
    }

    final totalKurus =
        allItems.fold<int>(0, (sum, item) => sum + item.valueKurus);
    final signature = _buildSignature(allItems);
    final summary = _buildSpokenSummary(allItems, totalKurus);

    // 4. 2-kare titreme önleme (yüksek güvenli madeni para anında geçer,
    //    banknot her zaman iki kare bekler)
    _countFrame(signature, currentTime);

    final minConf = allItems
        .map((e) => e.detection.confidence)
        .reduce((a, b) => math.min(a, b));
    final isConfirmed = _pendingFrames >= 2 ||
        (parsedBanknotes.isEmpty && minConf >= immediateConfidence);
    final shouldSpeak = !speechChannelBusy &&
        isConfirmed &&
        _claimSpeech(signature, currentTime);

    return CurrencyEvaluation(
      items: allItems,
      totalKurus: totalKurus,
      summaryText: summary,
      shouldSpeak: shouldSpeak,
      isConfirmed: isConfirmed,
      banknoteOutcome: parsedBanknotes.isEmpty
          ? DecisionOutcome.none
          : DecisionOutcome.accepted,
    );
  }

  /// Reddedilen banknot: tutar yerine yönlendirme. Çoklu ve çelişkili
  /// banknotta iki kare sonra söylenir; düşük güvende yalnızca ekrana yazılır
  /// ve istenince (çift dokunma) okunur, sürekli konuşup yormaz.
  CurrencyEvaluation _blocked({
    required DecisionOutcome outcome,
    required List<CurrencyItem> items,
    required DateTime now,
    required bool speechChannelBusy,
  }) {
    final signature = 'red:${outcome.code}';
    _countFrame(signature, now);
    final isConfirmed = _pendingFrames >= 2;
    final shouldSpeak = outcome != DecisionOutcome.lowConfidence &&
        !speechChannelBusy &&
        isConfirmed &&
        _claimSpeech(signature, now);
    return CurrencyEvaluation(
      items: items,
      totalKurus: 0,
      summaryText: switch (outcome) {
        DecisionOutcome.multiple =>
          'Birden fazla banknot görüyorum. Tek tek göster.',
        DecisionOutcome.conflicting =>
          'Banknottan emin olamadım. Çevirip tekrar göster.',
        _ => 'Banknotu net göremiyorum. Düz tutup kameraya yaklaştır.',
      },
      shouldSpeak: shouldSpeak,
      isConfirmed: isConfirmed,
      banknoteOutcome: outcome,
    );
  }

  /// Aynı sonucun art arda kaç karede görüldüğünü sayar.
  void _countFrame(String signature, DateTime now) {
    if (_pendingSignature == signature &&
        now.difference(_pendingAt) <= stabilityWindow) {
      _pendingFrames++;
    } else {
      _pendingSignature = signature;
      _pendingFrames = 1;
    }
    _pendingAt = now;
  }

  /// Aynı cümle [repeatCooldown] dolmadan tekrarlanmaz; söylenecekse kaydeder.
  bool _claimSpeech(String signature, DateTime now) {
    if (_lastSpokenSignature == signature &&
        now.difference(_lastSpokenAt) < repeatCooldown) {
      return false;
    }
    _lastSpokenSignature = signature;
    _lastSpokenAt = now;
    return true;
  }

  void reset() {
    _pendingSignature = null;
    _pendingFrames = 0;
    _lastSpokenSignature = null;
    _lastSpokenAt = DateTime.fromMillisecondsSinceEpoch(0);
  }

  List<CurrencyItem> _promoteMetallic5TL(
    List<CurrencyItem> coins, {
    required bool hasAnyBanknote,
    String? ocrRawText,
  }) {
    if (coins.isEmpty) return coins;
    final out = List<CurrencyItem>.of(coins);

    // a) Bağıl çap oranı (1 TL = 26.15 mm, 5 TL = 28.15 mm -> ~1.0765x)
    final oneTlIndices = <int>[];
    for (var i = 0; i < out.length; i++) {
      if (out[i].code == '1TL_coin') {
        oneTlIndices.add(i);
      }
    }
    if (oneTlIndices.length >= 2) {
      final diameters = <int, double>{};
      for (final idx in oneTlIndices) {
        final d = out[idx].detection;
        diameters[idx] = math.max(d.width, d.height);
      }
      final minDiam = diameters.values.reduce(math.min);
      if (minDiam > 0.02) {
        for (final idx in oneTlIndices) {
          final ratio = diameters[idx]! / minDiam;
          if (ratio >= 1.055 && ratio <= 1.18) {
            out[idx] = _toMetallic5TL(out[idx]);
          }
        }
      }
    }

    // b) OCR destekli 5 TL madeni para doğrulaması (banknot yoksa)
    if (!hasAnyBanknote && ocrRawText != null && ocrRawText.trim().isNotEmpty) {
      final upper = ocrRawText.toUpperCase();
      final has5 = RegExp(r'\b5\b').hasMatch(upper);
      final hasTrHint = upper.contains('TÜRK') ||
          upper.contains('TURK') ||
          upper.contains('LİRA') ||
          upper.contains('LIRA') ||
          upper.contains('CUMHUR') ||
          upper.contains('TL');
      if (has5 && hasTrHint) {
        for (var i = 0; i < out.length; i++) {
          if (out[i].code == '1TL_coin') {
            out[i] = _toMetallic5TL(out[i]);
            break;
          }
        }
      }
    }

    return out;
  }

  CurrencyItem _toMetallic5TL(CurrencyItem orig) {
    final det = orig.detection;
    return CurrencyItem(
      code: '5TL_coin',
      shortTag: '5 TL MADENİ',
      spokenSingular: '5 Türk Lirası madeni para.',
      spokenPluralUnit: '5 lira madeni para',
      valueKurus: 500,
      isCoin: true,
      detection: DetectionResult(
        label: 'coin_500',
        confidence: det.confidence,
        left: det.left,
        top: det.top,
        right: det.right,
        bottom: det.bottom,
        depthProximity: det.depthProximity,
        trafficLightColor: det.trafficLightColor,
      ),
    );
  }

  String _buildSignature(List<CurrencyItem> items) {
    final counts = <String, int>{};
    for (final item in items) {
      counts[item.code] = (counts[item.code] ?? 0) + 1;
    }
    final keys = counts.keys.toList()..sort();
    return keys.map((k) => '$k:${counts[k]}').join('|');
  }

  String _buildSpokenSummary(List<CurrencyItem> items, int totalKurus) {
    if (items.length == 1) {
      return items.first.spokenSingular;
    }

    final counts = <String, int>{};
    final sampleByCode = <String, CurrencyItem>{};
    for (final item in items) {
      counts[item.code] = (counts[item.code] ?? 0) + 1;
      sampleByCode[item.code] ??= item;
    }

    final sortedCodes = counts.keys.toList()
      ..sort(
        (a, b) =>
            sampleByCode[b]!.valueKurus.compareTo(sampleByCode[a]!.valueKurus),
      );

    final parts = sortedCodes.map((code) {
      final cnt = counts[code]!;
      final unit = sampleByCode[code]!.spokenPluralUnit;
      return '$cnt adet $unit';
    }).join(', ');

    final totalStr = formatTurkishAmount(totalKurus);
    return '$parts. Toplam $totalStr.';
  }

  static const Map<String, _CurrencySpec> _coinMeta = <String, _CurrencySpec>{
    '5': _CurrencySpec(
      code: '5kr_coin',
      shortTag: '5 kr',
      spokenSingular: '5 kuruş.',
      spokenPluralUnit: '5 kuruş',
      valueKurus: 5,
    ),
    '10': _CurrencySpec(
      code: '10kr_coin',
      shortTag: '10 kr',
      spokenSingular: '10 kuruş.',
      spokenPluralUnit: '10 kuruş',
      valueKurus: 10,
    ),
    '25': _CurrencySpec(
      code: '25kr_coin',
      shortTag: '25 kr',
      spokenSingular: '25 kuruş.',
      spokenPluralUnit: '25 kuruş',
      valueKurus: 25,
    ),
    '50': _CurrencySpec(
      code: '50kr_coin',
      shortTag: '50 kr',
      spokenSingular: '50 kuruş.',
      spokenPluralUnit: '50 kuruş',
      valueKurus: 50,
    ),
    '100': _CurrencySpec(
      code: '1TL_coin',
      shortTag: '1 TL',
      spokenSingular: '1 Türk Lirası madeni para.',
      spokenPluralUnit: '1 lira',
      valueKurus: 100,
    ),
    '500': _CurrencySpec(
      code: '5TL_coin',
      shortTag: '5 TL MADENİ',
      spokenSingular: '5 Türk Lirası madeni para.',
      spokenPluralUnit: '5 lira madeni para',
      valueKurus: 500,
    ),
  };

  static const Map<String, _CurrencySpec> _banknoteMeta =
      <String, _CurrencySpec>{
    '5': _CurrencySpec(
      code: '5TL_note',
      shortTag: '5 TL',
      spokenSingular: '5 Türk Lirası banknot.',
      spokenPluralUnit: '5 lira banknot',
      valueKurus: 500,
    ),
    '5lira': _CurrencySpec(
      code: '5TL_note',
      shortTag: '5 TL',
      spokenSingular: '5 Türk Lirası banknot.',
      spokenPluralUnit: '5 lira banknot',
      valueKurus: 500,
    ),
    '10': _CurrencySpec(
      code: '10TL_note',
      shortTag: '10 TL',
      spokenSingular: '10 Türk Lirası banknot.',
      spokenPluralUnit: '10 lira banknot',
      valueKurus: 1000,
    ),
    '10lira': _CurrencySpec(
      code: '10TL_note',
      shortTag: '10 TL',
      spokenSingular: '10 Türk Lirası banknot.',
      spokenPluralUnit: '10 lira banknot',
      valueKurus: 1000,
    ),
    '20': _CurrencySpec(
      code: '20TL_note',
      shortTag: '20 TL',
      spokenSingular: '20 Türk Lirası banknot.',
      spokenPluralUnit: '20 lira banknot',
      valueKurus: 2000,
    ),
    '20lira': _CurrencySpec(
      code: '20TL_note',
      shortTag: '20 TL',
      spokenSingular: '20 Türk Lirası banknot.',
      spokenPluralUnit: '20 lira banknot',
      valueKurus: 2000,
    ),
    '50': _CurrencySpec(
      code: '50TL_note',
      shortTag: '50 TL',
      spokenSingular: '50 Türk Lirası banknot.',
      spokenPluralUnit: '50 lira banknot',
      valueKurus: 5000,
    ),
    '50lira': _CurrencySpec(
      code: '50TL_note',
      shortTag: '50 TL',
      spokenSingular: '50 Türk Lirası banknot.',
      spokenPluralUnit: '50 lira banknot',
      valueKurus: 5000,
    ),
    '100': _CurrencySpec(
      code: '100TL_note',
      shortTag: '100 TL',
      spokenSingular: '100 Türk Lirası banknot.',
      spokenPluralUnit: '100 lira banknot',
      valueKurus: 10000,
    ),
    '100lira': _CurrencySpec(
      code: '100TL_note',
      shortTag: '100 TL',
      spokenSingular: '100 Türk Lirası banknot.',
      spokenPluralUnit: '100 lira banknot',
      valueKurus: 10000,
    ),
    '200': _CurrencySpec(
      code: '200TL_note',
      shortTag: '200 TL',
      spokenSingular: '200 Türk Lirası banknot.',
      spokenPluralUnit: '200 lira banknot',
      valueKurus: 20000,
    ),
    '200lira': _CurrencySpec(
      code: '200TL_note',
      shortTag: '200 TL',
      spokenSingular: '200 Türk Lirası banknot.',
      spokenPluralUnit: '200 lira banknot',
      valueKurus: 20000,
    ),
  };
}

class _CurrencySpec {
  const _CurrencySpec({
    required this.code,
    required this.shortTag,
    required this.spokenSingular,
    required this.spokenPluralUnit,
    required this.valueKurus,
  });

  final String code;
  final String shortTag;
  final String spokenSingular;
  final String spokenPluralUnit;
  final int valueKurus;
}
