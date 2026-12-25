import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/service_providers.dart';
import '../../core/models/depth_zone_summary.dart';
import '../../core/models/detection_result.dart';
import '../../core/models/obstacle_alert.dart';

const Object _keep = Object();

/// Ana ekranda görünen her şey: durum kartı, dinleme, sessiz, fener, kutular.
///
/// Değişmez (immutable); her değişiklik [copyWith] ile yeni bir durum üretir.
class HomeUiState {
  const HomeUiState({
    this.statusBanner = 'BlindVision başlatılıyor...',
    this.lastTranscript = '',
    this.isListening = false,
    this.isMuted = false,
    this.isTorchOn = false,
    this.isDropBeaconActive = false,
    this.volumeTriggerEnabled = true,
    this.fps = 0.0,
    this.cameraError,
    this.detections = const <DetectionResult>[],
    this.depthSummary,
    this.activeAlert,
    this.screenReaderText = '',
  });

  static const String readyBanner =
      'Serbest Yürüyüş hazır. Mod için bir kez dokun veya yana kaydır, soru için uzun bas.';

  final String statusBanner;
  final String lastTranscript;
  final bool isListening;
  final bool isMuted;
  final bool isTorchOn;
  final bool isDropBeaconActive;
  final bool volumeTriggerEnabled;
  final double fps;
  final String? cameraError;
  final List<DetectionResult> detections;
  final DepthZoneSummary? depthSummary;
  final ObstacleAlert? activeAlert;

  /// TalkBack açıkken uygulamanın söyleyeceği son cümle (canlı bölge).
  final String screenReaderText;

  /// Kırmızı çerçeve: acil engel veya düşme bulucu sesi.
  bool get isCritical =>
      activeAlert?.urgency == AlertUrgency.critical || isDropBeaconActive;

  /// Durum kartında gösterilen metin (dinlerken söylenen komut).
  String get bannerText => isListening && lastTranscript.isNotEmpty
      ? 'Komut: "$lastTranscript"'
      : statusBanner;

  /// `null` alabilen alanlarda değeri temizlemek için açıkça `null` ver;
  /// alanı hiç vermezsen eski değer korunur.
  HomeUiState copyWith({
    String? statusBanner,
    String? lastTranscript,
    bool? isListening,
    bool? isMuted,
    bool? isTorchOn,
    bool? isDropBeaconActive,
    bool? volumeTriggerEnabled,
    double? fps,
    Object? cameraError = _keep,
    List<DetectionResult>? detections,
    Object? depthSummary = _keep,
    Object? activeAlert = _keep,
    String? screenReaderText,
  }) {
    return HomeUiState(
      statusBanner: statusBanner ?? this.statusBanner,
      lastTranscript: lastTranscript ?? this.lastTranscript,
      isListening: isListening ?? this.isListening,
      isMuted: isMuted ?? this.isMuted,
      isTorchOn: isTorchOn ?? this.isTorchOn,
      isDropBeaconActive: isDropBeaconActive ?? this.isDropBeaconActive,
      volumeTriggerEnabled: volumeTriggerEnabled ?? this.volumeTriggerEnabled,
      fps: fps ?? this.fps,
      cameraError: identical(cameraError, _keep)
          ? this.cameraError
          : cameraError as String?,
      detections: detections ?? this.detections,
      depthSummary: identical(depthSummary, _keep)
          ? this.depthSummary
          : depthSummary as DepthZoneSummary?,
      activeAlert: identical(activeAlert, _keep)
          ? this.activeAlert
          : activeAlert as ObstacleAlert?,
      screenReaderText: screenReaderText ?? this.screenReaderText,
    );
  }
}

/// Ana ekran durumunun sahibi. Tek yazar ana ekrandır (ve onun mod denetleyicileri).
class HomeUiNotifier extends Notifier<HomeUiState> {
  @override
  HomeUiState build() => ref.read(platformServicesEnabledProvider)
      ? const HomeUiState()
      : const HomeUiState(statusBanner: HomeUiState.readyBanner);

  void replace(HomeUiState next) => state = next;
}

final homeUiProvider = NotifierProvider<HomeUiNotifier, HomeUiState>(
  HomeUiNotifier.new,
);
