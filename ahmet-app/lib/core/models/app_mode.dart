/// Uygulamanın ekrana kısa dokunmayla geçiş yapılan ana algılama modları.
enum AppMode {
  objectDetection(
    title: 'Nesne ve Engel Tespiti',
    spokenAnnouncement: 'Nesne ve engel tespiti modu devrede.',
  ),
  textReading(
    title: 'Metin ve İlaç Okuma',
    spokenAnnouncement: 'Metin ve ilaç okuma modu devrede.',
  ),
  currencyRecognition(
    title: 'TL Para Tanıma',
    spokenAnnouncement: 'Türk lirası para tanıma modu devrede.',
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
        return AppMode.textReading;
      case AppMode.textReading:
        return AppMode.currencyRecognition;
      case AppMode.currencyRecognition:
        return AppMode.objectDetection;
    }
  }
}
