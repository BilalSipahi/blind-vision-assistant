/// Öncelik Kuyruğu (Priority Queue) tehlike seviyeleri.
/// Bilişsel yükü düşürmek için sadece kritik/yüksek tehlikeler konuşur,
/// orta mesafe engeller yalnızca 3B mekansal sonar ile bildirilir.
enum AlertUrgency {
  /// < 100 cm: Acil çarpışma riski (anında titreşim + tiz hızlı 3B sonar + öncelikli TTS).
  critical(3),

  /// 100 - 200 cm: Yakın engel (3B sonar + cooldown'lu kısa Türkçe TTS).
  high(2),

  /// 200 - 350 cm: Orta mesafe farkındalığı (yalnızca hafif 3B sonar, konuşma yok).
  medium(1),

  /// > 350 cm: Güvenli mesafe (sessiz).
  low(0);

  const AlertUrgency(this.weight);
  final int weight;
}

/// Karar Motoru'nun ürettiği, 3B Ses + Haptik + TTS katmanlarına giden birleşik uyarı.
class ObstacleAlert {
  const ObstacleAlert({
    required this.objectLabel,
    required this.distanceCm,
    required this.azimuth,
    required this.directionText,
    required this.urgency,
    required this.shouldSpeak,
    required this.shouldVibrate,
    required this.shouldPlaySonar,
    required this.isUltrasonicFused,
    required this.isTransparentObstacleWarning,
    this.spokenMessage,
  });

  /// Türkçe nesne adı (örn: "sandalye", "insan", "şeffaf veya yakın engel").
  final String objectLabel;

  /// Hesaplanmış veya JSN-SR04T ile kalibre edilmiş mesafe (cm).
  final int distanceCm;

  /// 3B Mekansal Ses yatay açısı [-1.0 sol, 0.0 orta, +1.0 sağ].
  final double azimuth;

  /// "Solunda", "Önünde", "Sağında".
  final String directionText;

  /// Öncelik kuyruğu seviyesi.
  final AlertUrgency urgency;

  /// TTS ile seslendirilmeli mi? (Orta mesafede false → bilişsel yük koruması).
  final bool shouldSpeak;

  /// Telefon titreşim motoru tetiklenmeli mi?
  final bool shouldVibrate;

  /// 3B mekansal sonar bip sesi çalınmalı mı?
  final bool shouldPlaySonar;

  /// Mesafe ESP32 JSN-SR04T sensör verisiyle mi kalibre edildi?
  final bool isUltrasonicFused;

  /// Kamera göremediği halde JSN-SR04T yakın engel yakaladı mı (cam kapı / ayna)?
  final bool isTransparentObstacleWarning;

  /// Seslendirilecek kısa Türkçe uyarı (shouldSpeak true ise dolu).
  final String? spokenMessage;

  double get distanceMeters => distanceCm / 100.0;
}
