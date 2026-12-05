/// Türk Lirası banknot tanıma ayrıştırıcısı (5, 10, 20, 50, 100, 200 TL).
///
/// Ekip reposundaki `CurrencyRecognizer.kt` mantığını temel alır ve
/// sahte pozitifleri azaltmak için bağlam + cooldown doğrulaması uygular.
class CurrencyParser {
  CurrencyParser({
    this.cooldown = const Duration(milliseconds: 3500),
  });

  final Duration cooldown;

  static const Set<String> validDenominations = <String>{
    '200',
    '100',
    '50',
    '20',
    '10',
    '5',
  };

  static const List<String> _banknoteContextHints = <String>[
    'TÜRK',
    'TURK',
    'LİRA',
    'LIRA',
    'MERKEZ',
    'BANKASI',
    'BANK',
    'TL',
    '₺',
  ];

  String? _lastSpoken;
  DateTime? _lastSpokenAt;

  /// OCR metninden Türk Lirası kupürünü ayıklar.
  ///
  /// [requireContext] true ise metinde "TÜRK / LİRA / MERKEZ / BANKASI / TL / ₺"
  /// ipuçlarından en az biri aranır (rastgele tabeladaki "50" sayısını para sanmamak için).
  static String? parseFromText(
    String rawText, {
    bool requireContext = true,
  }) {
    if (rawText.trim().isEmpty) return null;

    final upper = rawText.toUpperCase();
    final hasContext = _banknoteContextHints.any(upper.contains);

    if (requireContext && !hasContext) {
      return null;
    }

    // Büyük kupürleri önce kontrol et ("200" içindeki "20"yi yanlış seçmemek için).
    final match = RegExp(r'\b(200|100|50|20|10|5)\b').firstMatch(upper);
    if (match != null) {
      return '${match.group(1)} Türk Lirası';
    }

    // Ayrık token taraması
    for (final token in upper.split(RegExp(r'\s+'))) {
      final digits = token.replaceAll(RegExp(r'[^0-9]'), '');
      if (validDenominations.contains(digits)) {
        return '$digits Türk Lirası';
      }
    }

    return null;
  }

  /// Cooldown kontrolüyle seslendirilecek banknot bilgisini döner.
  String? evaluateWithCooldown(
    String rawText, {
    bool requireContext = true,
    DateTime? now,
  }) {
    final parsed = parseFromText(rawText, requireContext: requireContext);
    if (parsed == null) return null;

    final currentTime = now ?? DateTime.now();
    if (parsed == _lastSpoken &&
        _lastSpokenAt != null &&
        currentTime.difference(_lastSpokenAt!) < cooldown) {
      return null;
    }

    _lastSpoken = parsed;
    _lastSpokenAt = currentTime;
    return parsed;
  }

  void reset() {
    _lastSpoken = null;
    _lastSpokenAt = null;
  }
}
