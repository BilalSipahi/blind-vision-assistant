import 'package:material_ui/material_ui.dart';

enum AppMode {
  objectDetection(
    title: 'Nesne Tespiti Modu',
    shortLabel: 'Nesne',
    spokenAnnouncement: 'Nesne tespiti modu devrede.',
    icon: Icons.visibility_rounded,
    accentColor: Color(0xFF00E5FF),
  ),
  textReading(
    title: 'Metin Okuma Modu',
    shortLabel: 'Metin',
    spokenAnnouncement: 'Metin okuma modu devrede.',
    icon: Icons.text_fields_rounded,
    accentColor: Color(0xFFFFD600),
  ),
  currencyRecognition(
    title: 'Para Tanıma Modu',
    shortLabel: 'Para',
    spokenAnnouncement: 'Para tanıma modu devrede.',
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

  AppMode next() {
    switch (this) {
      case AppMode.objectDetection:
        return AppMode.textReading;
      case AppMode.textReading:
        return AppMode.currencyRecognition;
      case AppMode.currencyRecognition:
        return AppMode.objectDetection;
    }
  }
}

