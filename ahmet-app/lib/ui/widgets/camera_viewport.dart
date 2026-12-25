import 'package:camera/camera.dart';
import 'package:flutter/semantics.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/app_mode.dart';
import '../../core/models/detection_result.dart';
import '../../features/home/eyes_free_actions.dart';
import '../../features/home/home_ui_state.dart';
import '../../services/audio/spatial_audio_service.dart';
import 'azimuth_radar_bar.dart';
import 'detection_overlay_painter.dart';

/// Orta alan: canlı kamera + kutu çizimi, telemetri kartı, yön radarı ve
/// ekrana bakmadan kullanılan hareketler (dokunma, uzun basma, kaydırma).
class CameraViewport extends StatelessWidget {
  const CameraViewport({
    super.key,
    required this.mode,
    required this.ui,
    required this.cameraController,
    required this.spatialAudio,
    required this.onTap,
    required this.onLongPress,
    required this.onHorizontalSwipe,
    required this.onVerticalSwipe,
    required this.onModeSummary,
    this.accessibilityActions = const <EyesFreeAction, VoidCallback>{},
  });

  final AppMode mode;
  final HomeUiState ui;
  final CameraController? cameraController;
  final SpatialAudioService spatialAudio;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final GestureDragEndCallback onHorizontalSwipe;
  final GestureDragEndCallback onVerticalSwipe;

  /// Ekran okuyucu açıkken "iki kez dokun" doğrudan bunu çağırır (dokunma
  /// sayacı ekran okuyucuda çalışmaz).
  final VoidCallback onModeSummary;

  /// Ekran okuyucunun "Eylemler" menüsü (mod değiştirme vb.).
  final Map<EyesFreeAction, VoidCallback> accessibilityActions;

  @override
  Widget build(BuildContext context) {
    final accent = mode.accentColor;
    final isCritical = ui.isCritical;
    final cameraController = this.cameraController;
    final screenReader = MediaQuery.accessibleNavigationOf(context);
    return Semantics(
      container: true,
      label: 'BlindVision kamera alanı. Aktif mod: ${mode.title}.',
      hint: screenReader
          ? 'İki kez dokun: mod özeti. İki kez dokunup basılı tut: sesli komut. '
                'Mod değiştirmek, konum, sustur ve fener için eylemler menüsünü kullan.'
          : 'Mod değiştirmek için bir kez dokun veya yana kaydır, '
                'mod özeti için iki kez dokun, fener için üç kez dokun, '
                'sesli komut için uzun bas, '
                '${accessibilityActions.containsKey(EyesFreeAction.nextSubFunction) ? 'alt işlev için yukarı veya aşağı kaydır.' : 'konum için yukarı, susturmak için aşağı kaydır.'}',
      onTap: onModeSummary,
      onLongPress: onLongPress,
      customSemanticsActions: <CustomSemanticsAction, VoidCallback>{
        for (final entry in accessibilityActions.entries)
          entry.key.semanticsAction: entry.value,
      },
      child: GestureDetector(
        key: const Key('eyes_free_surface'),
        // Ekran okuyucu eylemleri yukarıdaki Semantics'ten gelir; burada
        // tekrar eklenirse tek dokunuş iki kez işlenir.
        excludeFromSemantics: true,
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        onLongPress: onLongPress,
        onHorizontalDragEnd: onHorizontalSwipe,
        onVerticalDragEnd: onVerticalSwipe,
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            if (cameraController != null &&
                cameraController.value.isInitialized)
              _buildAlignedCameraAndOverlay(context, cameraController)
            else
              Container(
                color: Colors.black,
                alignment: Alignment.center,
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    Icon(
                      ui.isListening ? Icons.mic_rounded : mode.icon,
                      color: ui.isListening ? const Color(0xFFFF1744) : accent,
                      size: 68,
                    ),
                    const SizedBox(height: 14),
                    Text(
                      ui.cameraError ?? 'BlindVision Hazır • ${mode.title}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),

            // Bilal Compose Sol Üst Telemetri Kartı (FPS • Tespit Sayısı • 3B Kulaklık) + Yön Radarı
            Positioned(
              top: 10,
              left: 10,
              right: 10,
              child: IgnorePointer(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    StreamBuilder<AudioOutputMode>(
                      stream: spatialAudio.outputModeStream,
                      initialData: spatialAudio.outputMode,
                      builder: (context, audioSnap) {
                        final headphones =
                            audioSnap.data == AudioOutputMode.headphones3D;
                        return Container(
                          key: const Key('telemetry_hud_card'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.74),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: accent.withValues(alpha: 0.7),
                              width: 1.2,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Icon(
                                headphones
                                    ? Icons.headphones_rounded
                                    : Icons.volume_up_rounded,
                                color: headphones
                                    ? const Color(0xFF00E676)
                                    : accent,
                                size: 16,
                              ),
                              const SizedBox(width: 6),
                              // Dar ekranda veya büyük yazıda alt satıra geçer.
                              Flexible(
                                child: Text(
                                  '${ui.fps.toStringAsFixed(0)} FPS • Tespit: ${ui.detections.length} • ${headphones ? '3B Kulaklık' : 'Hoparlör'}',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                    if (ui.activeAlert != null && mode.usesObstacleDetection)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: AzimuthRadarBar(alert: ui.activeAlert!),
                      ),
                  ],
                ),
              ),
            ),

            if (isCritical)
              IgnorePointer(
                child: Container(
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: const Color(0xFFFF1744),
                      width: 6,
                    ),
                  ),
                ),
              ),

            if (ui.isListening)
              IgnorePointer(
                child: Container(
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: const Color(0xFFFFD600),
                      width: 6,
                    ),
                  ),
                  alignment: Alignment.center,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 22,
                      vertical: 14,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.88),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: const Color(0xFFFFD600),
                        width: 2,
                      ),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(
                          Icons.mic_rounded,
                          color: Color(0xFFFF1744),
                          size: 32,
                        ),
                        SizedBox(width: 10),
                        Text(
                          'DİNLENİYOR...',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 19,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Kamera önizlemesini ve YOLO sınırlayıcı kutularını **birebir aynı yerel
  /// piksel oranında** (sıfır yamulma, sıfır kayma) tam ekrana oturtur.
  Widget _buildAlignedCameraAndOverlay(
    BuildContext context,
    CameraController controller,
  ) {
    final rawPreview = controller.value.previewSize;
    // Android dikey modda sensör boyutu yatay (genişlik > yükseklik) gelir;
    // dikey önizleme için en/boy yer değiştirerek birebir doğal oran korunur.
    final double previewW;
    final double previewH;
    if (rawPreview != null && rawPreview.width > 0 && rawPreview.height > 0) {
      final isPortrait =
          MediaQuery.of(context).orientation == Orientation.portrait;
      previewW = isPortrait ? rawPreview.height : rawPreview.width;
      previewH = isPortrait ? rawPreview.width : rawPreview.height;
    } else {
      previewW = 720;
      previewH = 1280;
    }

    return ClipRect(
      child: FittedBox(
        fit: BoxFit.cover,
        alignment: Alignment.center,
        child: SizedBox(
          width: previewW,
          height: previewH,
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              CameraPreview(controller),
              if (mode.usesObstacleDetection || mode == AppMode.money)
                CustomPaint(
                  painter: DetectionOverlayPainter(
                    detections: ui.detections,
                    unknownObstacles: mode == AppMode.money
                        ? const <DetectionResult>[]
                        : (ui.depthSummary?.unknownObstacles ??
                              const <DetectionResult>[]),
                    activeAlert: mode == AppMode.money ? null : ui.activeAlert,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
