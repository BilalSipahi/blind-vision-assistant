/// Uygulamanın ekrana iki kez dokunmayla geçiş yapılan ana algılama modları.
enum AppMode {
  objectDetection(
    title: 'Nesne ve Engel Tespiti',
    spokenAnnouncement: 'Nesne ve engel tespiti modu devrede.',
  ),
  detailedDescription(
    title: 'Detaylı Çevre Tarifi',
    spokenAnnouncement: 'Detaylı çevre tarifi modu devrede.',
  ),
  textReading(
    title: 'Metin ve İlaç Okuma',
    spokenAnnouncement: 'Metin ve ilaç okuma modu devrede.',
  ),
  currencyRecognition(
    title: 'TL Para Tanıma',
    spokenAnnouncement:
        'Türk lirası madeni para ve banknot tanıma modu devrede. Paraları kameraya göster.',
  );

  const AppMode({
    required this.title,
    required this.spokenAnnouncement,
  });

  final String title;
  final String spokenAnnouncement;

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
