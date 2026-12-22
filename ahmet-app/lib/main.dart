import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:material_ui/material_ui.dart';

import 'app/service_providers.dart';
import 'services/logging/app_logger.dart';
import 'ui/blind_vision_home.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await AppLogger.initializeFileLogging();

  // Yakalanmamış hiçbir hata sessiz kalmasın: hepsi kayda düşer.
  FlutterError.onError = (details) {
    log.error('Flutter', 'Yakalanmamış arayüz hatası', details.exception, details.stack);
    FlutterError.presentError(details);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    log.error('Uygulama', 'Yakalanmamış eşzamansız hata', error, stack);
    return true;
  };

  log.info('Uygulama', 'BlindVision başlatıldı');
  runApp(const BlindVisionApp());
}

/// BlindVision — Görme Engelliler İçin 3B Mekansal Ses, YOLOv8n, ML Kit OCR,
/// ESP32 (USB + Bluetooth SPP) ve Google Maps Destekli Çevre Asistanı.
///
/// Riverpod kapsamı ([ProviderScope]) uygulamanın kökündedir; tüm servisler
/// buradan gelir ve uygulama kapanınca burada kapatılır.
class BlindVisionApp extends StatelessWidget {
  const BlindVisionApp({
    super.key,
    this.autoStartPlatformServices = true,
    this.overrides = const <Override>[],
  });

  final bool autoStartPlatformServices;

  /// Testlerde servisleri sahteleriyle değiştirmek için.
  final List<Override> overrides;

  @override
  Widget build(BuildContext context) {
    return ProviderScope(
      overrides: <Override>[
        platformServicesEnabledProvider.overrideWithValue(autoStartPlatformServices),
        ...overrides,
      ],
      child: _buildMaterialApp(),
    );
  }

  Widget _buildMaterialApp() {
    return MaterialApp(
      title: 'BlindVision',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: Colors.black,
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF00E5FF),
          onPrimary: Colors.black,
          secondary: Color(0xFFFFD600),
          surface: Color(0xFF0E1116),
        ),
        useMaterial3: true,
      ),
      home: BlindVisionHome(
        autoStartPlatformServices: autoStartPlatformServices,
      ),
    );
  }
}
