/// OCR (ML Kit Text Recognition) çıktılarındaki gürültüyü temizler ve
/// ilaç kutusu / ambalaj üzerindeki Son Kullanma Tarihi (SKT/TETT/EXP) bilgisini yakalar.
class TextCleaner {
  static final RegExp _nonAllowedChars =
      RegExp(r'[^a-zA-Z0-9çğıöşüÇĞİÖŞÜ\s\-\./:]');
  static final RegExp _multiWhitespace = RegExp(r'\s+');
  static final RegExp _digitsOnly = RegExp(r'^\d+$');

  /// SKT / TETT / EXP etiketiyle birlikte yazılmış tarihleri öncelikli yakalar.
  static final RegExp _labeledExpiryRegex = RegExp(
    r'(?:S\.?\s*K\.?\s*T\.?|T\.?\s*E\.?\s*T\.?\s*T\.?|EXP(?:IRY)?|SON\s*KULLANMA(?:\s*TAR[İI]H[İI])?)\s*[:\-]?\s*(\d{1,2}[\./\-]\d{1,2}[\./\-]\d{2,4}|\d{1,2}[\./\-]\d{2,4})',
    caseSensitive: false,
  );

  /// Etiketsiz ham tarih kalıpları (örn: 15.08.2027, 05/2028, 12-26).
  ///
  /// Noktalı kısa biçim ("12.50") bilerek alınmaz: market etiketinde bu bir
  /// fiyattır, son kullanma tarihi diye okunursa kullanıcıyı yanıltır.
  static final RegExp _genericDateRegex = RegExp(
    r'(?<![\d\.,/\-])(\d{2}[\./\-]\d{2}[\./\-](?:20)?\d{2}|(?:0[1-9]|1[0-2])(?:[\./\-]20\d{2}|[/\-]\d{2}))(?![\d/\-])',
  );

  /// Tek harfli parazitleri ve anlamsız sembolleri temizler.
  /// Anlamlı en az 2 karakterli metin yoksa null döner.
  static String? cleanAndValidate(String rawText) {
    final normalized = rawText
        .replaceAll(_nonAllowedChars, ' ')
        .replaceAll(_multiWhitespace, ' ')
        .trim();

    if (normalized.isEmpty) return null;

    final words = normalized.split(' ').where((word) {
      final cleanWord = word.replaceAll(RegExp(r'[\.\-/:]'), '');
      if (cleanWord.length < 2) return false;
      if (_digitsOnly.hasMatch(cleanWord) && cleanWord.length < 2) return false;
      return true;
    }).toList();

    if (words.isEmpty) return null;
    final result = words.join(' ').trim();
    return result.length >= 2 ? result : null;
  }

  /// İlaç kutusu veya ürün ambalajı metninden son kullanma tarihini ayıklar.
  static String? extractExpirationDate(String rawText) =>
      _findExpiration(rawText)?.text;

  /// Son kullanma tarihinin söylenecek cümlesi (tarih yoksa `null`).
  ///
  /// "SKT/EXP" gibi bir etiket yoksa tarihin üretim tarihi olabileceği
  /// saklanmaz; tarih geçmişse açıkça uyarılır.
  static String? describeExpiration(String rawText, {DateTime? now}) {
    final found = _findExpiration(rawText);
    if (found == null) return null;
    final sentence = found.labeled
        ? 'Son kullanma tarihi ${found.text}.'
        : 'Üzerinde ${found.text} tarihi yazıyor, son kullanma tarihi olabilir.';
    final lastDay = lastValidDay(found.text);
    final today = now ?? DateTime.now();
    final expired = lastDay != null &&
        lastDay.isBefore(DateTime(today.year, today.month, today.day));
    return expired ? '$sentence Dikkat, bu tarih geçmiş.' : sentence;
  }

  /// Tarihin son geçerli günü: "15.08.2027" → o gün, "08/2027" → ayın son günü.
  /// Anlamsızsa (ör. 45.13.2027) `null`.
  static DateTime? lastValidDay(String date) {
    final parts = date.split(RegExp(r'[\./\-]')).map(int.tryParse).toList();
    if (parts.contains(null) || parts.length < 2 || parts.length > 3) return null;
    final rawYear = parts.last!;
    final year = rawYear < 100 ? 2000 + rawYear : rawYear;
    final month = parts[parts.length - 2]!;
    if (month < 1 || month > 12) return null;
    if (parts.length == 2) return DateTime(year, month + 1, 0);
    final day = parts.first!;
    final result = DateTime(year, month, day);
    return day >= 1 && result.month == month ? result : null;
  }

  static ({String text, bool labeled})? _findExpiration(String rawText) {
    final labeled = _labeledExpiryRegex.firstMatch(rawText)?.group(1)?.trim();
    if (labeled != null) return (text: labeled, labeled: true);

    // Üretim tarihi ile son kullanma tarihi yan yana yazılır ve OCR satır
    // sırasını karıştırabilir: sırayla değil, takvimde en ileri olan seçilir.
    String? best;
    DateTime? bestDay;
    for (final match in _genericDateRegex.allMatches(rawText)) {
      final text = match.group(1)!.trim();
      final day = lastValidDay(text);
      if (day == null) continue;
      if (bestDay == null || day.isAfter(bestDay)) {
        best = text;
        bestDay = day;
      }
    }
    return best == null ? null : (text: best, labeled: false);
  }
}
