import '../../features/lost_item/domain/item_detector.dart';
import '../../features/lost_item/domain/item_query_parser.dart';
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
  markTrialFalseAlarm,
  markTrialCorrect,
  readTrialSummary,
  openAppSettings,
  openMapPanel,
  readHelp,
  askSceneAssistant,
}

/// Ayrıştırılmış Türkçe sesli komut çıktısı.
class ParsedVoiceCommand {
  const ParsedVoiceCommand({
    required this.type,
    this.destination,
    this.targetMode,
    this.lostItem,
    this.itemQuery,
    this.originalText = '',
  });

  final VoiceCommandType type;
  final String? destination;
  final AppMode? targetMode;

  /// [VoiceCommandType.findLostItem] için aranan eşya (ör. `'çanta'`, `'anahtar'`).
  final String? lostItem;

  /// [VoiceCommandType.findLostItem] için tam sorgu (renk, nitelik, sınıflar).
  final ItemQuery? itemQuery;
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
      'Yürüyüş modu, kayıp eşya modu, para modu, market modu veya hangi moddayım. '
      'Para modunda saymaya başla, sonuncuyu sil, toplam ne kadar, saymayı bitir veya sıfırla. '
      'Çantamı bul, mavi kupa nerede, ne arayabiliyorum, tekrar et, aramayı durdur, aramaya devam et, '
      'etrafımda neler var, feneri aç veya sus. '
      'Ekrana bir kez dokunarak veya yana kaydırarak mod değiştir, iki kez dokunarak aktif modun özetini dinle, '
      'yukarı kaydırarak konumunu dinle, aşağı kaydırarak sustur.';

  static ParsedVoiceCommand parse(
    String rawSpoken, {
    bool awaitingTorchConsent = false,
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

    // 1b. Kayıp eşya aramasını durdur ("Aramayı durdur", "aramayı bitir")
    if (RegExp(r'aramayi (durdur|bitir|iptal|kapat|birak|kes)').hasMatch(q)) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.stopLostItemSearch,
        originalText: trimmed,
      );
    }

    // 1b1. "Aramaya devam et" (bulunduktan / durdurulduktan sonra), "Tekrar et"
    if (RegExp(r'aramaya devam|aramayi surdur|aramayi yeniden baslat').hasMatch(q)) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.resumeLostItemSearch,
        originalText: trimmed,
      );
    }
    if (RegExp(r'^(tekrar et|tekrarla|tekrar soyle|bir daha soyle|bir daha|ne dedin|tekrar)( |$)').hasMatch(q)) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.repeatLast,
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
    if (RegExp(r'saymaya (basla|gec)|saymayi baslat|tek tek say').hasMatch(q)) {
      return ParsedVoiceCommand(type: VoiceCommandType.moneyStartCounting, originalText: trimmed);
    }
    if (RegExp(r'saymayi (bitir|durdur|kapat|sonlandir)|sayma bitti').hasMatch(q)) {
      return ParsedVoiceCommand(type: VoiceCommandType.moneyFinishCounting, originalText: trimmed);
    }
    if (RegExp(r'sonuncuyu (sil|cikar|geri al)|son parayi (sil|cikar|geri al)').hasMatch(q)) {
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

    // 7. Doğrudan Mod Değiştirme Komutları (eski mod adları yeni modlara yönlenir)
    final targetMode = _parseTargetMode(q);
    if (targetMode != null) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.switchMode,
        targetMode: targetMode,
        originalText: trimmed,
      );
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

    // 11. Varsayılan: Çevrimdışı sahne / OCR / SKT / TL Para / Nesne sorusu
    return ParsedVoiceCommand(
      type: VoiceCommandType.askSceneAssistant,
      originalText: trimmed,
    );
  }

  static AppMode? _parseTargetMode(String q) {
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
    final isRouteRequest = RegExp(r'gotur|\bgit|rota|yol tarif|en yakin').hasMatch(q);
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
