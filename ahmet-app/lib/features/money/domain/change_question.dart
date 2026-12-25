import '../../../core/models/money.dart';
import '../../../core/text/turkish_text.dart';

/// "100 verdim, tutar 65, para üstü kaç?"
class ChangeQuestion {
  const ChangeQuestion({required this.given, required this.price});
  final Money given;
  final Money price;

  static final RegExp _amount = RegExp(r'(\d{1,6})(?:[.,](\d{1,2}))?(?:\s*(?:lira|tl|₺))?(?:\s*(\d{1,2})\s*kuruş)?');
  static final RegExp _gave = RegExp(r'\b(verdi(m|k)|uzattım)');

  /// Cümle para üstünü soruyor mu? Sayılar eksikse [parse] `null` döner.
  static bool asks(String text) {
    final q = turkishLowerCase(text);
    return q.contains('para üstü') || (_gave.hasMatch(q) && q.contains(RegExp(r'\d')));
  }

  static ChangeQuestion? parse(String text) {
    final q = turkishLowerCase(text);
    if (!asks(q)) return null;
    final amounts = _amount.allMatches(q).toList();
    if (amounts.length != 2) return null;
    final gave = _gave.firstMatch(q);
    if (gave == null) return null;
    // Verilen para, "verdim" sözünden hemen önceki sayıdır.
    final before = amounts.where((m) => m.end <= gave.start).toList();
    if (before.isEmpty) return null;
    final given = before.last;
    final price = amounts.firstWhere((m) => !identical(m, given));
    return ChangeQuestion(given: _money(given), price: _money(price));
  }

  static Money _money(RegExpMatch m) {
    final decimals = m[2] == null ? 0 : int.parse(m[2]!.padRight(2, '0'));
    return Money(int.parse(m[1]!) * 100 + decimals + int.parse(m[3] ?? '0'));
  }

  Money? get change => given.kurus > price.kurus ? Money(given.kurus - price.kurus) : null;

  String get answer {
    final difference = given.kurus - price.kurus;
    if (difference == 0) return 'Para üstü yok, tam verdiniz.';
    if (difference < 0) return 'Verdiğiniz para ${Money(-difference).spoken} eksik.';
    return 'Para üstü ${Money(difference).spoken} olmalı. Kontrol için saymaya başla deyin ve aldığınız paraları gösterin.';
  }
}
