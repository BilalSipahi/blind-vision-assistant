part of '../blind_vision_home.dart';

/// Dokunma, kaydırma, tuş ve ekran okuyucu eylemleri.
extension _HomeGestures on _BlindVisionHomeState {
  /// Ses tuşu, BLE düğme veya simülasyondan gelen donanım komutu.
  void _onHardwareTrigger(HardwareTrigger trigger) => _onGesture(switch (trigger) {
    HardwareTrigger.pushToTalk => InputGesture.keyShort,
    HardwareTrigger.stopActive => InputGesture.keyLong,
    HardwareTrigger.describeScene => InputGesture.keySecondary,
    HardwareTrigger.nextMode => InputGesture.swipeLeft,
    HardwareTrigger.previousMode => InputGesture.swipeRight,
  });

  /// Dokunma, kaydırma ve tuşların tek giriş noktası ([InputArbitration]).
  void _onGesture(InputGesture gesture) => unawaited(
    switch (InputArbitration.resolve(gesture, hasSubFunctions: _hasSubFunctions)) {
      InputAction.nextMode => _cycleMode(),
      InputAction.previousMode => _cycleMode(reverse: true),
      InputAction.modeSummary => _speakActiveModeSummary(),
      InputAction.torch => _handleTripleTapTorch(),
      InputAction.pushToTalk => _startPushToTalk(),
      InputAction.nextSubFunction => _cycleSubFunction(),
      InputAction.previousSubFunction => _cycleSubFunction(reverse: true),
      InputAction.whereAmI => _speakCurrentLocation(),
      InputAction.toggleMute => _toggleMute(),
      InputAction.stopActive => stopActive(),
    },
  );

  /// Para ve Market'te dikey kaydırma: sıradaki alt işlev.
  Future<void> _cycleSubFunction({bool reverse = false}) async {
    final controller = _modes.of(_mode);
    final count = controller.subFunctions.length;
    if (count < 2) return;
    final next = (controller.subFunctionIndex + (reverse ? -1 : 1) + count) % count;
    await _sayNow(await controller.selectSubFunction(next));
  }

  /// 1 / 2 / 3 dokunma ayrıştırıcısı:
  /// Mikrofon açıkken dokunma, dinlemeyi bitirir (mod değişmez).
  /// - 1 dokunma: Düşme bulucu aktifse yalnızca onu durdurur; değilse sıradaki
  ///   moda geçer ve yeni modu sesli söyler.
  /// - 2 dokunma: Aktif modun kısa özetini okur (Yürüyüşte detaylı çevre tarifi).
  /// - 3 dokunma: Fener onayı sorar veya feneri açar/kapatır (#3).
  void _handleScreenTap() {
    if (_isDropBeaconActive) {
      _pendingTapCount = 0;
      _tapDecisionTimer?.cancel();
      unawaited(_stopDropBeacon(announce: true));
      return;
    }

    if (_medicationRinging) {
      _pendingTapCount = 0;
      _tapDecisionTimer?.cancel();
      unawaited(_silenceMedicationAlarm());
      return;
    }

    // Dinlerken mod değiştirmek anonsu mikrofona karıştırır: dokunma "bitti" sayılır.
    if (_isListening) {
      _pendingTapCount = 0;
      _tapDecisionTimer?.cancel();
      unawaited(_startPushToTalk());
      return;
    }

    _pendingTapCount++;
    _tapDecisionTimer?.cancel();

    if (_pendingTapCount >= 3) {
      _pendingTapCount = 0;
      _onGesture(InputGesture.tripleTap);
      return;
    }

    _tapDecisionTimer = Timer(const Duration(milliseconds: 280), () {
      final taps = _pendingTapCount;
      _pendingTapCount = 0;
      if (!mounted) return;
      if (taps == 1) {
        _onGesture(InputGesture.tap);
      } else if (taps == 2) {
        _onGesture(InputGesture.doubleTap);
      }
    });
  }

  /// 3 kez dokunma -> Fener kapalıysa önce sorar (veya karanlık onayı bekleniyorsa açar),
  /// açıksa kapatır.
  Future<void> _handleTripleTapTorch() async {
    final now = DateTime.now();
    if (_isTorchOn) {
      await _setTorch(false, spoken: 'Fener kapatıldı.');
      return;
    }

    final hasPendingConsent =
        _awaitingTorchConsentUntil != null &&
        now.isBefore(_awaitingTorchConsentUntil!);

    if (hasPendingConsent) {
      _awaitingTorchConsentUntil = null;
      await _setTorch(true, spoken: 'Fener açıldı.');
      return;
    }

    // İlk üçlü dokunuşta önce kullanıcıya sor ve 15 sn onay penceresi aç
    _awaitingTorchConsentUntil = now.add(const Duration(seconds: 15));
    const askMsg =
        'Feneri açayım mı? Onaylamak için tekrar üç kez dokun veya feneri aç de.';
    if (mounted) _statusBanner = askMsg;
    if (widget.autoStartPlatformServices) {
      unawaited(_haptics.triggerModeSwitch());
      await _audioCoordinator.speak(
        askMsg,
        priority: AudioPriority.userInteraction,
      );
    }
  }

  Future<void> _setTorch(bool enable, {required String spoken}) async {
    if (widget.autoStartPlatformServices) {
      final ok = await _visionPipeline.setTorchEnabled(enable);
      if (mounted) {
        _isTorchOn = ok ? enable : _isTorchOn;
        _statusBanner = ok ? spoken : 'Bu cihazda kamera feneri açılamadı.';
      }
      await _audioCoordinator.speak(
        ok ? spoken : 'Bu cihazda kamera feneri açılamadı.',
        priority: AudioPriority.userInteraction,
      );
    } else if (mounted) {
      _isTorchOn = enable;
      _statusBanner = spoken;
    }
  }

  /// Yatay kaydırma -> Modlar arası ileri/geri geçiş.
  void _handleHorizontalSwipe(DragEndDetails details) {
    final v = details.primaryVelocity ?? 0;
    if (v.abs() < 350) return;
    _onGesture(v > 0 ? InputGesture.swipeRight : InputGesture.swipeLeft);
  }

  /// Dikey kaydırma -> Yukarı = "Neredeyim?" konum oku; Aşağı = Sustur / Devam et.
  void _handleVerticalSwipe(DragEndDetails details) {
    final v = details.primaryVelocity ?? 0;
    if (v.abs() < 350) return;
    _onGesture(v < 0 ? InputGesture.swipeUp : InputGesture.swipeDown);
  }

  /// Ekran okuyucu (TalkBack / VoiceOver) eylemleri: kaydırma jestlerinin karşılığı.
  Map<EyesFreeAction, VoidCallback> get _accessibilityActions =>
      <EyesFreeAction, VoidCallback>{
        EyesFreeAction.nextMode: () => unawaited(_cycleMode()),
        EyesFreeAction.previousMode: () => unawaited(_cycleMode(reverse: true)),
        EyesFreeAction.modeSummary: () => unawaited(_speakActiveModeSummary()),
        EyesFreeAction.voiceCommand: () => unawaited(_startPushToTalk()),
        if (_hasSubFunctions) ...<EyesFreeAction, VoidCallback>{
          EyesFreeAction.nextSubFunction: () => unawaited(_cycleSubFunction()),
          EyesFreeAction.previousSubFunction: () =>
              unawaited(_cycleSubFunction(reverse: true)),
        },
        EyesFreeAction.whereAmI: () => unawaited(_speakCurrentLocation()),
        EyesFreeAction.toggleMute: () => unawaited(_toggleMute()),
        EyesFreeAction.toggleTorch: () => unawaited(_handleTripleTapTorch()),
        EyesFreeAction.stopActive: () => unawaited(stopActive()),
      };
}
