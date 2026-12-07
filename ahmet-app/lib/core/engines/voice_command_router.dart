import '../../services/location/location_navigation_service.dart';
import '../models/app_mode.dart';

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
  torchOn,
  torchOff,
  torchDecline,
  openDeveloperPanel,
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
    this.originalText = '',
  });

  final VoiceCommandType type;
  final String? destination;
  final AppMode? targetMode;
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
      'Detaylı anlat, metin oku, para tanı, feneri aç veya sus. '
      'Ekrana iki kez dokunarak mod değiştir, yukarı kaydırarak konumunu dinle, '
      'aşağı kaydırarak sustur.';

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

    // 3. Sustur / Devam Et
    if (q == 'sus' ||
        q.contains('sessiz ol') ||
        q.contains('sessize al') ||
        q.contains('duraklat') ||
        q.contains('sesi kes') ||
        q.contains('konusma')) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.pauseAssistant,
        originalText: trimmed,
      );
    }
    if (q == 'devam' ||
        q.contains('devam et') ||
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

    // 5. Gizli Refakatçi / Geliştirici Panelleri (yalnızca açıkça istenirse)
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

    // 7. Harita & Yürüme Navigasyonu (Görsel harita ekranı olmadan!)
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

    // 8. Doğrudan Mod Değiştirme Komutları
    if (q.contains('detayli mod') ||
        q.contains('detayli cevre') ||
        q.contains('detayli tarife gec')) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.switchMode,
        targetMode: AppMode.detailedDescription,
        originalText: trimmed,
      );
    }
    if (q.contains('nesne modu') || q.contains('engel modu')) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.switchMode,
        targetMode: AppMode.objectDetection,
        originalText: trimmed,
      );
    }
    if (q.contains('metin modu') ||
        q.contains('okuma modu') ||
        q.contains('ilac modu')) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.switchMode,
        targetMode: AppMode.textReading,
        originalText: trimmed,
      );
    }
    if (q.contains('para modu') ||
        q.contains('para tanima modu') ||
        q.contains('banknot modu')) {
      return ParsedVoiceCommand(
        type: VoiceCommandType.switchMode,
        targetMode: AppMode.currencyRecognition,
        originalText: trimmed,
      );
    }

    // 9. Varsayılan: Çevrimdışı sahne / OCR / SKT / TL Para / Nesne sorusu
    return ParsedVoiceCommand(
      type: VoiceCommandType.askSceneAssistant,
      originalText: trimmed,
    );
  }

  static String _extractNearestPoi(String normalizedQ) {
    if (normalizedQ.contains('eczane')) return 'en yakın eczane';
    if (normalizedQ.contains('hastane')) return 'en yakın hastane';
    if (normalizedQ.contains('metro')) return 'en yakın metro';
    if (normalizedQ.contains('durak')) return 'en yakın otobüs durağı';
    if (normalizedQ.contains('market')) return 'en yakın market';
    return normalizedQ;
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
        .replaceAll(RegExp(r'[^\w\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }
}
