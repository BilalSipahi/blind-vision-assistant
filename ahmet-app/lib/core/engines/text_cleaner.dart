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
  static final RegExp _genericDateRegex = RegExp(
    r'\b(\d{2}[\./\-]\d{2}[\./\-](?:20)?\d{2}|(?:0[1-9]|1[0-2])[\./\-](?:20)?\d{2})\b',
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
  static String? extractExpirationDate(String rawText) {
    final labeled = _labeledExpiryRegex.firstMatch(rawText);
    if (labeled != null && labeled.group(1) != null) {
      return labeled.group(1)!.trim();
    }

    final matches = _genericDateRegex.allMatches(rawText).toList();
    if (matches.isEmpty) return null;

    // Genellikle üretim tarihi (ÜRT) önce, SKT sonra yazar; birden fazla tarih
    // varsa sonuncusunu (en ileri tarihi) seçmek ilaç kutularında daha doğrudur.
    return matches.last.group(1)?.trim();
  }
}
