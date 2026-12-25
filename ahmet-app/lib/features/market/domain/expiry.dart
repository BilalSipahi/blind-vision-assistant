import '../../../core/text/turkish_text.dart';

/// Ambalajda okunan bir tarih.
class ExpiryDate {
  const ExpiryDate({required this.lastDay, required this.monthOnly, required this.labeled});

  /// Son geçerli gün (ay/yıl biçiminde ayın son günü).
  final DateTime lastDay;
  final bool monthOnly;

  /// Yanında SKT / TETT / EXP gibi bir etiket var mı? Yoksa tarihin son
  /// kullanma tarihi olduğu söylenmez.
  final bool labeled;

  static const List<String> _months = <String>[
    'Ocak', 'Şubat', 'Mart', 'Nisan', 'Mayıs', 'Haziran', //
    'Temmuz', 'Ağustos', 'Eylül', 'Ekim', 'Kasım', 'Aralık',
  ];

  /// "15 Ağustos 2027" / "Ağustos 2027".
  String get spoken => monthOnly
      ? '${_months[lastDay.month - 1]} ${lastDay.year}'
      : '${lastDay.day} ${_months[lastDay.month - 1]} ${lastDay.year}';

  bool isExpired(DateTime now) => lastDay.isBefore(DateTime(now.year, now.month, now.day));

  int daysLeft(DateTime now) =>
      DateTime.utc(lastDay.year, lastDay.month, lastDay.day)
          .difference(DateTime.utc(now.year, now.month, now.day))
          .inDays;

  @override
  bool operator ==(Object other) =>
      other is ExpiryDate && other.lastDay == lastDay && other.monthOnly == monthOnly && other.labeled == labeled;

  @override
  int get hashCode => Object.hash(lastDay, monthOnly, labeled);

  @override
  String toString() => '$spoken${labeled ? '' : ' (etiketsiz)'}';
}

/// Tek okumanın sonucu.
class ExpiryScan {
  const ExpiryScan({this.date, this.placeHint});
  final ExpiryDate? date;

  /// "Tarih kapağın üzerindedir" yazıyorsa bakılacak yer.
  final String? placeHint;
}

/// SKT / TETT / STT / EXP tarihlerini okur. Bozuk rakamı düzeltmeye çalışmaz:
/// anlamsız ya da akla yatkın olmayan tarih "okunamadı" sayılır.
class ExpiryParser {
  const ExpiryParser._();

  static const String _month =
      r'ocak|oca|subat|sub|mart|mar|nisan|nis|mayis|may|haziran|haz|temmuz|tem|agustos|agu|eylul|eyl|ekim|eki|kasim|kas|aralik|ara|'
      r'jan(?:uary)?|feb(?:ruary)?|march|apr(?:il)?|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?';

  static final RegExp _date = RegExp(
    r'(?<![\d.,/\-])(?:'
    r'(?<y1>20\d{2})\s?[./\-]\s?(?<m1>\d{1,2})\s?[./\-]\s?(?<d1>\d{1,2})'
    r'|(?<d2>\d{1,2})\s?[./\-\s]\s?(?<m2>\d{1,2})\s?[./\-\s]\s?(?<y2>20\d{2}|\d{2})'
    '|(?:(?<d3>\\d{1,2})\\s?[./\\-]?\\s?)?(?<m3>$_month)\\s?[./\\-]?\\s?(?<y3>20\\d{2}|\\d{2})'
    r'|(?<m4>0[1-9]|1[0-2])\s?(?:[./\-\s]\s?(?<y4>20\d{2})|[/\-](?<y5>\d{2}))'
    r')(?![\d/\-]|[.,]\d)',
  );

  static final RegExp _label = RegExp(
    r'(?<exp>\bs\.?\s?k\.?\s?t\b|\bt\.?\s?e\.?\s?t\.?\s?t\b|\bs\.?\s?t\.?\s?t\b|\bexp(?:iry)?\b|\bbest before\b|\bbbe?\b|\buse by\b|'
    r'son kullan\w*|son tuketim\w*|tavsiye edilen tuketim\w*)'
    r'|(?<prod>\bu\.?\s?t\b|\burt\b|\buretim\b|\bimal\w*|\bmfg\b|\bmfd\b|\bprod\w*|\bpaketleme\b|\bdolum\b)',
  );

  static final RegExp _place = RegExp(
    r'\b(kapa[kg]\w*|alt(?:in\w*|ta\w*)|ust(?:un\w*|te\w*)|yan(?:in\w*|da\w*)|arka\w*|on yuz\w*|sise\w*|boyn\w*)\b.*'
    r'(?:dir|dadir|tedir|belirtil\w*|basil\w*|yazil\w*|bakiniz)',
  );

  static ExpiryScan parse(String text, {required DateTime now}) {
    final lines = text.split('\n').map(_fold).toList();
    ExpiryDate? labeled;
    ExpiryDate? unlabeled;
    String? placeHint;
    var pending = const <bool>[]; // bir önceki satırdaki tarihsiz etiketler (true = son kullanma)

    for (final line in lines) {
      final dates = <(int, DateTime, bool)>[
        for (final m in _date.allMatches(line))
          if (_toDay(m, now) case (final day, final monthOnly)) (m.start, day, monthOnly),
      ];
      final labels = <(int, bool)>[
        for (final m in _label.allMatches(line)) (m.start, m.namedGroup('exp') != null),
      ];
      if (dates.isEmpty) {
        if (labels.any((l) => l.$2)) placeHint ??= _hintFrom(line);
        if (labels.isNotEmpty) {
          pending = <bool>[for (final l in labels) l.$2];
        } else if (line.trim().isNotEmpty) {
          pending = const <bool>[];
        }
        continue;
      }
      for (var i = 0; i < dates.length; i++) {
        final (start, day, monthOnly) = dates[i];
        final before = labels.where((l) => l.$1 < start);
        // Etiketler üst satırda, tarihler alt satırda aynı sırada olabilir.
        final bool? isExpiry = before.isNotEmpty
            ? before.last.$2
            : pending.length == dates.length
                ? pending[i]
                : null;
        if (isExpiry == false) continue; // üretim tarihi
        final date = ExpiryDate(lastDay: day, monthOnly: monthOnly, labeled: isExpiry ?? false);
        if (date.labeled) {
          labeled ??= date;
        } else if (unlabeled == null || day.isAfter(unlabeled.lastDay)) {
          unlabeled = date;
        }
      }
      pending = const <bool>[];
    }
    return ExpiryScan(date: labeled ?? unlabeled, placeHint: placeHint);
  }

  static String? _hintFrom(String line) {
    final word = _place.firstMatch(line)?.group(1);
    if (word == null) return null;
    if (word.startsWith('kapa')) return 'kapağın üzerinde';
    if (word.startsWith('alt')) return 'ambalajın altında';
    if (word.startsWith('yan')) return 'ambalajın yan yüzünde';
    if (word.startsWith('arka')) return 'ambalajın arkasında';
    if (word.startsWith('sise') || word.startsWith('boyn')) return 'şişenin üzerinde';
    if (word.startsWith('on')) return 'ambalajın ön yüzünde';
    return 'ambalajın üst kısmında';
  }

  /// Gerçek bir takvim günü ve akla yatkın bir yıl değilse `null`.
  static (DateTime, bool)? _toDay(RegExpMatch m, DateTime now) {
    int? n(String g) => int.tryParse(m.namedGroup(g) ?? '');
    final rawYear = n('y1') ?? n('y2') ?? n('y3') ?? n('y4') ?? n('y5');
    final month = n('m1') ?? n('m2') ?? n('m4') ?? _monthNumber(m.namedGroup('m3'));
    final day = n('d1') ?? n('d2') ?? n('d3');
    if (rawYear == null || month == null || month < 1 || month > 12) return null;
    final year = rawYear < 100 ? 2000 + rawYear : rawYear;
    if (year < now.year - 8 || year > now.year + 12) return null;
    if (day == null) return (DateTime(year, month + 1, 0), true);
    final result = DateTime(year, month, day);
    return day >= 1 && result.month == month ? (result, false) : null;
  }

  static const List<List<String>> _monthStems = <List<String>>[
    <String>['oca', 'jan'], <String>['sub', 'feb'], <String>['mar'], <String>['nis', 'apr'], //
    <String>['may'], <String>['haz', 'jun'], <String>['tem', 'jul'], <String>['agu', 'aug'], //
    <String>['eyl', 'sep'], <String>['eki', 'oct'], <String>['kas', 'nov'], <String>['ara', 'dec'],
  ];

  static int? _monthNumber(String? name) {
    if (name == null) return null;
    final i = _monthStems.indexWhere((stems) => stems.any(name.startsWith));
    return i < 0 ? null : i + 1;
  }

  /// Aksansız küçük harf; nokta, eğik çizgi ve tire korunur.
  static String _fold(String s) => turkishLowerCase(s)
      .replaceAll('ç', 'c')
      .replaceAll('ğ', 'g')
      .replaceAll('ı', 'i')
      .replaceAll('ö', 'o')
      .replaceAll('ş', 's')
      .replaceAll('ü', 'u');
}
