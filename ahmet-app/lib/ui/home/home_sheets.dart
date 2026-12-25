part of '../blind_vision_home.dart';

/// Açılan sayfalar.
extension _HomeSheets on _BlindVisionHomeState {
  Future<void> _openStudyPanel() async {
    if (widget.autoStartPlatformServices) {
      await _voiceAssistant.refreshOnDeviceSpeech();
    }
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.black,
      builder: (_) => StudySheet(
        checks: <String, bool>{
          'Konuşma telefonun içinde tanınıyor':
              _voiceAssistant.onDeviceSpeech == OnDeviceSpeech.ready,
          'Kulaklık bağlı': _spatialAudio.isHeadphoneConnected,
        },
      ),
    );
  }

  void _openMarketSheet(Widget Function(Future<void> Function(String) onSpeak) build) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.black,
      builder: (_) => build((text) async {
        if (!widget.autoStartPlatformServices) return;
        await _audioCoordinator.speak(text, priority: AudioPriority.userInteraction);
      }),
    );
  }

  void _openMapSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.black,
      builder: (_) => MapNavigationSheet(
        locationService: _locationService,
        enableMapTiles: widget.autoStartPlatformServices,
        onSpeak: (text) async {
          await _audioCoordinator.speak(
            text,
            priority: AudioPriority.userInteraction,
          );
        },
        onRequestVoiceDestination: _startPushToTalk,
      ),
    );
  }

  void _openHardwareSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.black,
      builder: (_) => HardwareSettingsSheet(
        sensorManager: _sensorManager,
        spatialAudio: _spatialAudio,
        volumeTriggerEnabled: _volumeTriggerEnabled,
        onBeforeTestCue: _audioCoordinator.silenceAll,
        onVolumeTriggerChanged: (enabled) {
          _volumeTriggerEnabled = enabled;
          _volumeKeys.keyService.setVolumeKeyTriggerEnabled(enabled);
        },
      ),
    );
  }
}
