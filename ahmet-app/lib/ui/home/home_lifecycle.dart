part of '../blind_vision_home.dart';

/// Açılış, arka plan, çağrı kesintisi ve geri dönüş.
extension _HomeLifecycle on _BlindVisionHomeState {
  Future<void> _bootstrapAllSystems() async {
    unawaited(_refreshMedication());
    await _loadPrivacySettings();
    final permissionIssues = await _permissions.requestAll();

    await _spatialAudio.initialize();
    await _voiceAssistant.initialize();
    _deviceSensors.start();
    _sensorManager.initialize();
    _wireAudioInterruptions();
    _subs.add(
      _foreground.stoppedByUser.listen(
        (_) => unawaited(_onForegroundStoppedByUser()),
      ),
    );
    unawaited(_audioInterruptions.start());

    // Sıfır ayarlı tak-çalıştır ESP32 otomatik bağlantısı (donanım yoksa sessizce kamera modunda kalır)
    unawaited(_sensorManager.autoConnectIfAvailable(silentIfNone: true));

    final locationDenied = permissionIssues.any(
      (i) => i.permission == AppPermission.location,
    );
    if (!locationDenied) {
      // GPS konum izni ile adres bilgisini arka planda hemen aç
      unawaited(_locationService.startTracking());
    }

    final cameraDenied = permissionIssues.any(
      (i) => i.permission == AppPermission.camera,
    );
    String? cameraFailure;
    if (!cameraDenied) {
      try {
        await _visionPipeline.initialize();
      } catch (e, st) {
        log.error(_tag, 'Kamera başlatılamadı', e, st);
        cameraFailure = 'Kamera açılamadı. Başka bir uygulama kamerayı kullanıyor olabilir; onu kapatıp BlindVision\'a geri dön.';
      }
    }
    _cameraUnavailable = cameraDenied || cameraFailure != null;

    if (mounted) {
      _cameraError = _cameraUnavailable
          ? (cameraFailure ?? 'Kamera izni verilmedi.')
          : null;
      _statusBanner = _cameraUnavailable
          ? (cameraFailure ?? 'Kamera izni gerekli.')
          : (_visionPipeline.isYoloReady
                ? 'Yapay zeka aktif — çevre taranıyor.'
                : 'Kamera hazır. Yapay zeka motoru başlatılıyor...');
    }

    final permissionText = PermissionService.spokenSummary(permissionIssues);
    final greeting = StringBuffer('BlindVision hazır. ');
    if (!_cameraUnavailable) {
      greeting.write(
        '${_mode.spokenAnnouncement} Mod değiştirmek için ekrana bir kez dokun veya yana kaydır. '
        'Konuşmak için ekrana uzun bas veya ses kısma tuşuna bas. Yardım için yardım de.',
      );
    } else if (cameraFailure != null) {
      greeting.write(cameraFailure);
    }
    if (permissionText != null) greeting.write(' $permissionText');
    await _audioCoordinator.speak(
      greeting.toString(),
      priority: AudioPriority.userInteraction,
    );
    if (permissionIssues.any((i) => i.permission.critical)) {
      unawaited(_haptics.triggerError());
    }
    if (!mounted) return;
    _visionTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _checkVision(),
    );

    // Ekran kilitlenince de engel uyarıları sürsün (Android ön plan servisi).
    await _startBackgroundGuidance(permissionIssues);

    // Kamera veya mikrofon kalıcı olarak reddedildiyse ayarları bir kez aç.
    await _permissions.openSettingsForCriticalIfNeeded(permissionIssues);
  }

  /// Android ön plan servisini yalnızca izni verilmiş türlerle başlatır.
  /// Uygulama görünürken çağrılmalı (Android 14+ kuralı).
  Future<void> _startBackgroundGuidance(List<PermissionIssue> issues) async {
    if (!widget.autoStartPlatformServices ||
        !_foreground.isSupported ||
        _foregroundStoppedByUser ||
        _inBackground) {
      return;
    }
    await _foreground.start(
      camera: !issues.any((i) => i.permission == AppPermission.camera),
      microphone: !issues.any((i) => i.permission == AppPermission.microphone),
    );
  }

  /// Bildirimdeki "Durdur": arka plandaysak kamerayı ve sesleri hemen bırak.
  Future<void> _onForegroundStoppedByUser() async {
    _foregroundStoppedByUser = true;
    if (!_inBackground) return;
    await _audioCoordinator.speak(
      'Arka plan rehberliği durduruldu. Devam etmek için BlindVision\'ı aç.',
      priority: AudioPriority.userInteraction,
    );
    if (_inBackground) _suspendForBackground();
  }

  /// Arka plana geçiş. Ön plan servisi çalışıyorsa kamera, engel uyarıları ve
  /// çağrı algılama sürer; çalışmıyorsa Android kamerayı geri alacağı için
  /// kamera bırakılır ve sesler susturulur.
  Future<void> _enterBackground() async {
    // Ekran kapalıyken dinleme açık kalmasın; mikrofon kilidi asılı kalmasın.
    await _voiceAssistant.cancelListening();
    if (await _foreground.refreshRunning()) {
      log.info(_tag, 'Arka planda rehberlik sürüyor (ön plan servisi)');
      return;
    }
    if (_inBackground) _suspendForBackground();
  }

  /// Çağrı / sistem kesintisi: ses hattını askıya al, bitince devam et.
  void _wireAudioInterruptions() {
    _subs.add(
      _audioInterruptions.changes.listen((change) {
        unawaited(_onAudioInterruption(change));
      }),
    );
    _subs.add(
      _audioInterruptions.becameNoisy.listen((_) {
        unawaited(
          _audioCoordinator.speak(
            'Kulaklık çıkarıldı, sesler hoparlörden gelecek.',
            priority: AudioPriority.userInteraction,
          ),
        );
      }),
    );
  }

  Future<void> _onAudioInterruption(AudioInterruptionChange change) async {
    if (change.suspended) {
      await _voiceAssistant.cancelListening();
      await _audioCoordinator.suspendOutput();
      if (mounted) {
        _statusBanner = change.reason == AudioSuspendReason.phoneCall
            ? 'Telefon görüşmesi sürüyor — sesli rehberlik duraklatıldı.'
            : 'Ses başka bir uygulama tarafından kesildi — rehberlik duraklatıldı.';
      }
      return;
    }
    _audioCoordinator.resumeOutput();
    const msg = 'Sesli rehberlik devam ediyor.';
    if (mounted) _statusBanner = msg;
    await _audioCoordinator.speak(msg, priority: AudioPriority.userInteraction);
  }

  /// Uygulama ön plana dönünce izinleri ve kamerayı yeniden denetler;
  /// izin ayarlardan sonradan verildiyse kamerayı sıfırdan kurar.
  Future<void> _recoverAfterResume() async {
    if (_isRecoveringAfterResume) return;
    _isRecoveringAfterResume = true;
    try {
      _audioInterruptions.resumePolling();
      final issues = await _permissions.checkAll();
      final cameraDenied = issues.any(
        (i) => i.permission == AppPermission.camera,
      );

      if (cameraDenied) {
        _cameraUnavailable = true;
        final issue = issues.firstWhere(
          (i) => i.permission == AppPermission.camera,
        );
        if (mounted) {
          _cameraError = 'Kamera izni verilmedi.';
          _statusBanner = issue.spokenProblem;
        }
        await _audioCoordinator.speak(
          issue.spokenMessage,
          priority: AudioPriority.userInteraction,
        );
        return;
      }

      final wasUnavailable = _cameraUnavailable;
      final ok = await _visionPipeline.resumeCamera();
      _cameraSuspended = false;
      _cameraUnavailable = !ok;
      if (!mounted) return;
      _isTorchOn = _visionPipeline.isTorchOn;
      _cameraError = ok ? null : 'Kamera yeniden açılamadı.';
      if (!ok) {
        _statusBanner = 'Kamera yeniden açılamadı.';
      } else if (wasUnavailable) {
        _statusBanner = 'Kamera açıldı.';
      }
      if (!ok) {
        unawaited(_haptics.triggerError());
        await _audioCoordinator.speak(
          'Kamera yeniden açılamadı. Uygulamayı kapatıp tekrar açmayı dene.',
          priority: AudioPriority.userInteraction,
        );
      } else if (wasUnavailable) {
        await _audioCoordinator.speak(
          'Kamera açıldı. ${_mode.spokenAnnouncement}',
          priority: AudioPriority.userInteraction,
        );
      }
      if (!issues.any((i) => i.permission == AppPermission.location)) {
        unawaited(_locationService.startTracking());
      }
      if (ok) await _startBackgroundGuidance(issues);
    } finally {
      _isRecoveringAfterResume = false;
    }
  }

  void _onMedicationRinging(bool ringing) {
    _medicationRinging = ringing;
    _audioCoordinator.externalAlarmActive = ringing;
    if (ringing) {
      showStatus('İLAÇ ALARMI. İçtiysen uzun bas ve içtim de. Susturmak için bir kez dokun.');
    } else {
      // Alarm ekranından "içtim" denmiş olabilir.
      unawaited(_medication.refresh());
    }
  }

  /// Uygulama alarm çalarken açıldıysa çalma olayı kaçmıştır; durumu okur.
  Future<void> _refreshMedication() async {
    await _medication.refresh();
    if (mounted && _medication.isRinging && !_medicationRinging) {
      _onMedicationRinging(true);
    }
  }

  Future<void> _silenceMedicationAlarm() async {
    await _medicationAlarm.silence();
    await _audioCoordinator.speak(
      'Alarm sustu. İçtim demezsen 10 dakika sonra tekrar hatırlatırım.',
      priority: AudioPriority.userInteraction,
    );
  }
}
