import 'detection_result.dart';

/// MiDaS v2.1 Small (256x256) monoküler derinlik ağı + geometrik basamak
/// analizöründen gelen Sol / Orta / Sağ yakınlık özeti.
///
/// YOLO'nun tanıyamadığı her türlü katı nesneyi (masa kenarı, duvar, raf,
/// tırabzan, direk) ve merdiven iniş/çıkış basamaklarını sınıftan bağımsız
/// (class-agnostic) olarak yakalar.
class DepthZoneSummary {
  const DepthZoneSummary({
    required this.leftProximity,
    required this.centerProximity,
    required this.rightProximity,
    required this.hasCloseLeft,
    required this.hasCloseCenter,
    required this.hasCloseRight,
    this.openDirection = 'center',
    this.avgLuma = 128.0,
    this.lumaStd = 32.0,
    this.stairConfidence = 0.0,
    this.crosswalkConfidence = 0.0,
    this.unknownObstacles = const <DetectionResult>[],
    this.isAvailable = true,
  });

  /// Derinlik motoru sonuç vermediğinde (henüz yüklenmedi, hata aldı veya
  /// kaynak JPEG) kullanılır. Yön bilgisi `'unknown'`dır: "ön taraf açık"
  /// iddiası yalnızca gerçek ölçümden çıkabilir.
  static const DepthZoneSummary unavailable = DepthZoneSummary(
    leftProximity: 0,
    centerProximity: 0,
    rightProximity: 0,
    hasCloseLeft: false,
    hasCloseCenter: false,
    hasCloseRight: false,
    openDirection: 'unknown',
    isAvailable: false,
  );

  /// Bu özet gerçek bir derinlik ölçümünden mi geliyor?
  final bool isAvailable;

  /// Sol bölge (%0–%33) göreceli yakınlık [0.0 uzak .. 1.0 çok yakın].
  final double leftProximity;

  /// Merkez bölge (%33–%66) göreceli yakınlık [0.0 uzak .. 1.0 çok yakın].
  final double centerProximity;

  /// Sağ bölge (%66–%100) göreceli yakınlık [0.0 uzak .. 1.0 çok yakın].
  final double rightProximity;

  /// Ham MiDaS büyüklüğü + kontrast eşiklerini aşan gerçek yakın engel bayrakları.
  final bool hasCloseLeft;
  final bool hasCloseCenter;
  final bool hasCloseRight;

  /// Serbest Yol Rehberi: en açık geçiş yönü (`'left'`, `'center'`, `'right'`,
  /// `'none'`; ölçüm yoksa `'unknown'`).
  final String openDirection;

  /// Kamera karesi ortalama parlaklığı [0..255] (karanlık ortam & kapalı lens tespiti).
  final double avgLuma;

  /// Kamera karesi parlaklık standart sapması (doku/kontrast; lens örtülünce ~0 olur).
  final double lumaStd;

  /// Yatay paralel basamak kenarları + derinlik gradyanına dayalı merdiven güveni [0.0, 1.0].
  final double stairConfidence;

  /// Dış mekan zemin paralel beyaz şerit yaya geçidi güveni [0.0, 1.0].
  final double crosswalkConfidence;

  /// YOLO tanımasa bile derinlik haritasında öne çıkan bilinmeyen nesne kutuları.
  final List<DetectionResult> unknownObstacles;

  /// Kamera merceği el/kıyafet/çanta ile tamamen kapanmış gibi mi?
  bool get isLensLikelyBlocked => avgLuma < 12.0 && lumaStd < 5.0;

  /// Ortam fener gerektirecek kadar karanlık mı (lens kapalı değilken)?
  bool get isDarkEnvironment => avgLuma >= 12.0 && avgLuma < 42.0;

  /// Ön kapalıysa yürümeye açık yan koridoru kısa Türkçe ipucu olarak döndürür.
  String? get sideClearanceHint {
    if (openDirection == 'right') return 'Sağ taraf açık.';
    if (openDirection == 'left') return 'Sol taraf açık.';
    return null;
  }

  factory DepthZoneSummary.fromMap(Map<dynamic, dynamic>? map) {
    if (map == null || map.isEmpty) return unavailable;

    final rawBoxes = map['unknownObstacles'];
    final obstacles = <DetectionResult>[];
    if (rawBoxes is List) {
      for (final item in rawBoxes) {
        if (item is! Map) continue;
        final left = (item['left'] as num?)?.toDouble();
        final top = (item['top'] as num?)?.toDouble();
        final right = (item['right'] as num?)?.toDouble();
        final bottom = (item['bottom'] as num?)?.toDouble();
        final prox = (item['proximity'] as num?)?.toDouble() ?? 0.75;
        if (left == null || top == null || right == null || bottom == null) {
          continue;
        }
        obstacles.add(
          DetectionResult(
            label: 'tanımlanamayan nesne',
            confidence: prox.clamp(0.0, 1.0),
            left: left.clamp(0.0, 1.0),
            top: top.clamp(0.0, 1.0),
            right: right.clamp(0.0, 1.0),
            bottom: bottom.clamp(0.0, 1.0),
            depthProximity: prox.clamp(0.0, 1.0),
            isUnknownObstacle: true,
          ),
        );
      }
    }

    return DepthZoneSummary(
      leftProximity: ((map['leftProximity'] as num?)?.toDouble() ?? 0.0).clamp(0.0, 1.0),
      centerProximity: ((map['centerProximity'] as num?)?.toDouble() ?? 0.0).clamp(0.0, 1.0),
      rightProximity: ((map['rightProximity'] as num?)?.toDouble() ?? 0.0).clamp(0.0, 1.0),
      hasCloseLeft: map['hasCloseLeft'] == true,
      hasCloseCenter: map['hasCloseCenter'] == true,
      hasCloseRight: map['hasCloseRight'] == true,
      openDirection: map['openDirection']?.toString() ?? 'unknown',
      avgLuma: ((map['avgLuma'] as num?)?.toDouble() ?? 128.0).clamp(0.0, 255.0),
      lumaStd: ((map['lumaStd'] as num?)?.toDouble() ?? 32.0).clamp(0.0, 128.0),
      stairConfidence: ((map['stairConfidence'] as num?)?.toDouble() ?? 0.0).clamp(0.0, 1.0),
      crosswalkConfidence:
          ((map['crosswalkConfidence'] as num?)?.toDouble() ?? 0.0).clamp(0.0, 1.0),
      unknownObstacles: obstacles,
    );
  }
}
