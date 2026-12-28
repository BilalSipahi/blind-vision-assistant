import '../../features/lost_item/domain/item_detector.dart';
import '../../features/lost_item/domain/item_query_parser.dart';
import '../../features/market/domain/market_command.dart';
import '../../features/money/domain/change_question.dart';
import '../../features/reminder/domain/medication_command.dart';
import '../../features/reminder/domain/medication_command_parser.dart';
import '../../features/reminder/domain/medication_plan.dart';
import '../../services/location/location_navigation_service.dart';
import '../models/app_mode.dart';
import '../text/turkish_text.dart';

/// %100 Gözsüz (Eyes-Free) kullanım için tüm uygulama işlevlerini görsel menüye
/// gerek kalmadan yöneten merkezi Türkçe sesli komut türleri.
enum VoiceCommandType {
  navigateToDestination,
  openCurrentLocationMaps,
  readLocation,
  connectSensorAuto,
  connectUsb,
  disconnectUsb,
  connectBluetooth,
  disconnectBluetooth,
  disconnectSensors,
  reportConnectionStatus,
  runAudioTest,
  toggleSonarOn,
  toggleSonarOff,
  pauseAssistant,
  resumeAssistant,
  switchMode,
  nextMode,
  previousMode,
  describeScene,
  findLostItem,
  stopLostItemSearch,
  resumeLostItemSearch,
  repeatLast,
  listSearchableItems,
  whichMode,
  torchOn,
  torchOff,
  torchDecline,
  openDeveloperPanel,
  openLostItemTestPanel,
  openMoneyEvalPanel,
  moneyStartCounting,
  moneyFinishCounting,
  moneyUndoLast,
  moneyTotal,
  moneyResetCounting,

  /// "Dur": konuşmayı, aramayı ya da saymayı durdurur.
  stopActive,

  /// "Gizli modu aç / kapat": tutar hoparlörden söylenmez, ekrana yazılmaz.
  moneyPrivacyOn,
  moneyWhisper,
  moneyPrivacyOff,

  /// Banknotların titreşim kodlarını sırayla çalar.
  moneyCodePractice,
  moneyCoinsOn,
  moneyCoinsOff,

  /// "100 verdim, tutar 65, para üstü kaç?"
  moneyChange,

  /// "Fişi oku", "POS ekranını oku".
  moneyReceipt,

  /// "İnternetli konuşmayı kapat": ses yalnızca telefonda tanınır.
  onlineSpeechOff,

  /// Kullanıcı testi sayfası (testi yöneten kişi için).
  openStudyPanel,
  markTrialFalseAlarm,
  markTrialCorrect,
  readTrialSummary,
  openAppSettings,
  openMapPanel,
  readHelp,
  medication,
  market,
  askSceneAssistant,
}

/// Hatırlatıcının cümleyi yorumlamayı etkileyen durumu.
class ReminderVoiceContext {
  const ReminderVoiceContext({
    this.modeActive = false,
    this.awaitingAnswer = false,
    this.awaitedSlot,
  });

  /// Hatırlatıcı modu veya ilaç listesi açık: "sabah aspirin", "ikinciyi sil"
  /// gibi kısa cümleler yeter.
  final bool modeActive;

  /// "Hangi ilaç?" / "Hangi vakit?" sorusunun cevabı bekleniyor.
  final bool awaitingAnswer;
  final DaySlot? awaitedSlot;
}

/// Ayrıştırılmış Türkçe sesli komut çıktısı.
class ParsedVoiceCommand {
  const ParsedVoiceCommand({
    required this.type,
    this.destination,
    this.targetMode,
    this.lostItem,
    this.itemQuery,
    this.medication,
    this.market,
    this.originalText = '',
  });

  final VoiceCommandType type;
  final String? destination;
  final AppMode? targetMode;

  /// [VoiceCommandType.findLostItem] için aranan eşya (ör. `'çanta'`, `'anahtar'`).
  final String? lostItem;

  /// [VoiceCommandType.findLostItem] için tam sorgu (renk, nitelik, sınıflar).
  final ItemQuery? itemQuery;

  /// [VoiceCommandType.medication] için ilaç komutu.
  final MedicationCommand? medication;

  /// [VoiceCommandType.market] için market komutu.
  final MarketCommand? market;
  final String originalText;
}

/// Görme engelli kullanıcının ekrana hiç bakmadan tüm uygulamayı (navigasyon,
/// ESP32 USB/Bluetooth bağlantısı, 3B kulaklık testi, modlar, fener, susturma
/// ve çevre soruları) yalnızca Türkçe konuşarak yönetmesini sağlayan yönlendirici.
class VoiceCommandRouter {
  const VoiceCommandRouter._();

  /// Türkçe sesli kılavuz metni ("Yardım" / "Ne diyebilirim?" komutu için).
  static const String helpAnnouncement =
      'Şunları söyleyebilirsin: '
      'Neredeyim veya Beni en yakın eczaneye götür. '
      'Sensöre bağlan, bağlantı durumu veya ses testi yap. '
      'Yürüyüş modu, kayıp eşya modu, para modu, market modu, hatırlatıcı modu, sonraki mod veya hangi moddayım. '
      'Para modunda saymaya başla, sonuncuyu sil, toplam ne kadar, saymayı bitir, sıfırla, 100 verdim tutar 65, fişi oku, '
      'gizli modu aç, fısılda, sesli söyle veya titreşim kodlarını öğret. '
      'Para modu yalnızca kupürü tanır; paranın sahte olup olmadığını anlayamaz. '
      'Hatırlatıcı modunda sabah 8 ile 10 arası aspirin; her modda ilacımı içtim veya ilaçlarımı listele. '
      'Market modunda barkodu göster, sonra son kullanma tarihi ne, içinde süt var mı, fiyat etiketini oku veya sepete ekle; '
      'her modda listeme ekmek ekle, listemde ne kaldı, sepet toplamı ne kadar veya süt alerjim var. '
      'Çantamı bul, mavi kupa nerede, ne arayabiliyorum, tekrar et, aramayı durdur, aramaya devam et, '
      'etrafımda neler var, feneri aç, dur veya sus. '
      'Ekrana bir kez dokunarak veya yana kaydırarak mod değiştir, iki kez dokunarak aktif modun özetini dinle. '
      'Para ve market modunda yukarı veya aşağı kaydırarak alt işlev değiştir; '
      'öteki modlarda yukarı kaydırarak konumunu dinle, aşağı kaydırarak sustur. '
      'Ses kısma tuşuna basarak konuş, basılı tutarak durdur.';

  /// Tanıyıcının diğer tahminlerinden kabul edilen komutlar. Yanlış anlaşılırsa
  /// zararsız olanlar: uygulamayı susturan, bağlantı kesen, yol tarifi veya
  /// arama başlatan komutlar yalnızca ilk tahminden çalışır.
  static const Set<VoiceCommandType> _acceptedFromAlternatives =
      <VoiceCommandType>{
        VoiceCommandType.switchMode,
        VoiceCommandType.nextMode,
        VoiceCommandType.previousMode,
        VoiceCommandType.whichMode,
        VoiceCommandType.torchOn,
        VoiceCommandType.torchOff,
        VoiceCommandType.readHelp,
        VoiceCommandType.repeatLast,
        VoiceCommandType.readLocation,
        VoiceCommandType.describeScene,
        VoiceCommandType.stopLostItemSearch,
      };

  /// İlk tahmin hiçbir komuta uymuyorsa, komuta uyan ilk diğer tahmini seçer
  /// ("yürüyüş modül" yerine "yürüyüş modu"). Uyan yoksa [heard] döner.
  static String chooseBest(
    String heard,
    List<String> alternatives, {
    bool awaitingTorchConsent = false,
    ReminderVoiceContext reminder = const ReminderVoiceContext(),
    bool marketActive = false,
  }) {
    VoiceCommandType typeOf(String text) => parse(
      text,
      awaitingTorchConsent: awaitingTorchConsent,
      reminder: reminder,
      marketActive: marketActive,
    ).type;

    if (typeOf(heard) != VoiceCommandType.askSceneAssistant) return heard;
    for (final candidate in alternatives) {
      if (_acceptedFromAlternatives.contains(typeOf(candidate))) {
        return candidate;
      }
    }
    return heard;
  }

  static ParsedVoiceCommand parse(
    String rawSpoken, {
    bool awaitingTorchConsent = false,
    ReminderVoiceContext reminder = const ReminderVoiceContext(),
    bool marketActive = false,
  }) {
    final trimmed = rawSpoken.trim();
    if (trimmed.isEmpty) {
      return const ParsedVoiceCommand(
        type: VoiceCommandType.askSceneAssistant,
        originalText: '',
      );
    }

    final q = _normalizeTurkish(trimmed);

    // 1. Karanlık ortam fener onay cevabı & doğrudan fener komutları
    if (q.contains('feneri ac') ||
        q.contains('isigi ac') ||
        q.contains('flasi ac') ||
        q.contains('fener ac') ||
        (awaitingTorchConsent &&
            (q == 'evet' ||
                q.startsWith('evet ') ||
                q == 'ac' ||
                q.contains('olur') ||
                q.contains('tamam')))) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.torchOn,
        originalText: trimmed,
      );
    }
    if (q.contains('feneri kapat') ||
        q.contains('isigi kapat') ||
        q.contains('flasi kapat') ||
        q.contains('fener kapat')) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.torchOff,
        originalText: trimmed,
      );
    }
    if (awaitingTorchConsent && (q == 'hayir' || q.startsWith('hayir '))) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.torchDecline,
        originalText: trimmed,
      );
    }

    if (!reminder.awaitingAnswer && RegExp(r'^(dur|durdur|iptal|iptal et|vazgec|bosver)$').hasMatch(q)) {
      return ParsedVoiceCommand(type: VoiceCommandType.stopActive, originalText: trimmed);
    }

    // 1b. Kayıp eşya aramasını durdur ("Aramayı durdur", "aramayı bitir")
    if (RegExp(r'aramayi (durdur|bitir|iptal|kapat|birak|kes)').hasMatch(q)) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.stopLostItemSearch,
        originalText: trimmed,
      );
    }

    // 1b1. "Aramaya devam et" (bulunduktan / durdurulduktan sonra), "Tekrar et"
    if (RegExp(r'aramaya devam|aramayi surdur|aramayi (yeniden|tekrar)|^(tekrar|bir daha|yeniden) (ara|bul)\b').hasMatch(q)) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.resumeLostItemSearch,
        originalText: trimmed,
      );
    }
    if (RegExp(r'^(tekrar et|tekrarla|tekrar soyle|bir daha soyle|bir daha|ne dedin|tekrar)( (?!tara)|$)').hasMatch(q)) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.repeatLast,
        originalText: trimmed,
      );
    }

    if (RegExp(r'internetli (konusma|dinleme)\w* (kapat|iptal)|sesimi internete gonderme').hasMatch(q)) {
      return ParsedVoiceCommand(type: VoiceCommandType.onlineSpeechOff, originalText: trimmed);
    }
    if (RegExp(r'\btest modu|\bkullanici testi|\bkatilimci testi').hasMatch(q)) {
      return ParsedVoiceCommand(type: VoiceCommandType.openStudyPanel, originalText: trimmed);
    }
    if (RegExp(r'titresim kod|titresim (alistirma|calisma)|kodlari ogret').hasMatch(q)) {
      return ParsedVoiceCommand(type: VoiceCommandType.moneyCodePractice, originalText: trimmed);
    }
    if (RegExp(r'\b(fisilda|fisilti|kisik ses)').hasMatch(q)) {
      return ParsedVoiceCommand(type: VoiceCommandType.moneyWhisper, originalText: trimmed);
    }
    if (RegExp(r'^(tutari )?(sesli|yuksek sesle) (soyle|oku)$').hasMatch(q)) {
      return ParsedVoiceCommand(type: VoiceCommandType.moneyPrivacyOff, originalText: trimmed);
    }
    // "Bozuk para say" para moduna geçirir; ayarı "aç", "kapat", "da say" değiştirir.
    final coins = RegExp(r'\b(?:madeni|bozuk) para\w* (ac|kapat|(?:da|de) say)$').firstMatch(q);
    if (coins != null) {
      return ParsedVoiceCommand(
        type: coins[1] == 'kapat' ? VoiceCommandType.moneyCoinsOff : VoiceCommandType.moneyCoinsOn,
        originalText: trimmed,
      );
    }
    if (ChangeQuestion.asks(trimmed)) {
      return ParsedVoiceCommand(type: VoiceCommandType.moneyChange, originalText: trimmed);
    }
    if (RegExp(r'\b(fis|fisi|fisteki|pos|adisyon)\b').hasMatch(q) &&
        !RegExp(r'\b(nerede\w*|bul|ara|kaybet\w*)\b').hasMatch(q)) {
      return ParsedVoiceCommand(type: VoiceCommandType.moneyReceipt, originalText: trimmed);
    }
    // "Gizli modu kapat", "tutarı gizle"
    final privacy = RegExp(r'\b(gizli|gizlilik|mahremiyet) mod|\btutar\w* (gizle|goster)').firstMatch(q);
    if (privacy != null) {
      final off = RegExp(r'\b(kapat|cik|kaldir|iptal)|tutar\w* goster|gizleme').hasMatch(q);
      return ParsedVoiceCommand(
        type: off ? VoiceCommandType.moneyPrivacyOff : VoiceCommandType.moneyPrivacyOn,
        originalText: trimmed,
      );
    }

    // 1b1a. Market: sepet, liste ve alerji her modda; ürün soruları yalnızca
    // market modunda. "Toplam ne kadar" orada sepeti, para modunda parayı sorar.
    final market = MarketCommandParser.parse(
      trimmed,
      marketActive: marketActive,
      reminderActive: reminder.modeActive || reminder.awaitingAnswer,
    );
    if (market != null) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.market,
        market: market,
        originalText: trimmed,
      );
    }

    // 1b1b. Kayıp eşya denemeleri (test eden kişi için)
    if (RegExp(r'yanlis alarm|yanlis esya').hasMatch(q)) {
      return ParsedVoiceCommand(type: VoiceCommandType.markTrialFalseAlarm, originalText: trimmed);
    }
    if (RegExp(r'deneme dogru|dogru buldun|dogru esya').hasMatch(q)) {
      return ParsedVoiceCommand(type: VoiceCommandType.markTrialCorrect, originalText: trimmed);
    }
    if (RegExp(r'deneme sonuc|test sonuc|basari orani').hasMatch(q)) {
      return ParsedVoiceCommand(type: VoiceCommandType.readTrialSummary, originalText: trimmed);
    }
    if (RegExp(r'para (testi|test|olcum|degerlendirme)|para modeli (test|olcum)').hasMatch(q)) {
      return ParsedVoiceCommand(type: VoiceCommandType.openMoneyEvalPanel, originalText: trimmed);
    }
    // 1b1c. Para modunda tek tek sayma (Bilal'in para_tanima oturumu)
    if (RegExp(r'saymaya (basla|gec)|saymayi baslat|tek tek (say|topla)|toplama(ya|yi) (basla|gec)|para toplama|\b(para|parayi|paralari|paralarimi|parami) topla').hasMatch(q)) {
      return ParsedVoiceCommand(type: VoiceCommandType.moneyStartCounting, originalText: trimmed);
    }
    if (RegExp(r'(saymayi|toplamayi) (bitir|durdur|kapat|sonlandir)|sayma bitti').hasMatch(q)) {
      return ParsedVoiceCommand(type: VoiceCommandType.moneyFinishCounting, originalText: trimmed);
    }
    // İlaç listesindeyken "sonuncuyu sil" para sayımına değil ilaca aittir.
    final inReminder = reminder.modeActive || reminder.awaitingAnswer;
    if (RegExp(r'son parayi (sil|cikar|geri al)').hasMatch(q) ||
        (!inReminder && RegExp(r'sonuncuyu (sil|cikar|geri al)').hasMatch(q))) {
      return ParsedVoiceCommand(type: VoiceCommandType.moneyUndoLast, originalText: trimmed);
    }
    if (RegExp(r'toplam (ne kadar|kac)|toplami soyle').hasMatch(q)) {
      return ParsedVoiceCommand(type: VoiceCommandType.moneyTotal, originalText: trimmed);
    }
    if (RegExp(r'^(sifirla|saymayi sifirla|toplami sifirla)$').hasMatch(q)) {
      return ParsedVoiceCommand(type: VoiceCommandType.moneyResetCounting, originalText: trimmed);
    }
    if (RegExp(r'test ayar|deneme ayar|deneme kayd|kayip esya test').hasMatch(q)) {
      return ParsedVoiceCommand(type: VoiceCommandType.openLostItemTestPanel, originalText: trimmed);
    }

    // 1b2. "Ne arayabiliyorum?"
    if (RegExp(r'(ne|neleri|hangi esyalari|hangi seyleri) (arayabil|bulabil)').hasMatch(q)) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.listSearchableItems,
        originalText: trimmed,
      );
    }

    // 1c. "Hangi moddayım?"
    if (q.contains('hangi mod') || q.contains('modum ne') || q.contains('hangi moddayim')) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.whichMode,
        originalText: trimmed,
      );
    }

    // 2. Yardım / Sesli Kılavuz
    if (q.contains('yardim') ||
        q.contains('ne diyebilirim') ||
        q.contains('komutlar') ||
        q.contains('nasil kullan')) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.readHelp,
        originalText: trimmed,
      );
    }

    // 3. Sustur / Devam Et ("konuşmaya devam et" susturma değildir)
    final wantsResume = q.contains('devam et') || q.contains('konusmaya basla');
    if (!wantsResume &&
        (q == 'sus' ||
            q.contains('sessiz ol') ||
            q.contains('sessize al') ||
            q.contains('duraklat') ||
            q.contains('sesi kes') ||
            RegExp(r'^(artik |lutfen )?konusma( artik| lutfen)?$').hasMatch(q) ||
            RegExp(r'konusmayi (kes|birak|durdur)').hasMatch(q))) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.pauseAssistant,
        originalText: trimmed,
      );
    }
    if (q == 'devam' ||
        wantsResume ||
        q.contains('sesi ac') ||
        q.contains('yeniden basla') ||
        q == 'konus') {
      return ParsedVoiceCommand(
        type: VoiceCommandType.resumeAssistant,
        originalText: trimmed,
      );
    }

    // 4. 3B Ses Testi & Sonar Aç/Kapat
    if (q.contains('ses testi') ||
        q.contains('kulaklik testi') ||
        q.contains('kulakligi test') ||
        q.contains('yon testi')) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.runAudioTest,
        originalText: trimmed,
      );
    }
    if (q.contains('sonari kapat') || q.contains('sonar kapat')) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.toggleSonarOff,
        originalText: trimmed,
      );
    }
    if (q.contains('sonari ac') || q.contains('sonar ac')) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.toggleSonarOn,
        originalText: trimmed,
      );
    }

    // 5a. Telefonun uygulama ayarları (izinleri açmak için)
    if (q.contains('ayarlari ac') ||
        q.contains('izinleri ac') ||
        q.contains('izin ayar') ||
        q.contains('uygulama ayar')) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.openAppSettings,
        originalText: trimmed,
      );
    }

    // 5b. Gizli Refakatçi / Geliştirici Panelleri (yalnızca açıkça istenirse)
    if (q.contains('gelistirici panel') || q.contains('ayar panel')) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.openDeveloperPanel,
        originalText: trimmed,
      );
    }
    if (q.contains('harita ekran') || q.contains('haritayi goster')) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.openMapPanel,
        originalText: trimmed,
      );
    }

    // 6. ESP32 Sensör & Bağlantı Komutları (USB + Bluetooth + Durum)
    if (q.contains('baglanti durumu') ||
        q.contains('sensor bagli mi') ||
        q.contains('sensor durumu') ||
        q.contains('kulaklik bagli mi')) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.reportConnectionStatus,
        originalText: trimmed,
      );
    }
    if (q.contains('usb kapat') ||
        q.contains('usbyi kapat') ||
        q.contains('kabloyu kapat')) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.disconnectUsb,
        originalText: trimmed,
      );
    }
    if (q.contains('usb bagla') ||
        q.contains('usbyi bagla') ||
        q.contains('usb ac') ||
        q.contains('kablo bagla')) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.connectUsb,
        originalText: trimmed,
      );
    }
    if (q.contains('bluetooth kapat') || q.contains('blutut kapat')) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.disconnectBluetooth,
        originalText: trimmed,
      );
    }
    if (q.contains('bluetooth bagla') ||
        q.contains('bluetooth ac') ||
        q.contains('blutut bagla') ||
        q.contains('blutut ac')) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.connectBluetooth,
        originalText: trimmed,
      );
    }
    if (q.contains('sensoru kapat') ||
        q.contains('sensor kapat') ||
        q.contains('baglantiyi kes')) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.disconnectSensors,
        originalText: trimmed,
      );
    }
    if (q.contains('sensore baglan') ||
        q.contains('sensor bagla') ||
        q.contains('esp32 bagla') ||
        q.contains('cihaza baglan') ||
        q.contains('cihazi bagla')) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.connectSensorAuto,
        originalText: trimmed,
      );
    }

    // 6b. İlaç hatırlatıcı ("Sabah 8 ile 10 arası aspirin", "ilacımı içtim")
    ParsedVoiceCommand medicationCommand(MedicationCommand command) =>
        ParsedVoiceCommand(
          type: VoiceCommandType.medication,
          medication: command,
          originalText: trimmed,
        );
    final medication = MedicationCommandParser.parse(
      trimmed,
      inReminderMode: inReminder,
    );
    if (medication != null) return medicationCommand(medication);

    // 7. Doğrudan Mod Değiştirme Komutları (eski mod adları yeni modlara yönlenir)
    final targetMode = _parseTargetMode(q);
    if (targetMode != null) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.switchMode,
        targetMode: targetMode,
        originalText: trimmed,
      );
    }
    if (RegExp(r'\bonceki mod').hasMatch(q)) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.previousMode,
        originalText: trimmed,
      );
    }
    if (RegExp(r'\b(sonraki|siradaki|diger|baska) mod|\bmodu? degis').hasMatch(q)) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.nextMode,
        originalText: trimmed,
      );
    }

    // 7b. Hatırlatıcının sorusuna kısa cevap: "aspirin", "tansiyon ilacı"
    final answer = inReminder
        ? MedicationCommandParser.parseAnswer(trimmed, slot: reminder.awaitedSlot)
        : null;
    if (answer != null &&
        (reminder.awaitingAnswer ||
            (answer is SetMedication &&
                (answer.edit || answer.window != null)) ||
            MedicationCommandParser.mentionsMedicine(trimmed))) {
      return medicationCommand(answer);
    }

    // 8. Kayıp Eşya araması ("Çantamı bul", "Mavi kupa nerede?", "Şarj
    //    cihazını ara", "Kitap görüyor musun?", ya da yalnızca "bardak").
    //    Sözlük dışı kişisel eşyalar da ("tespihimi bul") aranır.
    final request = ItemQueryParser.parse(trimmed);
    if (request != null && request.searchable) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.findLostItem,
        lostItem: request.query.target,
        itemQuery: request.query,
        originalText: trimmed,
      );
    }
    // "Eşyamı kaybettim": eşya adı yoksa Kayıp Eşya modunu aç (ne aradığını sorar).
    final words = q.split(' ');
    if (request == null && words.any((w) => w.startsWith('kaybet'))) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.switchMode,
        targetMode: AppMode.lostItem,
        originalText: trimmed,
      );
    }

    // 9. Detaylı çevre tarifi (artık kendiliğinden okunmaz; yalnızca istenince)
    if (q.contains('detayli anlat') ||
        q.contains('detayli tarif et') ||
        q.contains('cevremi anlat') ||
        q.contains('etrafimi anlat') ||
        q.contains('etrafimda ne') ||
        q.contains('cevremde ne') ||
        q.contains('ne goruyorsun') ||
        q.contains('cevreyi anlat')) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.describeScene,
        originalText: trimmed,
      );
    }

    // 10. Harita & Yürüme Navigasyonu (Görsel harita ekranı olmadan!)
    if (q.contains('en yakin eczane') ||
        q.contains('en yakin hastane') ||
        q.contains('en yakin metro') ||
        q.contains('en yakin durak') ||
        q.contains('en yakin market')) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.navigateToDestination,
        destination: _extractNearestPoi(q),
        originalText: trimmed,
      );
    }
    final navDest =
        LocationNavigationService.extractNavigationDestination(trimmed);
    if (navDest != null) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.navigateToDestination,
        destination: navDest,
        originalText: trimmed,
      );
    }
    if (q.contains('google maps ac') ||
        q.contains('google haritalar') ||
        q.contains('haritayi ac')) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.openCurrentLocationMaps,
        originalText: trimmed,
      );
    }
    if (q.contains('neredeyim') ||
        q.contains('konumum') ||
        q.contains('hangi sokak') ||
        q.contains('hangi cadde') ||
        q.contains('adresim')) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.readLocation,
        originalText: trimmed,
      );
    }

    // 10b. Hatırlatıcı modunda başka komuta uymayan kısa cümle ilaç adıdır.
    if (answer != null) return medicationCommand(answer);

    // 11. Varsayılan: Çevrimdışı sahne / OCR / SKT / TL Para / Nesne sorusu
    return ParsedVoiceCommand(
      type: VoiceCommandType.askSceneAssistant,
      originalText: trimmed,
    );
  }

  // Gündelik ifadeler. Yalnızca mod adı veya mod işiyle başlayan cümleler
  // sayılır; "bu kaç para" gibi sorular sahne asistanına gider.
  static final RegExp _freeWalkPhrase = RegExp(
    r'^(yuruyus|yuruyuse|yurume)( (yap|gec|basla|ac|mod).*)?$|^yurumek ist|^engel (tani|uyari)',
  );
  static final RegExp _lostItemPhrase = RegExp(
    r'^(esya|esyaya|esyalari)( (bul|ara|gec|mod).*)?$|^arama mod',
  );
  static final RegExp _moneyPhrase = RegExp(
    r'^(para|paraya|banknot|banknota)( (tani|gec|oku|mod).*)?$|\b(parami|paralarimi|banknot|banknotu|banknotlari) say',
  );
  static final RegExp _marketPhrase = RegExp(
    r'^(metin|yazi|etiket|ilac) (oku|okuma|okut|okumak)( |$)',
  );

  /// "Modu para yap", "modu yürüyüş olarak değiştir".
  static final RegExp _setModePhrase = RegExp(
    r'^modu (yuruyus|esya|para|odeme|market|alisveris|metin|ilac|hatirlatici)\b',
  );

  static AppMode? _parseTargetMode(String q) {
    final set = _setModePhrase.firstMatch(q)?.group(1);
    if (set != null) {
      return switch (set) {
        'yuruyus' => AppMode.freeWalk,
        'esya' => AppMode.lostItem,
        'para' || 'odeme' => AppMode.money,
        'hatirlatici' => AppMode.reminder,
        _ => AppMode.market,
      };
    }
    if (RegExp(r'\bhatirlatici|\bhatirlatma mod|^(ilac )?hatirlatma$').hasMatch(q)) {
      return AppMode.reminder;
    }
    // "Yürüyüş yapmak için parka götür" yol tarifidir, mod değil.
    final isRouteRequest = RegExp(r'gotur|\bgit|rota|yol tarif|en yakin').hasMatch(q);
    if (!isRouteRequest) {
      if (_freeWalkPhrase.hasMatch(q)) return AppMode.freeWalk;
      if (_lostItemPhrase.hasMatch(q)) return AppMode.lostItem;
      if (_moneyPhrase.hasMatch(q)) return AppMode.money;
      if (_marketPhrase.hasMatch(q)) return AppMode.market;
    }
    if (q.contains('yuruyus mod') ||
        q.contains('serbest yuruyus') ||
        q.contains('nesne modu') ||
        q.contains('engel modu') ||
        q.contains('detayli mod') ||
        q.contains('detayli cevre') ||
        q.contains('detayli tarife gec')) {
      return AppMode.freeWalk;
    }
    if (q.contains('kayip esya') || q.contains('esya modu') || q.contains('esya moduna')) {
      return AppMode.lostItem;
    }
    if (q == 'para' ||
        q == 'odeme' ||
        q.startsWith('odeme ') ||
        q.contains('parayi say') ||
        q.contains('paralari say') ||
        q.contains('para say') ||
        q.contains('para modu') ||
        q.contains('para moduna') ||
        q.contains('para tanima modu') ||
        q.contains('banknot modu') ||
        q.contains('odeme modu') ||
        q.contains('odeme moduna')) {
      return AppMode.money;
    }
    // "Markete geç", "alışveriş": cümle market/alışveriş ile başlıyorsa mod.
    // "Beni en yakın markete götür" / "markete git" yol tarifidir, mod değil.
    final first = q.split(' ').first;
    if ((!isRouteRequest &&
            (first.startsWith('market') || first.startsWith('alisveris'))) ||
        q.contains('market mod') ||
        q.contains('metin modu') ||
        q.contains('metin moduna') ||
        q.contains('okuma modu') ||
        q.contains('okuma moduna') ||
        q.contains('ilac modu') ||
        q.contains('ilac moduna')) {
      return AppMode.market;
    }
    return null;
  }

  static String _extractNearestPoi(String normalizedQ) {
    if (normalizedQ.contains('eczane')) return 'en yakın eczane';
    if (normalizedQ.contains('hastane')) return 'en yakın hastane';
    if (normalizedQ.contains('metro')) return 'en yakın metro';
    if (normalizedQ.contains('durak')) return 'en yakın otobüs durağı';
    if (normalizedQ.contains('market')) return 'en yakın market';
    return normalizedQ;
  }

  static String _normalizeTurkish(String input) => normalizeTurkish(input);

}
