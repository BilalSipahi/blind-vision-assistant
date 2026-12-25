part of '../blind_vision_home.dart';

/// Görüntü nöbetçisi, kamera sağlığı, düşen telefon ve mesafe sensörü.
extension _HomeSafety on _BlindVisionHomeState {
  void _checkVision() {
    if (!mounted) return;
    if (_cameraUnavailable ||
        _cameraSuspended ||
        _isRecoveringAfterResume ||
        _isRestartingCamera ||
        _visionPipeline.isCapturingPhoto ||
        _mode == AppMode.reminder) { // hatırlatıcı kamera kullanmaz
      _visionWatchdog.pause();
      return;
    }
    final report = _visionWatchdog.check(
      DateTime.now(),
      analysisExpected: _mode.usesObstacleDetection,
      aiReady: _visionPipeline.isYoloReady,
      aiFailed: _visionPipeline.aiLoadFailed,
      lastFrameAt: _visionPipeline.lastFrameAt,
      lastAnalysisAt: _visionPipeline.lastAnalysisAt,
    );
    if (report != null) unawaited(_announceVisionReport(report));
  }

  /// Görüntü durduğunda: eski kutular silinir, kullanıcıya söylenir ve
  /// kamera / model yeniden başlatılır.
  Future<void> _announceVisionReport(VisionReport report) async {
    final recovered = report.kind == VisionReportKind.recovered;
    if (!recovered) {
      _detections = const <DetectionResult>[];
      _depthSummary = null;
      _activeAlert = null;
    }
    if (!_isListening) _statusBanner = report.message;
    if (report.kind != VisionReportKind.retry) {
      log.warning(_tag, 'Görüntü nöbetçisi: ${report.fault.name} (${report.kind.name})');
      unawaited(recovered ? _haptics.triggerModeSwitch() : _haptics.triggerError());
      if (!recovered) unawaited(_recoverVision(report.fault));
    }
    // Sessiz modda titreşim ve ekran yazısı yeter; susturma ayarı bozulmaz.
    if (_isMuted) return;
    // İlaç alarmı çalarken anlaşılmaz; alarm susunca söylenir.
    if (_medicationRinging) {
      if (!recovered) _visionWatchdog.postpone();
      return;
    }
    final spoken = await _audioCoordinator.speak(
      report.message,
      priority: recovered
          ? AudioPriority.userInteraction
          : AudioPriority.criticalObstacle,
    );
    if (!spoken && !recovered) _visionWatchdog.postpone();
  }

  /// Kamera kapalı/örtülü uyarısı (#7) ve sesli onaylı düşük ışık fener önerisi (#3).
  void _checkCameraHealthAndLighting(DepthZoneSummary depth, DateTime now) {
    if (_isDropBeaconActive || _isListening) return;
    final prompt = _cameraHealth.evaluate(
      depth,
      now,
      torchOn: _isTorchOn,
      speechBusy: _audioCoordinator.isSpeechBusy,
    );
    if (prompt == null) return;
    if (prompt.issue == CameraHealthIssue.darkEnvironment) {
      // Kullanıcı "feneri aç" der veya üç kez dokunursa onay sayılır.
      _awaitingTorchConsentUntil = now.add(const Duration(seconds: 25));
    }
    showStatus(prompt.message);
    unawaited(
      _audioCoordinator.speak(
        prompt.message,
        priority: AudioPriority.normalAnnouncement,
      ),
    );
  }

  /// Dahili ivmeölçerden gelen düşme / yerden alma olayları (#6).
  Future<void> _onDeviceSensorEvent(DeviceSensorEvent event) async {
    if (event.type == DeviceSensorEventType.dropDetected) {
      if (_isDropBeaconActive) return;
      if (mounted) {
        _isDropBeaconActive = true;
        _statusBanner =
            'TELEFON DÜŞTÜ! Bulmak için sesi takip et (Durdurmak için dokun)';
      }
      unawaited(_haptics.triggerCriticalObstacle());
      await _audioCoordinator.speak(
        'Telefon düştü! Beni bulmak için sesi takip et. Durdurmak için ekrana dokun veya beni eline al.',
        priority: AudioPriority.userInteraction,
      );
      // Bulucu sinyal cümle bitince başlar; üst üste binerse ikisi de anlaşılmaz.
      final giveUpAt = DateTime.now().add(const Duration(seconds: 12));
      while (mounted &&
          _isDropBeaconActive &&
          _audioCoordinator.isSpeechBusy &&
          DateTime.now().isBefore(giveUpAt)) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      if (mounted && _isDropBeaconActive) {
        await _spatialAudio.startDropBeacon();
      }
    } else if (event.type == DeviceSensorEventType.pickedUp) {
      await _stopDropBeacon(announce: true);
    }
  }

  Future<void> _stopDropBeacon({bool announce = true}) async {
    if (!_isDropBeaconActive) return;
    await _spatialAudio.stopDropBeacon();
    await _deviceSensors.acknowledgePickup();
    if (mounted) {
      _isDropBeaconActive = false;
      _statusBanner = 'Telefon alındı, bulucu ses durduruldu.';
    }
    if (announce) {
      await _audioCoordinator.speak(
        'Telefon alındı, bulucu ses durduruldu.',
        priority: AudioPriority.userInteraction,
      );
    }
  }

  void _onSensorReading(SensorReading reading) {
    // Kamera nesne göremese bile (cam kapı / ayna / karanlık) ultrasonik < 120 cm
    // geldiği anda derhal şeffaf engel güvenlik değerlendirmesini tetikle.
    if (!_mode.usesObstacleDetection) return;
    final alert = _decisionEngine.evaluate(
      detections: _detections,
      sensorReading: reading,
      depthSummary: _depthSummary,
      speechChannelBusy: _audioCoordinator.isSpeechBusy,
      criticalSpeechChannelBusy: _audioCoordinator.isCriticalSpeechBusy,
      isNewFrame: false, // kutular son kamera karesinden, yalnızca mesafe yeni
    );
    if (alert == null) return;
    if (!alert.isTransparentObstacleWarning) {
      // Kameranın gördüğü engeli bir sonraki kare söyler; burada konuşulmayan
      // uyarının tekrar hakkı ve bekleme süresi yakılmasın.
      _decisionEngine.rollbackSpoken(alert);
      return;
    }
    if (mounted) {
      _activeAlert = alert;
      if (alert.spokenMessage != null) {
        _statusBanner = alert.spokenMessage!;
      }
    }
    _dispatchAlertFeedback(alert);
  }

  Future<void> _dispatchAlertFeedback(ObstacleAlert alert) async {
    if (_isMuted) {
      // Sessiz modda acil engel titreşimle bildirilir. Konuşmayla aynı kural
      // geçerli: aynı yerde duran engel en fazla üç kez titreşir.
      if (alert.shouldVibrate && alert.shouldSpeak) {
        unawaited(_haptics.triggerCriticalObstacle());
      }
      return;
    }
    if (alert.shouldVibrate) {
      unawaited(_haptics.triggerCriticalObstacle());
    }
    // Yakın engel ilaç alarmından önce gelir; alarm 1 dakika sonra yine çalar.
    if (_medicationRinging &&
        alert.urgency == AlertUrgency.critical &&
        alert.shouldSpeak) {
      await _medicationAlarm.defer();
    }
    // Kesin Tek Ses Hakemi: Konuşma ve 3B sonar asla aynı anda çakışmaz.
    // Eğer konuşma meşguliyetten elendiyse cooldown'ı geri al ki kanal açılınca hemen konuşsun.
    final spoke = await _audioCoordinator.handleObstacleAlert(alert);
    if (alert.shouldSpeak && !spoke) {
      _decisionEngine.rollbackSpoken(alert);
    }
  }
}
