part of '../blind_vision_home.dart';

/// Modların duyuruları, özet, tekrar, susturma ve konum.
extension _HomeSpeech on _BlindVisionHomeState {
  /// Kayıp eşya durumunun tek seferlik yan etkileri (`ref.listen`):
  /// duyurular konuşulur, "bulundu" belirgin titreşim, VLM'e geçiş hafif
  /// titreşim. Sürekli bip/titreşim burada değil, arama servisindedir.
  void _onLostItemState(LostItemUiState? prev, LostItemUiState next) {
    if (!widget.autoStartPlatformServices) return;
    final suppressed = _isMuted || _isDropBeaconActive;
    final a = next.announcement;
    if (a != null && a.id != prev?.announcement?.id && !suppressed) {
      unawaited(_audioCoordinator.speak(
        a.text,
        priority: next.bulunduDurumu == SearchStatus.found
            ? AudioPriority.criticalResult
            : a.important
            ? AudioPriority.userInteraction
            : AudioPriority.normalAnnouncement,
      ));
    }
    if (next.bulunduDurumu == SearchStatus.found && prev?.bulunduDurumu != SearchStatus.found) {
      unawaited(_haptics.triggerFound());
    }
    if (next.aktifAlgilamaKatmani == DetectorLayer.localVlm &&
        prev?.aktifAlgilamaKatmani != DetectorLayer.localVlm &&
        next.isSearching &&
        !suppressed) {
      unawaited(_haptics.triggerModeSwitch());
    }
  }

  /// Market durumunun tek seferlik yan etkileri (`ref.listen`): cümle, kısa
  /// ses ve titreşim.
  void _onMarketState(MarketUiState? prev, MarketUiState next) {
    if (next.taramaDurumu == ScanStatus.lookingUp && prev?.taramaDurumu != ScanStatus.lookingUp) {
      // Barkod okundu: paketi çevirmeyi bırakabilir.
      if (widget.autoStartPlatformServices && !_isMuted) unawaited(_haptics.triggerModeSwitch());
    }
    final a = next.announcement;
    if (a == null || a.id == prev?.announcement?.id) return;
    showStatus(a.text);
    if (widget.autoStartPlatformServices) unawaited(_announceMarket(a));
  }

  Future<void> _announceMarket(MarketAnnouncement a) async {
    // Alerjen titreşimi sessizdeyken de verilir.
    switch (a.cue) {
      case MarketCue.allergen:
        unawaited(_haptics.triggerAllergenWarning());
      case MarketCue.error:
        if (!_isMuted) unawaited(_haptics.triggerError());
      case MarketCue.found || MarketCue.none:
        break;
    }
    // Mikrofon açıkken ya da ilaç alarmı çalarken konuşulamaz; önemli cümle
    // kaybolmasın diye birkaç kez denenir.
    for (var attempt = 0; attempt < 6; attempt++) {
      if (!mounted || _isMuted || _isDropBeaconActive) return;
      final latest = ref.read(marketControllerProvider).announcement;
      if (attempt > 0 && latest?.id != a.id && a.cue != MarketCue.allergen) return;
      if (attempt == 0 && a.cue == MarketCue.allergen) await _audioCoordinator.playCue(Earcon.allergen);
      final spoken = await _audioCoordinator.speak(
        a.text,
        priority: a.cue == MarketCue.allergen
            ? AudioPriority.criticalResult
            : a.important
            ? AudioPriority.userInteraction
            : AudioPriority.normalAnnouncement,
      );
      if (spoken || !a.important) return;
      await Future<void>.delayed(const Duration(milliseconds: 1500));
    }
  }

  /// Çift dokunma, "Şimdi Oku" ve Ses Açma tuşu -> Aktif modun kısa özetini
  /// bekleme süresi olmadan okur. Serbest Yürüyüşte bu, detaylı çevre tarifidir.
  Future<void> _speakActiveModeSummary() async {
    final summary = _modes.of(_mode).buildSummary();
    if (mounted) _statusBanner = summary;
    if (widget.autoStartPlatformServices) {
      unawaited(_haptics.triggerModeSwitch());
      await _audioCoordinator.speak(
        summary,
        priority: AudioPriority.userInteraction,
      );
    }
  }

  /// Yukarı kaydırma veya sesli "Neredeyim?" -> Canlı GPS adresini doğrudan sesli okur.
  Future<void> _speakCurrentLocation() async {
    final loc = _locationService.snapshot;
    final msg = loc.spokenLocation;
    // Konum yoksa veya takip durduysa "tekrar dene" gerçekten işe yarasın.
    if (widget.autoStartPlatformServices &&
        (!loc.isTracking || !loc.isAddressCurrent)) {
      unawaited(_locationService.startTracking());
    }
    if (mounted) _statusBanner = msg;
    if (widget.autoStartPlatformServices) {
      await _audioCoordinator.speak(
        msg,
        priority: AudioPriority.userInteraction,
      );
    }
  }

  /// Aşağı kaydırma veya "Sus" / "Devam et" -> Arka plan uyarılarını susturur / açar.
  Future<void> _toggleMute({bool? forceMute}) async {
    if (_isDropBeaconActive) {
      await _stopDropBeacon(announce: true);
      return;
    }
    final nextMuted = forceMute ?? !_isMuted;
    _isMuted = nextMuted;
    _statusBanner = nextMuted
        ? 'Sessiz moda alındı. Acil engelde yalnızca titreşim veririm. Devam için aşağı kaydır veya devam et de.'
        : 'Sesli rehberlik devam ediyor.';
    if (nextMuted) {
      await _audioCoordinator.silenceAll();
    }
    // Sessizdeyken titreşimle geçen engeller ses açılınca yeniden söylensin.
    _decisionEngine.resetCooldowns();
    if (widget.autoStartPlatformServices) {
      unawaited(_haptics.triggerModeSwitch());
      await _audioCoordinator.speak(
        nextMuted
            ? 'Sessiz moda alındı. Acil engelde yalnızca titreşim veririm. Devam etmek için aşağı kaydır veya devam et de.'
            : 'Sesli rehberlik devam ediyor.',
        priority: AudioPriority.userInteraction,
      );
    }
  }

  /// Sesli "Ses testi yap" komutu -> Ekrana bakmadan Sol / Orta / Sağ 3B kulaklık testi.
  Future<void> _runGuidedAudioTest() async {
    await _audioCoordinator.silenceAll();
    if (!widget.autoStartPlatformServices) {
      if (mounted) _statusBanner = '3B ses testi tamamlandı.';
      return;
    }

    const steps = <({String label, double azimuth})>[
      (label: 'Sol', azimuth: -0.95),
      (label: 'Orta', azimuth: 0.0),
      (label: 'Sağ', azimuth: 0.95),
    ];

    if (mounted) _statusBanner = '3B kulaklık yön testi yapılıyor...';
    for (final step in steps) {
      await _audioCoordinator.speak(
        step.label,
        priority: AudioPriority.userInteraction,
      );
      await Future<void>.delayed(const Duration(milliseconds: 650));
      await _spatialAudio.playTestCue(azimuth: step.azimuth);
      await Future<void>.delayed(const Duration(milliseconds: 550));
    }
    const done = 'Üç boyutlu ses testi tamamlandı.';
    if (mounted) _statusBanner = done;
    await _audioCoordinator.speak(
      done,
      priority: AudioPriority.userInteraction,
    );
  }

  /// Tek dokunuşla son anonsu veya aktif modun özetini tekrarlar (Bilal Flutter üst HUD butonu).
  Future<void> _repeatLastAnnouncement() async {
    // Arama sürüyorsa son cümle değil, aramanın güncel durumu söylenir.
    final searchStatus = _mode == AppMode.lostItem ? _modes.lostItem.repeat(DateTime.now()) : null;
    if (searchStatus != null && mounted) _statusBanner = searchStatus;
    final text = searchStatus ??
        // Ekranda tutar gizlidir; kulaklık varsa tekrar yine söylenebilmeli.
        (_hidesMoney ? _modes.money.buildSummary() : null) ??
        (_statusBanner.trim().isNotEmpty ? _statusBanner : _mode.spokenAnnouncement);
    if (widget.autoStartPlatformServices) {
      unawaited(_haptics.triggerModeSwitch());
      await _audioCoordinator.speak(
        text,
        priority: AudioPriority.userInteraction,
      );
    }
  }

  /// TalkBack açıkken konuşma: cümle canlı bölgeye yazılır, TalkBack okur.
  /// Aynı cümle art arda gelirse sona boşluk eklenip çıkarılır; canlı bölge
  /// yalnızca metin değişince okunduğu için tekrar da duyulur.
  void _sayWithScreenReader(String text, AudioPriority priority) {
    final current = _uiState.screenReaderText;
    final next = current.trimRight() == text
        ? (current.endsWith(' ') ? text : '$text ')
        : text;
    _patchUi((s) => s.copyWith(screenReaderText: next));
  }

  /// "Çantamı bul" / "Mavi kupa nerede?": aranabiliyorsa Kayıp Eşya moduna
  /// geçip aramayı başlatır; aranamıyorsa (model yok, çevrimdışı) bunu
  /// açıkça söyler.
  Future<void> _startLostItemSearch(ItemQuery query) async {
    final unavailable = _modes.lostItem.unavailableMessage(query);
    if (unavailable != null) {
      final msg = unavailable;
      if (mounted) _statusBanner = msg;
      if (widget.autoStartPlatformServices) {
        unawaited(_haptics.triggerError());
        await _audioCoordinator.playCue(Earcon.error);
        await _audioCoordinator.speak(
          msg,
          priority: AudioPriority.userInteraction,
        );
      }
      return;
    }
    final capitalized = _modes.lostItem.beginSearch(query);
    if (_mode == AppMode.lostItem) {
      if (mounted) _statusBanner = capitalized;
      if (widget.autoStartPlatformServices) {
        await _audioCoordinator.speak(
          capitalized,
          priority: AudioPriority.userInteraction,
        );
      }
    } else {
      // Hedef mod lostItem olduğu için _switchToMode aramayı temizlemez.
      await _switchToMode(AppMode.lostItem, spokenOverride: capitalized);
    }
  }
}
