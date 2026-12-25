import 'dart:async';

import '../../../core/text/turkish_text.dart';
import '../../../services/logging/app_logger.dart';
import '../../../services/vision/frame_source.dart';
import '../data/market_database.dart';
import '../data/market_quality_analyzer.dart';
import '../data/market_vlm.dart';
import '../domain/allergen.dart';
import '../domain/barcode.dart';
import '../domain/consensus.dart';
import '../domain/expiry.dart';
import '../domain/market_command.dart';
import '../domain/market_quality.dart';
import '../domain/packaging_parser.dart';
import '../domain/packaging_text.dart';
import '../domain/price_label.dart';
import '../domain/product.dart';
import '../domain/shopping.dart';
import '../evaluation/market_trial_controller.dart';
import '../evaluation/market_trial_log.dart';
import 'market_controller.dart';
import 'product_recognizer.dart';

/// Oturumun kameradan istediği iki şey.
abstract interface class MarketCamera {
  VisionFrame? get latestFrame;

  /// Durup net bir fotoğraf çeker, yazısını okur ve fotoğrafı siler.
  Future<PackagingText?> readPhoto();
}

/// Market modunun iş mantığı: tarama → tanıma → anons → soru-cevap → sepet.
///
/// Arayüz ve ses bilmez; durumunu [MarketUiSink] ile bildirir, sorulara
/// söylenecek cümleyle cevap verir. Kural: tarih, fiyat ve alerjen bilgisi iki
/// ayrı görüntüde aynı okunmadıkça ya da kayıtta olmadıkça söylenmez.
class MarketSession {
  MarketSession({
    required this._recognizer,
    required this._database,
    required this._ui,
    required this._camera,
    this._vlm,
    this._trial,
    this._quality = const MarketQualityAnalyzer(),
    this.readTimeout = const Duration(seconds: 4),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final ProductRecognizer _recognizer;
  final MarketDatabase _database;
  final MarketUiSink _ui;
  final MarketCamera _camera;
  final MarketVlm? _vlm;
  final MarketTrialSink? _trial;
  final MarketQualityAnalyzer _quality;
  final DateTime Function() _clock;

  /// Soru sorulunca ikinci bir okuma için en çok beklenen süre.
  final Duration readTimeout;

  /// Bu süre boyunca ne yazı ne barkod görünürse paket çekilmiş sayılır.
  static const Duration packGoneAfter = Duration(seconds: 10);

  /// Bundan eski ürün "elimdeki ürün" sayılmaz.
  static const Duration productMemory = Duration(minutes: 2);
  static const Duration textMaxAge = Duration(seconds: 8);
  static const Duration firstHintAfter = Duration(seconds: 5);
  static const Duration secondHintAfter = Duration(seconds: 15);
  static const Duration frontNameTimeout = Duration(seconds: 20);

  final ReadingConsensus<ProductBarcode> _barcodes =
      ReadingConsensus<ProductBarcode>(window: const Duration(seconds: 2));
  final ReadingConsensus<ExpiryDate> _expiry = ReadingConsensus<ExpiryDate>();
  final ReadingConsensus<(Money, UnitPrice?)> _prices = ReadingConsensus<(Money, UnitPrice?)>();
  final StreamController<PackagingText> _liveTexts = StreamController<PackagingText>.broadcast();

  // Elde tutulan paket.
  ProductBarcode? _code;
  ProductBarcode? _lookingUp;
  Product? _product;
  RecognitionLayer? _layer;
  bool _productHeld = false;
  DateTime? _productAt;
  DateTime? _packSeenAt;
  DateTime? _searchingSince;
  PackagingText? _text;
  DateTime? _textAt;
  String? _packIngredients;

  /// Paketin okunan bütün karelerinde görülen alerjenler.
  final Set<AllergenHit> _packHits = <AllergenHit>{};
  final Set<DateTime> _labeledDates = <DateTime>{};
  String? _expiryPlace;
  bool _expiredAnnounced = false;
  Set<AllergenHit> _warned = const <AllergenHit>{};
  int _hints = 0;

  // Kayıtta olmayan ürünün adını ön yüzden okuma.
  DateTime? _awaitingFrontUntil;
  bool _awaitingUsedVlm = false;
  List<String> _frontCandidate = const <String>[];
  String? _readName;

  (PriceLabel, DateTime)? _lastPrice;
  Future<Set<Allergen>>? _profile;
  Future<String> Function()? _undo;

  MarketTask _task = MarketTask.productScan;
  ScanStatus _status = ScanStatus.idle;
  MarketError? _error;
  MarketQualityIssue? _issue;
  bool _active = false;

  /// Soru cevaplanırken canlı akış araya girip aynı şeyi söylemesin.
  bool _answering = false;

  // --- Yaşam döngüsü ---------------------------------------------------------

  void enter() {
    if (_active) return;
    _active = true;
    _task = MarketTask.productScan;
    _status = ScanStatus.idle;
    _report();
  }

  /// Moddan çıkınca eldeki paket unutulur; sepet, liste ve profil kalır.
  void exit() {
    if (!_active) return;
    _active = false;
    _trial?.packGone(_clock());
    _resetPack();
    _code = null;
    _lookingUp = null;
    _product = null;
    _productHeld = false;
    _layer = null;
    _packSeenAt = null;
    _error = null;
    _issue = null;
    _status = ScanStatus.idle;
    _report();
  }

  Future<void> dispose() => _liveTexts.close();

  MarketTask get task => _task;

  /// Dikey kaydırmayla alt işlev seçimi. Fiyat ve ambalaj seçilince soru
  /// beklenmez: kullanıcı ne yapacağını duyar, okumayı kendisi başlatır.
  String selectTask(MarketTask task) {
    _task = task;
    _report();
    return switch (task) {
      MarketTask.productScan => 'Ürün tarama. Barkodu kameraya tutun.',
      MarketTask.packageReading => 'Tarih ve alerjen. Paketi tutup son kullanma tarihini veya alerjenleri sorun.',
      MarketTask.priceLabel => 'Fiyat etiketi. Etikete tutup fiyatı ne kadar diye sorun.',
      MarketTask.cart => 'Sepet ve liste. Sepette ne var veya listemde ne kaldı diye sorun.',
    };
  }

  Future<Set<Allergen>> _loadProfile() => _profile ??= _database.allergenProfile().onError((Object e, StackTrace st) {
        log.warning('Market', 'Alerji profili okunamadı', e, st);
        _profile = null;
        return const <Allergen>{};
      });

  /// Ayar sayfasında profil değişince.
  void profileChanged() => _profile = null;

  void _resetPack() {
    _forgetIngredients();
    _forgetExpiry();
    _expiredAnnounced = false;
    _warned = const <AllergenHit>{};
    _hints = 0;
    _searchingSince = null;
    _awaitingFrontUntil = null;
    _awaitingUsedVlm = false;
    _frontCandidate = const <String>[];
    _readName = null;
    _text = null;
    _textAt = null;
    _prices.clear();
  }

  void _forgetIngredients() {
    _packIngredients = null;
    _packHits.clear();
  }

  void _forgetExpiry() {
    _expiry.clear();
    _labeledDates.clear();
    _expiryPlace = null;
  }

  /// Kayıt + bu pakette okunanlar.
  AllergenAnalysis get _analysis =>
      AllergenAnalysis.of(product: _held, ingredientsOnPack: _packIngredients, packHits: _packHits);

  /// Yeni bir paket görünürse eskisinin bilgisi ona ait sanılmasın.
  void _touchPack(DateTime now) {
    final last = _packSeenAt;
    _packSeenAt = now;
    if (last != null && now.difference(last) < packGoneAfter) return;
    if (last != null) _trial?.packGone(last);
    _resetPack();
    _productHeld = false;
    _code = null;
    _lookingUp = null;
    _status = ScanStatus.idle;
    _trial?.packSeen(now);
    _report();
  }

  void _report() => _ui.report(
        MarketUiState(
          aktifAltIslev: _task,
          taramaDurumu: _status,
          bulunanUrun: _productHeld ? _product : null,
          aktifKatman: _productHeld ? _layer : null,
          alerjenUyarisi: _warned,
          hataDurumu: _error,
          kaliteSorunu: _issue,
        ),
      );

  // --- Canlı akış: barkod ----------------------------------------------------

  void onBarcode(ProductBarcode code, DateTime now) {
    enter();
    _touchPack(now);
    if (code == _code) {
      if (_productHeld) _productAt = now;
      return;
    }
    _barcodes.add(code, now);
    final confirmed = _barcodes.confirmed(now);
    if (confirmed == null || confirmed == _lookingUp) return;
    unawaited(_identify(confirmed, now));
  }

  Future<void> _identify(ProductBarcode code, DateTime now) async {
    _lookingUp = code;
    // Önceki paketin tarihi ve içindekileri yeni barkoda taşınmaz.
    _resetPack();
    _code = code;
    _product = null;
    _productHeld = false;
    _task = MarketTask.productScan;
    _status = ScanStatus.lookingUp;
    _error = null;
    _issue = null;
    _report();

    final result = await _recognizer.recognize(code);
    final profile = await _loadProfile();
    if (_lookingUp != code) return; // bu sırada başka ürün okutuldu
    _lookingUp = null;
    if (!_active || _code != code) return;
    final at = _clock();

    final product = result.product;
    if (product != null) {
      _product = product;
      _layer = result.layer;
      _productHeld = true;
      _productAt = at;
      _status = ScanStatus.found;
      _trial?.productResult(query: code.value, layer: result.layer, at: at);
      final (sentence, warned) = _allergenPart(profile);
      _ui.announce(
        <String>[if (warned) sentence, '${product.spokenTitle}.', if (!warned && sentence.isNotEmpty) sentence].join(' '),
        important: true,
        cue: warned ? MarketCue.allergen : MarketCue.found,
      );
      _report();
      return;
    }

    _status = ScanStatus.notFound;
    _error = result.status == ProductLookupStatus.offline ? MarketError.offline : null;
    _awaitingFrontUntil = at.add(frontNameTimeout);
    _trial
      ?..productResult(
        query: code.value,
        at: at,
        error: result.status == ProductLookupStatus.offline ? 'cevrimdisi' : 'kayitta_yok',
      )
      ..guidanceGiven();
    final reason = switch (result.status) {
      ProductLookupStatus.offline => 'İnternete ulaşamadım, ürün telefondaki kayıtlarda da yok.',
      ProductLookupStatus.storeInternal => 'Bu, mağazanın kendi barkodu, ürün kayıtlarında bulunmaz.',
      _ => 'Bu ürün kayıtlarda yok.',
    };
    _ui.announce('$reason Ön yüzünü kameraya tutun, adını okuyayım.', important: true, cue: MarketCue.error);
    _report();
  }

  /// Anonsun alerjen bölümü ve bunun bir uyarı olup olmadığı.
  (String, bool) _allergenPart(Set<Allergen> profile) {
    if (profile.isEmpty) return ('', false);
    final analysis = _analysis;
    final hits = analysis.matching(profile);
    if (hits.isNotEmpty) {
      _warned = hits;
      return (AllergenAnalysis.warningSentence(hits), true);
    }
    return (
      analysis.hasEvidence
          ? 'Kayıtta profilinizdeki alerjenler görünmüyor, yine de paketten doğrulayın.'
          : AllergenAnalysis.unverified,
      false,
    );
  }

  // --- Canlı akış: yazı ------------------------------------------------------

  void onPackagingText(PackagingText text, DateTime now) {
    if (text.isEmpty) return;
    enter();
    _touchPack(now);
    _learn(text, now);
    if (!_liveTexts.isClosed) _liveTexts.add(text);
    unawaited(_watchPack(text, now));
  }

  /// Okunan yazıdan kalıcı bilgi toplar (canlı kare ve fotoğraf ortak).
  void _learn(PackagingText text, DateTime now) {
    _text = text;
    _textAt = now;
    final ingredients = PackagingParser.ingredients(text);
    if (ingredients != null) {
      _packHits.addAll(AllergenAnalysis.of(ingredientsOnPack: ingredients).hits);
      if (ingredients.length > (_packIngredients?.length ?? 0)) _packIngredients = ingredients;
    }
    final scan = ExpiryParser.parse(text.fullText, now: now);
    _expiryPlace = scan.placeHint ?? _expiryPlace;
    final date = scan.date;
    if (date != null) {
      if (date.labeled) _labeledDates.add(date.lastDay);
      _expiry.add(ExpiryDate(lastDay: date.lastDay, monthOnly: date.monthOnly, labeled: false), now);
    }
    if (_task == MarketTask.priceLabel) {
      final label = PriceLabelParser.parse(text);
      if (label.isClear) _prices.add((label.price!, label.unitPrice), now);
    }
  }

  ExpiryDate? _confirmedExpiry(DateTime now) {
    final d = _expiry.confirmed(now);
    return d == null
        ? null
        : ExpiryDate(lastDay: d.lastDay, monthOnly: d.monthOnly, labeled: _labeledDates.contains(d.lastDay));
  }

  Future<void> _watchPack(PackagingText text, DateTime now) async {
    final profile = await _loadProfile();
    if (!_active || _packSeenAt == null || _answering) return;

    // İçindekiler okununca profildeki alerjen kendiliğinden uyarılır.
    if (profile.isNotEmpty && _packHits.isNotEmpty) {
      final hits = _analysis.matching(profile);
      final known = _warned.map((h) => h.allergen).toSet();
      if (hits.any((h) => !known.contains(h.allergen))) {
        _warned = hits;
        _ui.announce(AllergenAnalysis.warningSentence(hits), important: true, cue: MarketCue.allergen);
        _report();
      }
    }

    // Yalnızca açıkça görünen ve geçmiş tarih kendiliğinden söylenir.
    final expiry = _confirmedExpiry(now);
    if (!_expiredAnnounced && expiry != null && expiry.labeled && expiry.isExpired(now)) {
      _expiredAnnounced = true;
      _ui.announce('Dikkat, son kullanma tarihi geçmiş: ${expiry.spoken}.', important: true, cue: MarketCue.error);
    }

    if (_awaitingFrontUntil != null) {
      await _readFrontName(text, now);
    } else if (_task == MarketTask.productScan && _status == ScanStatus.idle && _lookingUp == null) {
      await _helpFindBarcode(now);
    }
  }

  Future<void> _helpFindBarcode(DateTime now) async {
    final since = _searchingSince ??= now;
    final elapsed = now.difference(since);
    if (_hints == 0 && elapsed >= firstHintAfter) {
      _hints = 1;
      final q = await _measure();
      if (_status != ScanStatus.idle) return;
      _trial?.guidanceGiven();
      _ui.announce(
        q?.issue == null
            ? 'Barkod henüz görünmüyor, paketi yavaşça çevirin.'
            : 'Barkod henüz görünmüyor. ${RetakeGuidance.action(q)}',
      );
    } else if (_hints == 1 && elapsed >= secondHintAfter) {
      _hints = 2;
      _ui.announce('Barkodu bulamadım. Paketteki yazıyı okumam için ne yazıyor deyin.');
    }
  }

  /// Büyük harfli ön yüz yazısı iki karede benzer okununca söylenir.
  Future<void> _readFrontName(PackagingText text, DateTime now) async {
    final until = _awaitingFrontUntil!;
    if (now.isAfter(until)) {
      _awaitingFrontUntil = null;
      _ui.announce('Ürünün adını okuyamadım. Adını biliyorsanız, ürünü ekmek olarak kaydet gibi söyleyin.');
      return;
    }
    final names = PackagingParser.headline(text);
    final tallest = text.lines.fold<double>(0, (m, l) => l.height > m ? l.height : m);
    // Arka yüzdeki küçük yazılar (üretici adresi) ürün adı değildir.
    if (names.isNotEmpty && tallest >= 0.035) {
      final same = _frontCandidate.isNotEmpty && ItemNames.overlap(names.join(' '), _frontCandidate.join(' '));
      _frontCandidate = names;
      if (!same) return;
      _awaitingFrontUntil = null;
      _acceptReadName(names.join(' '), RecognitionLayer.onDeviceOcr, 'Ambalajda ${names.join(', ')} yazıyor.');
      return;
    }
    // Yazı küçük ya da süslüyse bir kez yerel akıllı tarama denenir.
    final vlm = _vlm;
    if (vlm == null || !vlm.isAvailable || _awaitingUsedVlm || until.difference(now) > const Duration(seconds: 12)) return;
    _awaitingUsedVlm = true;
    final answer = await _askVlm('Bu ürünün markası ve adı ne?');
    if (_awaitingFrontUntil != until || answer?.status != MarketVlmStatus.answered) return;
    _awaitingFrontUntil = null;
    final said = answer!.answer!;
    _acceptReadName(
      answer.quote ?? said,
      RecognitionLayer.localVlm,
      answer.verified ? said : 'Akıllı tarama şöyle diyor, yazıyı doğrulayamadım: $said',
    );
  }

  void _acceptReadName(String name, RecognitionLayer layer, String sentence) {
    _readName = name;
    _layer = layer;
    _trial?.productResult(query: name, layer: layer, at: _clock());
    unawaited(_loadProfile().then((profile) {
      final (part, warned) = _allergenPart(profile);
      _ui.announce(
        <String>[if (warned) part, sentence, if (!warned && part.isNotEmpty) part, 'Kaydetmek için ürünü kaydet deyin.'].join(' '),
        important: true,
        cue: warned ? MarketCue.allergen : MarketCue.found,
      );
      _report();
    }));
  }

  // --- Yardımcılar -----------------------------------------------------------

  Future<MarketQualityReport?> _measure() async {
    final frame = _camera.latestFrame;
    if (frame == null) return null;
    MarketQualityReport? q;
    try {
      q = await _quality.analyzeFrame(frame);
    } catch (e, st) {
      log.warning('Market', 'Kare kalitesi ölçülemedi', e, st);
    }
    final text = _text;
    if (q != null && q.issue == null && text != null && !text.fromPhoto && MarketQualityAnalyzer.isCropped(text)) {
      q = MarketQualityReport(
        meanLuma: q.meanLuma,
        sharpness: q.sharpness,
        glareRatio: q.glareRatio,
        issue: MarketQualityIssue.cropped,
      );
    }
    _issue = q?.issue;
    return q;
  }

  /// Güvenli ret: neyin neden okunamadığı ve ne yapılacağı.
  Future<String> _refuse(String what, {TrialField? field, bool label = false, String? ending, MarketQualityIssue? issue}) async {
    var q = await _measure();
    if (issue != null && q?.issue == null) {
      q = MarketQualityReport(meanLuma: 0, sharpness: 0, glareRatio: 0, issue: issue);
    }
    _settle(error: MarketError.unreadable);
    if (field != null) _trial?.fieldAnswered(field, refused: true, reason: q?.issue?.logName ?? 'okunamadi');
    return <String>[RetakeGuidance.of(what, q, label: label), ?ending].join(' ');
  }

  void _succeeded() {
    _issue = null;
    _settle();
  }

  void _settle({MarketError? error}) {
    _error = error;
    _status = _productHeld ? ScanStatus.found : (_code != null ? ScanStatus.notFound : ScanStatus.idle);
    _report();
  }

  Future<PackagingText?> _photo() async {
    // Okuma birkaç saniye sürer; sessizlikte paket oynatılırsa yazı bulanır.
    _ui.announce('Okuyorum, sabit tutun.');
    final photo = await _camera.readPhoto();
    if (photo == null || photo.isEmpty) return null;
    final now = _clock();
    _touchPack(now);
    _learn(photo, now);
    return photo;
  }

  PackagingText? get _freshText {
    final at = _textAt;
    return at != null && _clock().difference(at) <= textMaxAge ? _text : null;
  }

  /// [ready] sağlanana ya da süre dolana kadar: önce eldeki okumalar, sonra
  /// bir fotoğraf, sonra yeni canlı kareler.
  Future<T?> _readUntil<T>(T? Function(DateTime now) ready) async {
    final first = ready(_clock());
    if (first != null) return first;
    _status = ScanStatus.reading;
    _report();
    await _photo();
    final started = Stopwatch()..start();
    while (true) {
      final value = ready(_clock());
      if (value != null) return value;
      final left = readTimeout - started.elapsed;
      if (left <= Duration.zero || _liveTexts.isClosed) return null;
      try {
        await _liveTexts.stream.first.timeout(left);
      } catch (_) {
        return ready(_clock());
      }
    }
  }

  Future<MarketVlmAnswer?> _askVlm(String question) async {
    final vlm = _vlm;
    final frame = _camera.latestFrame;
    if (vlm == null || !vlm.isAvailable || frame == null) return null;
    final answer = await vlm.ask(question, frame, packText: _freshText);
    return answer.status == MarketVlmStatus.unavailable ? null : answer;
  }

  static String _vlmSentence(MarketVlmAnswer a) =>
      a.verified ? a.answer! : 'Akıllı tarama şöyle diyor, yazıyı doğrulayamadım: ${a.answer}';

  /// Elde tutulan ürün.
  Product? get _held => _productHeld ? _product : null;

  /// Sepet için: az önce okutulup bırakılmış ürün de sayılır.
  Product? get _recentProduct {
    final at = _productAt;
    return at != null && _clock().difference(at) <= productMemory ? _product : null;
  }

  // --- Komutlar --------------------------------------------------------------

  /// Çift dokunma / ses açma tuşu özeti.
  String summary() {
    if (_task == MarketTask.priceLabel) {
      final last = _lastPrice;
      if (last != null && _clock().difference(last.$2) <= productMemory) return _priceSentence(last.$1);
    }
    final product = _held;
    if (product != null) {
      return <String>[
        if (_warned.isNotEmpty) AllergenAnalysis.warningSentence(_warned),
        '${product.spokenTitle}.',
        'İçindekiler, son kullanma tarihi veya fiyat için sorun.',
      ].join(' ');
    }
    if (_readName != null) return 'Ambalajda $_readName yazıyor.';
    final text = _freshText;
    if (text != null && text.isNotEmpty) return 'Okunan metin: ${PackagingParser.forSpeech(text.fullText)}';
    return 'Ürün görünmüyor. Barkodu kameraya tutun.';
  }

  /// Komutu uygular ve söylenecek cümleyi verir. Ürünle ilgili olmayan soruda
  /// `null` döner (genel asistan cevaplar); cevap alerjen uyarısı olarak
  /// zaten söylendiyse boş metin döner.
  Future<String?> handle(MarketCommand c) async {
    _answering = true;
    try {
      return await switch (c.type) {
        MarketCommandType.describeProduct => _describeProduct(),
        MarketCommandType.readText => _readText(),
        MarketCommandType.readExpiry => _readExpiry(),
        MarketCommandType.readIngredients => _readIngredients(),
        MarketCommandType.checkAllergens => _checkAllergens(c.allergens),
        MarketCommandType.checkIngredient => _checkIngredient(c.items.first),
        MarketCommandType.readPrice => _readPrice(),
        MarketCommandType.readAmount => _readAmount(),
        MarketCommandType.readBrand => _readBrand(),
        MarketCommandType.readCooking => _readCooking(c.text),
        MarketCommandType.question => _freeQuestion(c.text),
        MarketCommandType.scanBarcode => _rescan(),
        MarketCommandType.saveProduct => _saveProduct(c.items.firstOrNull),
        MarketCommandType.addToCart => _addToCart(c.items, c.quantity),
        MarketCommandType.removeFromCart => _removeFromCart(c.items.firstOrNull),
        MarketCommandType.readCart => _cartSentence((s) => s.spokenContents),
        MarketCommandType.cartTotal => _cartSentence((s) => s.spokenTotal),
        MarketCommandType.clearCart => _clearCart(),
        MarketCommandType.setPrice => _setPrice(c.price!),
        MarketCommandType.addToList => _addToList(c.items),
        MarketCommandType.removeFromList => _removeFromList(c.items.firstOrNull),
        MarketCommandType.markBought => _markBought(c.items.first),
        MarketCommandType.readList => _readList(),
        MarketCommandType.clearList => _clearList(),
        MarketCommandType.addAllergies => _editAllergies(c.allergens, add: true),
        MarketCommandType.removeAllergies => _editAllergies(c.allergens, add: false),
        MarketCommandType.readAllergies => _readAllergies(),
        MarketCommandType.undo => _runUndo(),
        // Sayfa açma ekranın işidir.
        MarketCommandType.openSettings || MarketCommandType.openTestPanel => Future<String?>.value(),
      };
    } catch (e, st) {
      log.error('Market', '${c.type.name} yapılamadı', e, st);
      return 'Bunu şu an yapamadım, lütfen tekrar deneyin.';
    } finally {
      _answering = false;
    }
  }

  Future<String> _rescan() async {
    _resetPack();
    _barcodes.clear();
    _code = null;
    _lookingUp = null;
    _productHeld = false;
    _task = MarketTask.productScan;
    _status = ScanStatus.idle;
    _error = null;
    _report();
    return 'Barkodu kameraya tutun ve paketi yavaşça çevirin.';
  }

  // --- Ürün soruları ---------------------------------------------------------

  Future<String> _describeProduct() async {
    _task = MarketTask.productScan;
    final product = _held;
    if (product != null) {
      final (part, warned) = _allergenPart(await _loadProfile());
      _report();
      return <String>[if (warned) part, '${product.spokenTitle}.', 'Bilgi kaynağı ${product.source.spokenName}.', if (!warned) part]
          .join(' ')
          .trim();
    }
    final photo = await _photo() ?? _freshText;
    final names = photo == null ? const <String>[] : PackagingParser.headline(photo);
    if (names.isNotEmpty) {
      _readName = names.join(' ');
      _trial?.productResult(query: _readName!, layer: RecognitionLayer.onDeviceOcr, at: _clock());
      _succeeded();
      return 'Ambalajda ${names.join(', ')} yazıyor. Barkodu okutursanız kayda da bakarım.';
    }
    final vlm = await _askVlm('Bu ürünün markası, adı ve miktarı ne?');
    if (vlm?.status == MarketVlmStatus.answered) {
      _trial?.productResult(query: vlm!.answer!, layer: RecognitionLayer.localVlm, at: _clock());
      _succeeded();
      return _vlmSentence(vlm!);
    }
    return _refuse('Ürün', issue: vlm?.issue);
  }

  Future<String> _readText() async {
    final text = await _photo() ?? _freshText;
    if (text == null || text.isEmpty) return _refuse('Yazı');
    _succeeded();
    return PackagingParser.forSpeech(text.fullText);
  }

  Future<String> _readExpiry() async {
    _task = MarketTask.packageReading;
    // Az önce bırakılan paketin tarihi okunmasın: yalnızca sorudan sonraki
    // okumalar sayılır.
    _forgetExpiry();
    final date = await _readUntil(_confirmedExpiry);
    final now = _clock();
    if (date != null && date.labeled) {
      _trial?.fieldAnswered(TrialField.expiry, refused: false);
      _succeeded();
      final days = date.daysLeft(now);
      final note = date.isExpired(now)
          ? ' Dikkat, bu tarih geçmiş.'
          : days == 0
              ? ' Bugün son gün.'
              : days <= 7
                  ? ' $days gün kaldı.'
                  : '';
      if (date.isExpired(now)) _expiredAnnounced = true;
      return 'Son kullanma tarihi ${date.spoken}.$note';
    }
    final vlm = await _askVlm('Son kullanma ya da tavsiye edilen tüketim tarihi ne?');
    if (vlm?.status == MarketVlmStatus.answered) {
      // Model yalnızca telefonun da okuduğu tarihi "son kullanma" diye adlandırabilir.
      final read = ExpiryParser.parse('SKT ${vlm!.quote ?? vlm.answer}', now: now).date;
      if (read != null && (date == null ? _expiry.hasAny(now) : read.lastDay == date.lastDay)) {
        _trial?.fieldAnswered(TrialField.expiry, refused: false);
        _succeeded();
        return 'Akıllı taramaya göre son kullanma tarihi ${read.spoken}.${read.isExpired(now) ? ' Dikkat, bu tarih geçmiş.' : ''}';
      }
    }
    if (date != null) {
      _trial?.fieldAnswered(TrialField.expiry, refused: true, reason: 'etiketsiz_tarih');
      _succeeded();
      return 'Pakette ${date.spoken} yazıyor, ama yanında son kullanma tarihi olduğu yazmıyor. Emin olamıyorum.';
    }
    final place = _expiryPlace;
    if (place != null) {
      _trial?.fieldAnswered(TrialField.expiry, refused: true, reason: 'baska_yuzde');
      _succeeded();
      return 'Tarihin $place olduğu yazıyor. O kısmı kameraya tutup tekrar sorun.';
    }
    return _refuse('Son kullanma tarihi', field: TrialField.expiry, issue: vlm?.issue);
  }

  Future<String> _readIngredients() async {
    _task = MarketTask.packageReading;
    final record = _held?.ingredients;
    if (record != null) {
      _succeeded();
      return '${_held!.shortName}, kayıttaki içindekiler: ${PackagingParser.forSpeech(record)}';
    }
    _forgetIngredients();
    final onPack = await _readUntil((_) => _packIngredients);
    if (onPack != null) {
      _succeeded();
      return PackagingParser.forSpeech(onPack);
    }
    return _refuse('İçindekiler listesi');
  }

  Future<String> _checkAllergens(Set<Allergen> asked) async {
    _task = MarketTask.packageReading;
    final profile = await _loadProfile();
    final targets = asked.isNotEmpty ? asked : profile;
    // Barkodsuz pakette önceki paketin içindekileri kullanılmaz.
    if (_held == null) _forgetIngredients();
    var analysis = _analysis;
    bool answersIt(AllergenAnalysis a) =>
        targets.isEmpty ? a.hits.isNotEmpty : a.matching(targets).any((h) => h.presence == AllergenPresence.contains);
    if (!answersIt(analysis) && _packIngredients == null) {
      // Kayıtta yok demek pakette yok demek değildir: paketi de oku.
      await _readUntil((_) => _packIngredients);
      analysis = _analysis;
    }
    final who = _held == null ? '' : '${_held!.shortName}: ';
    if (targets.isEmpty) {
      if (analysis.hits.isEmpty) {
        return analysis.hasEvidence
            ? '${who}Okuduğum bilgide bilinen bir alerjen görmedim, ama liste eksik olabilir. Alerji profiliniz boş; örneğin süt alerjim var deyin.'
            : _refuse('İçindekiler listesi', field: TrialField.allergen, ending: AllergenAnalysis.unverified);
      }
      _trial?.fieldAnswered(TrialField.allergen, refused: false);
      _succeeded();
      return '$who${_plainAllergens(analysis.hits)}';
    }
    final hits = analysis.matching(targets);
    if (hits.isNotEmpty) {
      _trial?.fieldAnswered(TrialField.allergen, refused: false);
      if (hits.any((h) => profile.contains(h.allergen))) {
        _warned = <AllergenHit>{..._warned, ...hits.where((h) => profile.contains(h.allergen))};
        _ui.announce(who + AllergenAnalysis.warningSentence(hits), important: true, cue: MarketCue.allergen);
        _succeeded();
        return '';
      }
      _succeeded();
      return '${who}Evet. ${_plainAllergens(hits)}';
    }
    final names = targets.map((a) => a.title.toLowerCase()).join(', ');
    if (analysis.hasEvidence) {
      _trial?.fieldAnswered(TrialField.allergen, refused: false);
      _succeeded();
      return '${who}Okuduğum bilgide $names görünmüyor, ama liste eksik olabilir. Güvenli olduğunu paketten doğrulayın.';
    }
    final vlm = await _askVlm('İçindekiler listesinde $names var mı?');
    if (vlm?.status == MarketVlmStatus.answered && Allergen.findIn('${vlm!.answer} ${vlm.quote ?? ''}').any(targets.contains) && vlm.verified) {
      _trial?.fieldAnswered(TrialField.allergen, refused: false);
      _succeeded();
      return 'Akıllı taramaya göre: ${vlm.answer}';
    }
    return _refuse(
      'İçindekiler listesi',
      field: TrialField.allergen,
      ending: AllergenAnalysis.unverified,
      issue: vlm?.issue,
    );
  }

  static String _plainAllergens(Set<AllergenHit> hits) =>
      AllergenAnalysis.warningSentence(hits).replaceFirst('Dikkat, alerjen uyarısı! ', '');

  Future<String> _checkIngredient(String what) async {
    _task = MarketTask.packageReading;
    if (_held == null) _forgetIngredients();
    String? listed() {
      for (final text in <String?>[_held?.ingredients, _packIngredients]) {
        for (final part in (text ?? '').split(RegExp(r'[,;.\n()]'))) {
          if (part.trim().isNotEmpty && ItemNames.matches(what, part)) return part.trim();
        }
      }
      return null;
    }

    var found = listed();
    if (found == null && _packIngredients == null) {
      await _readUntil((_) => _packIngredients);
      found = listed();
    }
    if (found != null) {
      _succeeded();
      return 'Evet, içindekilerde $found yazıyor.';
    }
    if (_packIngredients != null || _held?.ingredients != null) {
      _succeeded();
      return 'Okuduğum içindekilerde $what görünmüyor, ama liste eksik olabilir.';
    }
    final vlm = await _askVlm('İçindekiler listesinde $what var mı?');
    if (vlm?.status == MarketVlmStatus.answered && vlm!.verified) {
      _succeeded();
      return 'Akıllı taramaya göre: ${vlm.answer}';
    }
    return _refuse('İçindekiler listesi', issue: vlm?.issue);
  }

  Future<String> _readAmount() => _field(
        what: 'Miktar',
        record: _held?.quantity,
        fromPack: PackagingParser.amount,
        question: 'Net miktarı ne kadar?',
      );

  Future<String> _readBrand() async {
    final brand = _held?.brand;
    if (brand != null) return 'Markası $brand.';
    final vlm = await _askVlm('Markası ne?');
    if (vlm?.status == MarketVlmStatus.answered) return _vlmSentence(vlm!);
    // Hangi satırın marka olduğu bilinmez: büyük yazılar olduğu gibi okunur.
    return _describeProduct();
  }

  Future<String> _readCooking(String question) => _field(
        what: 'Pişirme süresi',
        fromPack: PackagingParser.cookingInstruction,
        question: question,
      );

  /// Kayıt → ambalaj yazısı → yerel akıllı tarama → güvenli ret.
  Future<String> _field({
    required String what,
    String? record,
    required String? Function(PackagingText) fromPack,
    required String question,
  }) async {
    _task = MarketTask.packageReading;
    if (record != null) return '$what ${Product.speakQuantity(record)}.';
    String? find() {
      final text = _freshText;
      return text == null ? null : fromPack(text);
    }

    final read = find() ?? await _photo().then((_) => find());
    if (read != null) {
      _succeeded();
      return 'Ambalajda şöyle yazıyor: ${Product.speakQuantity(read)}.';
    }
    final vlm = await _askVlm(question);
    if (vlm?.status == MarketVlmStatus.answered) {
      _succeeded();
      return _vlmSentence(vlm!);
    }
    return _refuse(what, issue: vlm?.issue);
  }

  static final RegExp _surroundings = RegExp(
    r'etraf|cevre|onumde|arkamda|nere|mesafe|uzak|yakin|merdiven|engel|konum|adres|sokak|trafik|isik|yaya|banknot|saat kac|hava',
  );

  Future<String?> _freeQuestion(String question) async {
    if (_surroundings.hasMatch(normalizeTurkish(question))) return null;
    _task = MarketTask.packageReading;
    final text = await _photo() ?? _freshText;
    final vlm = await _askVlm(question);
    if (vlm?.status == MarketVlmStatus.answered) {
      _succeeded();
      return _vlmSentence(vlm!);
    }
    final line = text == null ? null : PackagingParser.lineAbout(text, question);
    if (line != null) {
      _succeeded();
      return 'Ambalajda şöyle yazıyor: ${Product.speakQuantity(line)}.';
    }
    final refusal = await _refuse('Bunun cevabı', issue: vlm?.issue);
    return vlm == null ? '$refusal Akıllı tarama şu an kullanılamıyor.' : refusal;
  }

  // --- Fiyat etiketi ---------------------------------------------------------

  Future<String> _readPrice() async {
    _task = MarketTask.priceLabel;
    // Önceki etiketin fiyatı yenisine karışmasın.
    _prices.clear();
    final confirmed = await _readUntil(_prices.confirmed);
    final text = _freshText;
    final label = text == null ? null : PriceLabelParser.parse(text);
    if (confirmed != null) {
      final result = PriceLabel(
        name: label?.name,
        price: confirmed.$1,
        unitPrice: confirmed.$2,
        otherPrice: label?.price == confirmed.$1 ? label?.otherPrice : null,
      );
      _lastPrice = (result, _clock());
      _trial?.fieldAnswered(TrialField.price, refused: false);
      final attached = await _attachPrice(result);
      _succeeded();
      return '${_priceSentence(result)}$attached';
    }
    final problem = label?.problem;
    if (problem == PriceLabelProblem.ambiguous || problem == PriceLabelProblem.mismatch) {
      _trial?.fieldAnswered(
        TrialField.price,
        refused: true,
        reason: problem == PriceLabelProblem.ambiguous ? 'karisik_etiket' : 'birim_fiyat_tutmuyor',
      );
      _settle(error: MarketError.unreadable);
      return problem == PriceLabelProblem.ambiguous
          ? 'Birden fazla fiyat görüyorum, hangisi bu ürünün emin değilim. Etikete biraz yaklaşın.'
          : 'Fiyat ile birim fiyat birbirini tutmuyor, yandaki etiketle karışmış olabilir. Etikete biraz yaklaşın.';
    }
    return _refuse('Fiyat etiketi', field: TrialField.price, label: true);
  }

  static String _priceSentence(PriceLabel l) => <String>[
        if (l.name != null) '${Product.speakQuantity(l.name!)}.',
        'Fiyatı ${l.price!.spoken}${l.unitPrice == null ? '' : ', ${l.unitPrice!.spoken}'}.',
        if (l.otherPrice != null) 'Etikette ayrıca ${l.otherPrice!.spoken} yazıyor.',
      ].join(' ');

  /// Fiyatı bilinmeyen sepet ürününün adı etikettekiyle uyuşuyorsa eklenir.
  Future<String> _attachPrice(PriceLabel label) async {
    final name = label.name;
    if (name == null) return '';
    for (final item in (await _database.cart()).reversed) {
      if (item.unitPrice == null && ItemNames.overlap(item.name, name)) {
        await _database.updateCart(item.id, unitPrice: label.price);
        return ' Sepetteki ${item.name} için bu fiyat eklendi.';
      }
    }
    return '';
  }

  // --- Sepet -----------------------------------------------------------------

  Future<String> _cartSentence(String Function(CartSummary) say) async {
    _task = MarketTask.cart;
    _report();
    return say(CartSummary(await _database.cart()));
  }

  Money? _priceFor(String name) {
    final last = _lastPrice;
    if (last == null || _clock().difference(last.$2) > productMemory) return null;
    final labelName = last.$1.name;
    return labelName != null && ItemNames.overlap(labelName, name) ? last.$1.price : null;
  }

  Future<String> _addToCart(List<String> items, int quantity) async {
    final product = items.isEmpty ? _recentProduct : null;
    final names = items.isNotEmpty ? items : <String>[?product?.shortName ?? _readName];
    if (names.isEmpty) {
      return 'Önce ürünün barkodunu okutun ya da sepete ekmek ekle gibi adıyla söyleyin.';
    }
    final said = <String>[];
    final undo = <Future<void> Function()>[];
    final cart = await _database.cart();
    for (final name in names) {
      final price = _priceFor(name);
      final existing = cart
          .where((i) => product != null ? i.barcode == product.barcode && i.barcode != null : normalizeTurkish(i.name) == normalizeTurkish(name))
          .firstOrNull;
      if (existing != null) {
        await _database.updateCart(existing.id, quantity: existing.quantity + quantity, unitPrice: price);
        undo.add(() => _database.updateCart(existing.id, quantity: existing.quantity));
        said.add('$name sepette ${existing.quantity + quantity} adet oldu.');
      } else {
        final id = await _database.addToCart(name: name, barcode: product?.barcode, quantity: quantity, unitPrice: price);
        undo.add(() => _database.removeFromCart(id));
        said.add(
          '${quantity > 1 ? '$quantity adet ' : ''}$name sepete eklendi. '
          '${price == null ? 'Fiyatı bilinmiyor, etiketi okutursanız eklerim.' : 'Fiyatı ${price.spoken}.'}',
        );
      }
      for (final item in await _database.shoppingList()) {
        if (!item.bought && ItemNames.matches(item.name, product == null ? name : product.spokenTitle)) {
          await _database.setBought(item.id, bought: true);
          undo.add(() => _database.setBought(item.id, bought: false));
          said.add('Listenizdeki ${item.name} alındı olarak işaretlendi.');
        }
      }
    }
    _undo = () async {
      for (final step in undo.reversed) {
        await step();
      }
      return 'Sepete ekleme geri alındı.';
    };
    final risky = product == null
        ? const <AllergenHit>{}
        : (identical(_held, product) ? _analysis : AllergenAnalysis.of(product: product)).matching(await _loadProfile());
    return <String>[if (risky.isNotEmpty) AllergenAnalysis.warningSentence(risky), ...said].join(' ');
  }

  Future<String> _removeFromCart(String? name) async {
    final cart = await _database.cart();
    if (cart.isEmpty) return 'Sepetiniz boş.';
    final item = name == null ? cart.last : cart.reversed.where((i) => ItemNames.matches(name, i.name)).firstOrNull;
    if (item == null) return 'Sepette $name bulamadım.';
    await _database.removeFromCart(item.id);
    _undo = () async {
      await _database.addToCart(name: item.name, barcode: item.barcode, quantity: item.quantity, unitPrice: item.unitPrice);
      return '${item.name} sepete geri kondu.';
    };
    return '${item.name} sepetten çıkarıldı.';
  }

  Future<String> _clearCart() async {
    final cart = await _database.cart();
    if (cart.isEmpty) return 'Sepetiniz zaten boş.';
    for (final i in cart) {
      await _database.removeFromCart(i.id);
    }
    _undo = () async {
      for (final i in cart) {
        await _database.addToCart(name: i.name, barcode: i.barcode, quantity: i.quantity, unitPrice: i.unitPrice);
      }
      return 'Sepet geri getirildi.';
    };
    return 'Sepet boşaltıldı. Yanlışlıkla olduysa market modunda geri al deyin.';
  }

  Future<String> _setPrice(Money price) async {
    final cart = await _database.cart();
    final item = cart.reversed.where((i) => i.unitPrice == null).firstOrNull ?? cart.lastOrNull;
    if (item == null) return 'Fiyatı yazmam için önce ürünü sepete ekleyin.';
    await _database.updateCart(item.id, unitPrice: price);
    return '${item.name} için fiyat ${price.spoken} olarak yazıldı.';
  }

  // --- Alışveriş listesi -----------------------------------------------------

  Future<String> _addToList(List<String> items) async {
    if (items.isEmpty) return 'Neyi ekleyeyim? Örneğin listeme ekmek ekle deyin.';
    final list = await _database.shoppingList();
    final added = <String>[];
    final already = <String>[];
    for (final name in items) {
      if (list.any((i) => !i.bought && normalizeTurkish(i.name) == normalizeTurkish(name))) {
        already.add(name);
      } else {
        await _database.addToList(name);
        added.add(name);
      }
    }
    return <String>[
      if (added.isNotEmpty) '${added.join(', ')} listeye eklendi.',
      if (already.isNotEmpty) '${already.join(', ')} zaten listede.',
    ].join(' ');
  }

  Future<ShoppingItem?> _findInList(String name) async =>
      (await _database.shoppingList()).where((i) => ItemNames.matches(name, i.name)).firstOrNull;

  Future<String> _removeFromList(String? name) async {
    if (name == null) return 'Hangisini çıkarayım? Örneğin listemden ekmeği çıkar deyin.';
    final item = await _findInList(name);
    if (item == null) return 'Listede $name bulamadım.';
    await _database.removeFromList(item.id);
    _undo = () async {
      await _database.addToList(item.name, bought: item.bought);
      return '${item.name} listeye geri kondu.';
    };
    return '${item.name} listeden çıkarıldı.';
  }

  Future<String> _markBought(String name) async {
    final item = await _findInList(name);
    if (item == null) return 'Listede $name bulamadım.';
    await _database.setBought(item.id, bought: true);
    return '${item.name} alındı olarak işaretlendi. ${await _readList()}';
  }

  Future<String> _readList() async {
    final list = await _database.shoppingList();
    if (list.isEmpty) return 'Alışveriş listeniz boş.';
    final left = list.where((i) => !i.bought).toList();
    if (left.isEmpty) return 'Listenizdeki her şey alındı.';
    return 'Listede ${left.length} ürün kaldı: ${left.map((i) => i.name).join(', ')}.';
  }

  Future<String> _clearList() async {
    final list = await _database.shoppingList();
    if (list.isEmpty) return 'Alışveriş listeniz zaten boş.';
    for (final i in list) {
      await _database.removeFromList(i.id);
    }
    _undo = () async {
      for (final i in list) {
        await _database.addToList(i.name, bought: i.bought);
      }
      return 'Liste geri getirildi.';
    };
    return 'Alışveriş listesi temizlendi. Yanlışlıkla olduysa market modunda geri al deyin.';
  }

  Future<String> _runUndo() async {
    final undo = _undo;
    _undo = null;
    return undo == null ? 'Geri alınacak bir işlem yok.' : undo();
  }

  // --- Alerji profili ve kendi ürünler ---------------------------------------

  Future<String> _editAllergies(Set<Allergen> allergens, {required bool add}) async {
    if (allergens.isEmpty) {
      return add
          ? 'Hangi alerjiniz var? Örneğin süt alerjim var deyin.'
          : 'Hangisini sileyim? Örneğin süt alerjimi sil deyin.';
    }
    for (final a in allergens) {
      await _database.setAllergen(a, enabled: add);
    }
    profileChanged();
    final names = allergens.map((a) => a.title).join(', ');
    if (!add) {
      _warned = _warned.where((h) => !allergens.contains(h.allergen)).toSet();
      _report();
      return '$names alerji profilinizden silindi.';
    }
    final product = _held;
    final (part, warned) = product == null ? ('', false) : _allergenPart(await _loadProfile());
    _report();
    return '$names alerji profilinize eklendi.${warned ? ' ${product!.shortName}: $part' : ''}';
  }

  Future<String> _readAllergies() async {
    final profile = await _loadProfile();
    return profile.isEmpty
        ? 'Alerji profiliniz boş. Örneğin süt alerjim var deyin.'
        : 'Alerji profilinizde ${profile.map((a) => a.title).join(', ')} var.';
  }

  Future<String> _saveProduct(String? saidName) async {
    var name = saidName ?? _readName;
    if (name == null) {
      final photo = await _photo();
      final headline = photo == null ? const <String>[] : PackagingParser.headline(photo);
      name = headline.isEmpty ? null : headline.join(' ');
    }
    if (name == null) return 'Ürünün adını söyleyin. Örneğin, ürünü köy ekmeği olarak kaydet.';
    final product = Product(
      source: ProductSource.ownProduct,
      barcode: _code?.value,
      name: name,
      ingredients: _packIngredients,
      fetchedAt: _clock(),
    );
    await _database.saveOwnProduct(product);
    _product = product;
    _layer = RecognitionLayer.localCache;
    _productHeld = true;
    _productAt = _clock();
    _awaitingFrontUntil = null;
    _succeeded();
    return _code == null
        ? '$name kaydedildi. Barkodu okunmadığı için yalnızca adıyla kayıtlı.'
        : '$name adıyla kaydedildi. Barkodu bir daha okutunca tanırım.';
  }
}
