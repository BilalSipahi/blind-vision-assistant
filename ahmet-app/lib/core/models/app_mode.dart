import 'package:material_ui/material_ui.dart';

/// Uygulamanın alt mod çubuğu, çift dokunma, kaydırma veya sesli komutla geçiş yapılan modları.
/// Bilal Flutter tasarımının yüksek kontrastlı renk kodlamasıyla hizalıdır.
enum AppMode {
  objectDetection(
    title: 'Nesne ve Engel Tespiti',
    shortLabel: 'Nesne',
    spokenAnnouncement: 'Nesne ve engel tespiti modu devrede.',
    icon: Icons.visibility_rounded,
    accentColor: Color(0xFF00E5FF),
  ),
  detailedDescription(
    title: 'Detaylı Çevre Tarifi',
    shortLabel: 'Detaylı',
    spokenAnnouncement: 'Detaylı çevre tarifi modu devrede.',
    icon: Icons.spatial_audio_off_rounded,
    accentColor: Color(0xFFFFAB40),
  ),
  textReading(
    title: 'Metin ve İlaç Okuma',
    shortLabel: 'Metin',
    spokenAnnouncement: 'Metin ve ilaç okuma modu devrede.',
    icon: Icons.text_fields_rounded,
    accentColor: Color(0xFFFFD600),
  ),
  currencyRecognition(
    title: 'TL Para Tanıma',
    shortLabel: 'Para',
    spokenAnnouncement:
        'Türk lirası madeni para ve banknot tanıma modu devrede. Paraları kameraya göster.',
    icon: Icons.payments_rounded,
    accentColor: Color(0xFF00E676),
  );

  const AppMode({
    required this.title,
    required this.shortLabel,
    required this.spokenAnnouncement,
    required this.icon,
    required this.accentColor,
  });

  final String title;
  final String shortLabel;
  final String spokenAnnouncement;
  final IconData icon;
  final Color accentColor;

  AppMode get next {
    switch (this) {
      case AppMode.objectDetection:
        return AppMode.detailedDescription;
      case AppMode.detailedDescription:
        return AppMode.textReading;
      case AppMode.textReading:
        return AppMode.currencyRecognition;
      case AppMode.currencyRecognition:
        return AppMode.objectDetection;
    }
  }

  AppMode get previous {
    switch (this) {
      case AppMode.objectDetection:
        return AppMode.currencyRecognition;
      case AppMode.detailedDescription:
        return AppMode.objectDetection;
      case AppMode.textReading:
        return AppMode.detailedDescription;
      case AppMode.currencyRecognition:
        return AppMode.textReading;
    }
  }
}
