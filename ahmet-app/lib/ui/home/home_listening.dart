part of '../blind_vision_home.dart';

/// Bas-Konuş, konuşma izni ve tutar gizliliği.
extension _HomeListening on _BlindVisionHomeState {
  Future<void> _startPushToTalk() async {
    if (_isListening) {
      // İkinci basış = "bitti": söylenen varsa işlenir. Oturumun kapanışı ve
      // mikrofon kilidinin açılması yalnızca STT bitiş olayından (veya emniyet
      // zamanlayıcısından) gelir; burada kilide dokunulmaz.
      final session = _listeningSession;
      final hadSttSession = await _voiceAssistant.stopListening();
      if (!hadSttSession) {
        // STT henüz başlamadıysa (açılış sesi çalarken basıldı) oturumu doğrudan kapat.
        if (session != null) {
          await _audioCoordinator.endListening(
            session,
            ListeningEndReason.cancelled,
          );
        } else if (mounted) {
          _isListening = false;
        }
      }
      return;
    }

    _isListening = true;
    _lastTranscript = '';
    _statusBanner = 'Dinliyorum... Sorunu söyle.';

    if (!widget.autoStartPlatformServices) return;

    if (_acceptsOnlineSpeech()) {
      _isListening = false;
      _voiceAssistant.allowOnlineSpeech = true;
      await _saveSetting(onlineSpeechKey, true);
      const msg = 'İnternetli konuşma açıldı. Kapatmak için internetli konuşmayı kapat de. Şimdi uzun basıp konuşabilirsin.';
      showStatus(msg);
      await _audioCoordinator.speak(msg, priority: AudioPriority.userInteraction);
      return;
    }

    if (_audioCoordinator.isOutputSuspended) {
      // Görüşme sürerken mikrofon açılmaz; titreşimle bildir.
      unawaited(_haptics.triggerError());
      if (mounted) {
        _isListening = false;
        _statusBanner = 'Görüşme sürerken sesli komut kullanılamaz.';
      }
      return;
    }

    // Alarm sesi mikrofona karışmasın; içilmediyse 10 dakika sonra yine çalar.
    if (_medicationRinging) await _medicationAlarm.silence();

    final session = await _audioCoordinator.beginListening();
    _listeningSession = session;
    unawaited(_haptics.triggerListeningStart());
    // Açılış sesi çalarken kullanıcı vazgeçtiyse STT'yi hiç başlatma.
    if (!_audioCoordinator.isListeningSession(session)) return;

    final started = await _voiceAssistant.startListening(
      onPartialResult: (partial) {
        if (mounted) _lastTranscript = partial;
      },
      onEnded: (reason, words, alternatives) =>
          unawaited(_onSttEnded(session, reason, words, alternatives)),
    );

    if (!started) {
      await _audioCoordinator.endListening(
        session,
        _voiceAssistant.needsOnlineConsent
            ? ListeningEndReason.onDeviceUnavailable
            : ListeningEndReason.startFailed,
      );
    }
  }

  /// STT oturumu bitti: kilidi koordinatör üzerinden (tek noktadan) aç,
  /// anlamlı bir metin geldiyse komutu işle.
  Future<void> _onSttEnded(
    int session,
    ListeningEndReason reason,
    String heard,
    List<String> alternatives,
  ) async {
    final accepted = await _audioCoordinator.endListening(session, reason);
    // Söylenen metin kayda yazılmaz; yalnızca oturumun nasıl bittiği yazılır.
    log.info(
      _tag,
      'Dinleme bitti: ${reason.name}, ${alternatives.length} başka tahmin',
    );
    if (!accepted || reason != ListeningEndReason.result) return;
    final words = VoiceCommandRouter.chooseBest(
      heard,
      alternatives,
      awaitingTorchConsent: awaitingTorchConsent,
      reminder: reminderContext,
      marketActive: _mode == AppMode.market,
    );
    if (mounted) {
      _lastTranscript = words;
      _statusBanner = 'Analiz ediliyor: "$words"';
    }
    _countCommand(words);
    await _voiceCommands.handle(words);
  }

  /// Test Modu'nun gördüğü komut türü; söylenen cümle verilmez.
  void _countCommand(String words) {
    final cmd = VoiceCommandRouter.parse(
      words,
      awaitingTorchConsent: awaitingTorchConsent,
      reminder: reminderContext,
      marketActive: _mode == AppMode.market,
    );
    _study.commandHeard(
      <String?>[cmd.type.name, cmd.market?.type.name, cmd.targetMode?.name, cmd.lostItem].nonNulls.join(':'),
    );
  }

  /// Uyarı cümlesi bittikten sonraki uzun basma izin sayılır. Cümle sürerken
  /// basan kullanıcı neye izin verdiğini duymamış olabilir.
  bool _acceptsOnlineSpeech() {
    final offeredAt = _onlineSpeechOfferedAt;
    if (offeredAt == null || _audioCoordinator.isSpeechBusy) return false;
    _onlineSpeechOfferedAt = null;
    return _voiceAssistant.needsOnlineConsent &&
        DateTime.now().difference(offeredAt) < const Duration(minutes: 1);
  }

  Future<void> _loadPrivacySettings() async {
    // Takılan bir veritabanı uygulamanın açılışını bekletmesin.
    const limit = Duration(seconds: 2);
    try {
      _amountVoice = AmountVoice.fromName(
        await _settings.setting(amountVoiceKey).timeout(limit),
      );
      _modes.money.flags = MoneyFeatureFlags(
        coinsEnabled:
            await _settings.setting(coinsEnabledKey).timeout(limit) != coinsOff,
      );
      _voiceAssistant.allowOnlineSpeech =
          await _settings.setting(onlineSpeechKey).timeout(limit) != null;
    } catch (e, st) {
      // Gizliyi seçmiş biri olabilir; bilinmiyorsa tutar yüksek sesle söylenmez.
      _amountVoice = AmountVoice.private;
      log.warning(_tag, 'Gizlilik ayarları okunamadı', e, st);
    }
  }

  Future<void> _saveSetting(String key, bool enabled) =>
      _saveText(key, enabled ? '1' : null);

  Future<void> _saveText(String key, String? value) async {
    if (!widget.autoStartPlatformServices) return;
    try {
      await _settings.setSetting(key, value);
    } catch (e, st) {
      log.warning(_tag, 'Gizlilik ayarı yazılamadı', e, st);
    }
  }

  /// Tutar hoparlörden söylenmeyecek mi? Kullanıcının kendi söylediği
  /// tutarların hesabı ("para üstü 35 lira") gizlenmez.
  bool _keepsPrivate(String text) =>
      _hidesMoney &&
      _amountVoice == AmountVoice.private &&
      !_spatialAudio.isHeadphoneConnected &&
      text != _modes.money.publicAnswer;

  bool _isWhispered(String text) =>
      _hidesMoney &&
      _amountVoice == AmountVoice.whisper &&
      !_spatialAudio.isHeadphoneConnected &&
      MoneyPrivacy.mentionsAmount(text);

  String _filterSpeech(String text) =>
      _keepsPrivate(text) ? MoneyPrivacy.speech(text) : text;

  void _onSpeechStarted(String text) {
    _study.responseStarted();
    if (!_keepsPrivate(text)) return;
    final code = MoneyPrivacy.codes[MoneyPrivacy.singleNote(text)];
    if (code != null) unawaited(_haptics.triggerCode(code, leadMs: 1800));
  }
}
