import '../../../core/models/money.dart';
import '../../../core/text/turkish_text.dart';
import '../../market/domain/packaging_text.dart';

enum ReceiptProblem {
  /// "Toplam" ya da "tutar" yazısı veya yanında okunur bir sayı yok.
  noTotal,

  /// Aynı güçte iki farklı toplam görünüyor.
  ambiguous,
}

class ReceiptReading {
  const ReceiptReading({this.total, this.problem});
  final Money? total;
  final ReceiptProblem? problem;
}

/// Kasa fişinde ya da POS ekranında ödenecek toplamı bulur.
///
/// Yalnızca "toplam" / "tutar" yazan satırdaki, kuruşu da okunan sayı kabul
/// edilir; başka hiçbir sayıdan tahmin yapılmaz.
abstract final class ReceiptTextReader {
  /// Güçlüden zayıfa: fişte birkaçı birden bulunabilir.
  static final List<RegExp> _totals = <RegExp>[
    RegExp(r'\b(genel toplam|toplam tutar|odenecek( tutar)?)\b'),
    RegExp(r'\btoplam\b'),
    RegExp(r'\b(satis tutari|islem tutari|tutari?|satis)\b'),
  ];
  static final RegExp _notTotal = RegExp(
    r'ara toplam|\bkdv|topkdv|matrah|iskonto|indirim|para ustu|\bnakit|kredi|\bpuan|taksit|kazan|\badet|onceki',
  );
  static final RegExp _amount = RegExp(r'(?<![\d.,])(\d{1,3}(?:\.\d{3})+|\d{1,6})\s?[.,]\s?(\d{2})(?!\d|[.,]\d)');
  static const double _minConfidence = 0.5;

  static ReceiptReading parse(PackagingText text) {
    for (final pattern in _totals) {
      final found = <Money>{};
      for (final line in text.lines) {
        final folded = _fold(line.text);
        if (!pattern.hasMatch(folded) || _notTotal.hasMatch(folded)) continue;
        final money = _amountIn(line) ?? _besides(line, text.lines);
        if (money != null) found.add(money);
      }
      if (found.length == 1) return ReceiptReading(total: found.single);
      if (found.length > 1) return const ReceiptReading(problem: ReceiptProblem.ambiguous);
    }
    return const ReceiptReading(problem: ReceiptProblem.noTotal);
  }

  /// Yazı okuyucu, sağa yaslı tutarı çoğu zaman ayrı satır verir.
  static Money? _besides(PackagingLine label, List<PackagingLine> lines) {
    if (label.height <= 0) return null;
    final middle = (label.top + label.bottom) / 2;
    final row = <Money>{
      for (final l in lines)
        if (!identical(l, label) &&
            l.left >= label.left &&
            ((l.top + l.bottom) / 2 - middle).abs() < label.height * 0.6 &&
            !_notTotal.hasMatch(_fold(l.text)))
          ?_amountIn(l),
    };
    return row.length == 1 ? row.single : null;
  }

  static Money? _amountIn(PackagingLine line) {
    if ((line.confidence ?? 1) < _minConfidence) return null;
    final matches = _amount.allMatches(line.text).toList();
    if (matches.length != 1) return null;
    final kurus = int.parse(matches.single[1]!.replaceAll('.', '')) * 100 + int.parse(matches.single[2]!);
    return kurus > 0 ? Money(kurus) : null;
  }

  static String _fold(String s) => normalizeTurkish(s);
}
