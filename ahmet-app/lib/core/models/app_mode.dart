import 'package:material_ui/material_ui.dart';

/// Uygulamanın 5 ana modu. Tek dokunma, kaydırma, alt sekmeler veya sesli komutla
/// geçilir; sıra (0–4) kaydırma döngüsünü ve titreşim darbe sayısını belirler.
///
/// Eski modlardan eşleme: Nesne + Detaylı Tarif → [freeWalk],
/// Para → [money], Metin/İlaç → [market], yeni → [lostItem].
enum AppMode {
  /// 0 — Engel uyarıları; çift dokunma = detaylı çevre tarifi.
  freeWalk(
    title: 'Serbest Yürüyüş',
    shortLabel: 'Yürüyüş',
    spokenAnnouncement:
        'Serbest yürüyüş modu. Engelleri bildiriyorum. Çevre tarifi için iki kez dokun.',
    icon: Icons.directions_walk_rounded,
    accentColor: Color(0xFF00E5FF),
  ),

  /// 1 — Eşya bulma: internetsiz 80 çeşit, yerel sunucuyla her eşya.
  lostItem(
    title: 'Kayıp Eşya',
    shortLabel: 'Eşya',
    spokenAnnouncement:
        'Kayıp eşya modu. Çanta, telefon, kumanda gibi ev eşyalarını arayabilirim. Ne aradığını söylemek için uzun bas.',
    icon: Icons.manage_search_rounded,
    accentColor: Color(0xFFFFAB40),
  ),

  /// 2 — Türk lirası banknot ve madeni para, sayma, fiş toplamı.
  money(
    title: 'Para ve Ödeme',
    shortLabel: 'Para',
    spokenAnnouncement:
        'Para ve ödeme modu. Banknot veya madeni parayı kameraya göster. '
        'Tek tek toplamak için saymaya başla de.',
    icon: Icons.payments_rounded,
    accentColor: Color(0xFF00E676),
  ),

  /// 3 — Ürün tanıma, son kullanma tarihi, alerjen, fiyat, sepet ve liste.
  market(
    title: 'Market',
    shortLabel: 'Market',
    spokenAnnouncement:
        'Market modu. Ürünün barkodunu kameraya tut. Sonra adını, tarihini, içindekileri veya fiyatını sor. '
        'Bu modda engel ve trafik ışığı uyarısı yok.',
    icon: Icons.shopping_cart_rounded,
    accentColor: Color(0xFFFFD600),
  ),

  /// 4 — Sabah, öğle ve akşam ilaçları; içilmezse sesli alarm.
  reminder(
    title: 'Hatırlatıcı',
    shortLabel: 'İlaç',
    spokenAnnouncement:
        'Hatırlatıcı modu. İlacını eklemek için uzun bas ve söyle. Örneğin: sabah 8 ile 10 arası aspirin. İlaçlarını dinlemek veya değiştirmek için ilaçlarımı listele de.',
    icon: Icons.medication_rounded,
    accentColor: Color(0xFFEA80FC),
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

  /// Kamera akışında YOLO nesne/engel taraması gerekiyor mu?
  bool get usesObstacleDetection =>
      this == AppMode.freeWalk || this == AppMode.lostItem;

  AppMode get next => AppMode.values[(index + 1) % AppMode.values.length];

  AppMode get previous => AppMode
      .values[(index - 1 + AppMode.values.length) % AppMode.values.length];
}
