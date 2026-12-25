import '../../../core/text/turkish_text.dart';
import 'medication_command.dart';
import 'medication_plan.dart';

/// Türkçe ilaç cümlelerini [MedicationCommand]'a çevirir.
class MedicationCommandParser {
  const MedicationCommandParser._();

  static final RegExp _medicineWord = RegExp(
    r'^(ilac\w*|hap|hapi\w*|haplar\w*|vitamin\w*|surup\w*|surub\w*|damla\w*|'
    r'antibiyoti\w*|tablet\w*|insulin\w*|draje\w*)$',
  );

  /// Yalnızca "ilaç" anlamına gelen, ilaç adı olmayan kelimeler.
  static final RegExp _genericMedicine = RegExp(
    r'^(ilac|ilaci|hap|hapi|haplar|ilaclar)(m|mi|ma|ni|n|nin|im|imi|ima|imin|in|ini|inin|i|a|imiz|imizi)?$',
  );

  /// Önünde ad varsa adın parçası olan biçimler: "tansiyon ilacımı".
  static final RegExp _possessedMedicine = RegExp(
    r'^(ilac|hap)(i|im|imi|ima|imin|ini|in|inin)$',
  );

  static final RegExp _drinkVerb = RegExp(
    r'^ic(ecegim|ecem|icem|icen|iyorum|erim|ilecek|meliyim|mem|mek|me|meyi|eyim|ecek)?$',
  );
  static final RegExp _takenVerb = RegExp(r'^(ictim|yuttum|kullandim|aldim)$');
  static final RegExp _notTakenVerb = RegExp(
    r'^(icmedim|icemedim|almadim|alamadim|yutmadim|unuttum)$',
  );
  static final RegExp _removeVerb = RegExp(
    r'^(sil|silin|siler|kaldir|cikar|iptal)$',
  );
  static final RegExp _questionWord = RegExp(
    r'^(mi|mu|miyim|muyum|ne|neler|neleri|nedir|hangi|hangisi|hangileri|kac|'
    r'oku|okur|say|soyle|kaldi|nasil|neden)$',
  );
  static final RegExp _everythingWord = RegExp(
    r'^(hepsi|hepsini|hepsinin|butun|tum|tumu|tumunu|tumunun|tamamini)$',
  );
  static final RegExp _listWord = RegExp(r'^liste(le|ler|m|mi|si|sini|yi)?$');

  /// Kayıtlı ilacı değiştirme fiilleri. "Akşam aspirin al" yeni kayıt olduğu
  /// için "al" yalnızca "akşama al" biçiminde değişiklik sayılır.
  static final RegExp _editVerb = RegExp(
    r'^(yap|degistir|degissin|olsun|tasi|aktar|gecir|cevir|guncelle)$',
  );
  static final RegExp _towardsSlot = RegExp(r'\b(sabaha|ogleye|oglene|aksama) (al|koy)\b');

  /// Başka özelliklere ait cümleler: eşya arama, yol tarifi, mod, etiket okuma.
  static final RegExp _foreign = RegExp(
    r'\b(nerede\w*|bul|bulur|ara|kayboldu|kaybettim|kaybet\w*|gotur\w*|git|rota|'
    r'mod|modu|moduna|modunu|modunda|kullanma|tarihi|fener\w*|kutu\w*)\b|'
    r'yol tarif|en yakin|\b(bu|su|elimdeki) (?!sabah|ogle|aksam|gun)',
  );

  static const Set<String> _fillerWords = <String>{
    'her', 'gun', 'gunu', 'gunde', 'gunluk', 'bugun', 'yarin', 'saat', 'saati',
    'saatini', 'saatim', 'saatimi', 'saatler', 'saatleri', 'saatlerini',
    'arasi', 'arasinda', 'arasina', 'araligi', 'araligini', 'araliginda',
    'kadar', 'icin', 'bana', 'benim', 'ben', 'lutfen', 'vakti', 'vaktinde',
    'vaktini', 'vakit', 'olarak', 'yap', 'degistir', 'degissin', 'olsun',
    'ekle', 'ekler', 'kaydet', 'hatirlat', 'hatirlatma', 'kur', 'ayarla',
    'lazim', 'gerekiyor', 'gerek', 'var', 'de', 'da', 'te', 'ta', 'den', 'dan',
    'ten', 'tan', 'kullaniyorum', 'kullanacagim', 'aliyorum', 'alacagim', 'al',
    'evet', 'tamam', 'alarm', 'alarmi', 'sadece', 'ayrica', 'hatirlatici',
    'hatirlaticiya', 'bu', 'zaman', 'zamani', 'zamanini', 'degistirmek', 'tasi',
    'aktar', 'gecir', 'cevir', 'guncelle', 'koy', 'istiyorum', 'numarali',
  };

  /// Açık ilaç komutları. Hatırlatıcı modu dışında yalnızca ilaçla ilgili
  /// olduğu kesin cümleler kabul edilir.
  static MedicationCommand? parse(String raw, {bool inReminderMode = false}) {
    final tokens = _tokenize(raw);
    if (tokens.isEmpty) return null;
    final joined = tokens.map((t) => t.key).join(' ');
    if (_foreign.hasMatch('$joined ')) return null;

    bool any(RegExp r) => tokens.any((t) => r.hasMatch(t.key));
    final slots = _slots(tokens);
    final hasMedicine = any(_medicineWord);
    final isQuestion = any(_questionWord);
    final relevant = inReminderMode || hasMedicine;

    if (any(_notTakenVerb)) {
      if (!relevant && !joined.contains('icmedim')) return null;
      return UndoTaken(slot: slots.firstOrNull);
    }
    if (any(_takenVerb)) {
      // Mod dışında "çantamı aldım", "çay içtim" ilaç sayılmaz.
      final bare = RegExp(r'^ictim( mi)?$').hasMatch(joined);
      if (!relevant && !bare) return null;
      if (isQuestion) return ListMedications(slots: slots);
      return MarkTaken(slot: slots.firstOrNull, names: _names(tokens, null));
    }

    if (any(_listWord)) {
      return relevant ? ListMedications(slots: slots, browse: true) : null;
    }

    if (isQuestion) {
      final asksOwn =
          slots.isNotEmpty ||
          any(_drinkVerb) ||
          RegExp(r'\b(ilaclar|haplar|ilacim)').hasMatch(joined);
      return relevant && asksOwn ? ListMedications(slots: slots) : null;
    }

    if (any(_removeVerb)) {
      if (!relevant && slots.isEmpty) return null;
      return RemoveMedication(
        slots: slots,
        names: _names(tokens, null),
        everything: any(_everythingWord),
      );
    }

    if (RegExp(r'^(ilaclarim|haplarim)$').hasMatch(joined)) {
      return const ListMedications();
    }

    if (slots.isEmpty) return null;
    final time = _findWindow(tokens, slots.first);
    if (!inReminderMode &&
        !hasMedicine &&
        !(any(_drinkVerb) && time != null)) {
      return null;
    }
    return SetMedication(
      slots: slots,
      names: _names(tokens, time),
      window: time?.window,
      invalidWindow: time != null && time.window == null,
      edit: _isEdit(tokens),
    );
  }

  static bool _isEdit(List<_Token> tokens) =>
      tokens.any((t) => _editVerb.hasMatch(t.key)) ||
      _towardsSlot.hasMatch(tokens.map((t) => t.key).join(' '));

  /// Hatırlatıcı modunda vakit söylenmeden verilen kısa cevap: "aspirin",
  /// "8 ile 9 arası". [slot] biliniyorsa akşam saatleri doğru çevrilir.
  static MedicationCommand? parseAnswer(String raw, {DaySlot? slot}) {
    final tokens = _tokenize(raw);
    if (tokens.isEmpty || tokens.length > 8) return null;
    final joined = tokens.map((t) => t.key).join(' ');
    if (RegExp(r'^(hepsi|hepsini|tumu|tumunu)( oku| soyle)?$').hasMatch(joined)) {
      return const ListMedications(everything: true);
    }
    if (_foreign.hasMatch('$joined ') ||
        tokens.any((t) => _questionWord.hasMatch(t.key))) {
      return null;
    }
    if (RegExp(r'^(vazgec\w*|bosver|hayir|iptal|yok)( |$)').hasMatch(joined)) {
      return const CancelEntry();
    }
    final time = _findWindow(tokens, slot);
    final names = _names(tokens, time);
    final edit = _isEdit(tokens);
    if (names.isEmpty && time == null && !edit) return null;
    return SetMedication(
      names: names,
      window: time?.window,
      invalidWindow: time != null && time.window == null,
      edit: edit,
    );
  }

  static bool mentionsMedicine(String raw) =>
      _tokenize(raw).any((t) => _medicineWord.hasMatch(t.key));

  /// Aynı ilacın başka söylenişi mi? [sameMedicine]'den sıkıdır: "vitamin" ile
  /// "vitamin c" aynı sayılmaz. Kayıtlı ilacı değiştirirken kullanılır.
  static bool isVariantOf(String said, String stored) =>
      sameMedicine(said, stored) &&
      said.split(' ').first.length >= 3 &&
      (normalizeTurkish(said).split(' ').length ==
              normalizeTurkish(stored).split(' ').length ||
          normalizeTurkish('$said ilacı') == normalizeTurkish(stored) ||
          normalizeTurkish('$said hapı') == normalizeTurkish(stored) ||
          normalizeTurkish('$stored ilacı') == normalizeTurkish(said) ||
          normalizeTurkish('$stored hapı') == normalizeTurkish(said));

  /// Söylenen ad kayıtlı ada uyuyor mu? ("aspirini" ↔ "aspirin",
  /// "tansiyon ilacı" ↔ "tansiyon hapı").
  static bool sameMedicine(String said, String stored) {
    String core(String s) => normalizeTurkish(
      s,
    ).replaceFirst(RegExp(r' (ilaci|hapi)$'), '');
    final a = core(said);
    final b = core(stored);
    if (a.isEmpty || b.isEmpty) return false;
    if (a == b) return true;
    final longer = a.length > b.length ? a : b;
    final shorter = a.length > b.length ? b : a;
    if (shorter.length < 3) return false;
    // Ek almış hâli: en çok 3 harf fazla ("aspirin" → "aspirini").
    if (longer.startsWith(shorter) &&
        longer.length - shorter.length <= 3 &&
        !longer.substring(shorter.length).contains(' ')) {
      return true;
    }
    // "2 tane aspirin" kaydı için "aspirin" yeter.
    if (' $b '.contains(' $a ')) return true;
    // Birden çok kelimede bu yapılmaz: "vitamin d" ile "vitamin c" karışmasın.
    return !a.contains(' ') &&
        b.split(' ').any(
          (w) => w.length >= 4 && a.startsWith(w) && a.length - w.length <= 3,
        );
  }

  // --- Kelimelere ayırma ------------------------------------------------------

  static const String _ordinalMark = 'sırano';
  static const List<String> _ordinals = <String>[
    'birinci', 'ikinci', 'üçüncü', 'dördüncü', 'beşinci', 'altıncı', 'yedinci',
    'sekizinci',
  ];
  static final RegExp _ordinalWord = RegExp(
    '(?<![a-zçğıöşü])(${_ordinals.join('|')})[a-zçğıöşü]*',
  );

  /// "#2" → 2; liste numarası değilse `null`.
  static int? ordinalOf(String name) =>
      name.startsWith('#') ? int.tryParse(name.substring(1)) : null;

  static List<_Token> _tokenize(String raw) {
    final text = turkishLowerCase(raw)
        // "birinciyi", "2. ilacı", "3 numarayı" → liste numarası (#1, #2, #3)
        .replaceAllMapped(
          _ordinalWord,
          (m) => ' $_ordinalMark${_ordinals.indexWhere(m[1]!.startsWith) + 1} ',
        )
        .replaceAllMapped(
          RegExp(
            r"(\d{1,2})(?:\s*numara[a-zçğıöşü]*|\.\s*(?:(?=ila[cç])|['’]?(?:y[iıuü]|n[iıuü]n|s[iı]n[iı]n?)(?![a-zçğıöşü])))",
          ),
          (m) => ' $_ordinalMark${m[1]} ',
        )
        .replaceAllMapped(
          RegExp(r'(\d{1,2})[.:](\d{2})(?!\d)'),
          (m) => '${m[1]}:${m[2]}',
        )
        .replaceAllMapped(RegExp(r"(\d)['’]"), (m) => '${m[1]} ')
        .replaceAll(RegExp(r"['’][a-zçğıöşü]+"), '')
        .replaceAllMapped(
          RegExp(r'(\d)\s*[-–—]\s*(?=\d)'),
          (m) => '${m[1]} ile ',
        )
        .replaceAll(',', ' ve ')
        .replaceAll(RegExp(r'[^a-z0-9çğıöşüâîû:\s]'), ' ');
    return <_Token>[
      for (final w in text.split(RegExp(r'\s+')))
        if (w.isNotEmpty && w != ':')
          _Token(w, w.contains(':') ? w : normalizeTurkish(w)),
    ];
  }

  static DaySlot? _slotOf(String key) {
    if (key.startsWith('sabah')) return DaySlot.morning;
    if (key.startsWith('ogle')) return DaySlot.noon;
    if (key.startsWith('aksam') || RegExp(r'^gece(leri|leyin)?$').hasMatch(key)) {
      return DaySlot.evening;
    }
    return null;
  }

  static List<DaySlot> _slots(List<_Token> tokens) => <DaySlot>{
    for (final t in tokens) ?_slotOf(t.key),
  }.toList();

  // --- Saat aralığı -----------------------------------------------------------

  static const Map<String, int> _numberWords = <String, int>{
    'bir': 1, 'iki': 2, 'uc': 3, 'dort': 4, 'dord': 4, 'bes': 5, 'alti': 6,
    'yedi': 7, 'sekiz': 8, 'dokuz': 9, 'on': 10, 'yirmi': 20,
  };
  static final RegExp _timeSuffix = RegExp(r'^(den|dan|ten|tan|e|a|ye|ya|de|da|te|ta)$');
  static final RegExp _attachedSuffix = RegExp(r'(den|dan|ten|tan|ye|ya|de|da|te|ta|e|a)$');

  static int? _number(String key) {
    final digits = RegExp(r'^(\d{1,2})(den|dan|ten|tan|e|a|ye|ya|de|da|te|ta)?$').firstMatch(key);
    if (digits != null) return int.parse(digits[1]!);
    return _numberWords[key] ?? _numberWords[key.replaceFirst(_attachedSuffix, '')];
  }

  /// [i] konumundaki saat: ("8", "8:30", "sekiz buçuk", "on dokuz").
  static ({int hour, int minute, int next})? _clockAt(List<_Token> t, int i) {
    if (i >= t.length) return null;
    final colon = RegExp(r'^(\d{1,2}):(\d{2})').firstMatch(t[i].key);
    int hour;
    var minute = 0;
    var next = i + 1;
    if (colon != null) {
      hour = int.parse(colon[1]!);
      minute = int.parse(colon[2]!);
    } else {
      final first = _number(t[i].key);
      if (first == null) return null;
      hour = first;
      final isTens = t[i].key == 'on' || t[i].key == 'yirmi';
      if (isTens && next < t.length) {
        final unit = _number(t[next].key);
        if (unit != null && unit < 10 && !RegExp(r'^\d').hasMatch(t[next].key)) {
          hour += unit;
          next++;
        }
      }
      if (next < t.length) {
        if (t[next].key.startsWith('bucu')) {
          minute = 30;
          next++;
        } else if (RegExp(r'^(00|15|30|45)$').hasMatch(t[next].key) &&
            // "9 15 arası" bir aralıktır, 9:15 değil.
            !(t[next].key == '15' && next + 1 < t.length && t[next + 1].key.startsWith('ara'))) {
          minute = int.parse(t[next].key);
          next++;
        }
      }
    }
    while (next < t.length && _timeSuffix.hasMatch(t[next].key)) {
      next++;
    }
    if (hour > 24 || minute > 59) return null;
    return (hour: hour, minute: minute, next: next);
  }

  static int _toMinutes(int hour, int minute, DaySlot? slot) {
    var h = hour == 24 ? 0 : hour;
    if (slot == DaySlot.evening && h >= 1 && h <= 11) h += 12;
    if (slot == DaySlot.noon && h >= 1 && h <= 6) h += 12;
    return h * 60 + minute;
  }

  static _TimeSpan? _findWindow(List<_Token> t, DaySlot? slot) {
    for (var i = 0; i < t.length; i++) {
      final a = _clockAt(t, i);
      if (a == null) continue;
      var j = a.next;
      var connector = j > i + 1 && RegExp(r'(den|dan|ten|tan)$').hasMatch(t[j - 1].key) ||
          RegExp(r'^(\d{1,2}|[a-z]+)(den|dan|ten|tan)$').hasMatch(t[i].key);
      while (j < t.length && RegExp(r'^(ile|ila|la|le|ve|saat)$').hasMatch(t[j].key)) {
        if (t[j].key == 'ile' || t[j].key == 'ila') connector = true;
        j++;
      }
      final b = _clockAt(t, j);
      if (b != null) {
        final closing = b.next < t.length &&
            RegExp(r'^(ara\w*|kadar)$').hasMatch(t[b.next].key);
        if (connector || closing) {
          final start = _toMinutes(a.hour, a.minute, slot);
          var end = _toMinutes(b.hour, b.minute, slot);
          // "11 ile 1 arası": 1, öğleden sonradır.
          if (end <= start && end + 720 > start && end + 720 < 1440) end += 720;
          final window = TimeWindow(start, end);
          return _TimeSpan(i, b.next, window.isValid ? window : null);
        }
      }
      // Tek saat ("sabah saat 8'de"): bir saatlik aralık.
      final afterSaat = i > 0 && t[i - 1].key == 'saat';
      final hasSuffix = a.next > i + 1 &&
          RegExp(r'^(de|da|te|ta)$').hasMatch(t[a.next - 1].key);
      if (afterSaat || hasSuffix || t[i].key.contains(':')) {
        final start = _toMinutes(a.hour, a.minute, slot);
        final window = TimeWindow(start, start + 60);
        return _TimeSpan(i, a.next, window.isValid ? window : null);
      }
    }
    return null;
  }

  // --- İlaç adları ------------------------------------------------------------

  static List<String> _names(List<_Token> tokens, _TimeSpan? time) {
    final names = <String>[];
    var current = <String>[];
    void flush() {
      final name = current.join(' ').trim();
      if (name.length >= 2 && !RegExp(r'^\d+$').hasMatch(name)) {
        names.add(name.length > 40 ? name.substring(0, 40).trim() : name);
      }
      current = <String>[];
    }

    for (var i = 0; i < tokens.length; i++) {
      if (time != null && i >= time.from && i < time.to) {
        flush();
        continue;
      }
      final t = tokens[i];
      if (t.text.startsWith(_ordinalMark)) {
        flush();
        names.add('#${t.text.substring(_ordinalMark.length)}');
        continue;
      }
      if (t.key == 've' || t.key == 'arti') {
        flush();
        continue;
      }
      if (_slotOf(t.key) != null) {
        flush();
        continue;
      }
      if (current.isNotEmpty && _possessedMedicine.hasMatch(t.key)) {
        current.add(t.key.startsWith('hap') ? 'hapı' : 'ilacı');
        flush();
        continue;
      }
      if (_genericMedicine.hasMatch(t.key) ||
          _fillerWords.contains(t.key) ||
          _drinkVerb.hasMatch(t.key) ||
          _takenVerb.hasMatch(t.key) ||
          _removeVerb.hasMatch(t.key) ||
          _everythingWord.hasMatch(t.key)) {
        continue;
      }
      current.add(t.text);
    }
    flush();
    return names;
  }
}

class _Token {
  const _Token(this.text, this.key);
  final String text;
  final String key;
}

/// Cümlede saatin kapladığı kelimeler; [window] `null` ise aralık geçersizdir.
class _TimeSpan {
  const _TimeSpan(this.from, this.to, this.window);
  final int from;
  final int to;
  final TimeWindow? window;
}
