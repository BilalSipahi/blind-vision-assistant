import 'package:material_ui/material_ui.dart';

import 'ui/blind_vision_home.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const BlindVisionApp());
}

/// BlindVision — Görme Engelliler İçin 3B Mekansal Ses, YOLOv8n, ML Kit OCR,
/// ESP32 (USB + Bluetooth SPP) ve Google Maps Destekli Çevre Asistanı.
class BlindVisionApp extends StatelessWidget {
  const BlindVisionApp({
    super.key,
    this.autoStartPlatformServices = true,
  });

  final bool autoStartPlatformServices;

  @override
  Widget build(BuildContext context) {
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
