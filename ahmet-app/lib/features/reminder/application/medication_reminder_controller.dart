import '../../../services/logging/app_logger.dart';
import '../../../services/platform/medication_alarm_platform.dart';
import '../domain/medication_command.dart';
import '../domain/medication_command_parser.dart';
import '../domain/medication_plan.dart';

/// İlaç hatırlatıcının kuralları: komutu plana uygular, kaydettirir ve
/// kullanıcıya söylenecek cevabı döndürür.
///
/// Uygulama ilaç önermez, doz veya telafi bilgisi vermez; yalnızca kullanıcının
/// söylediğini kaydeder ve hatırlatır.
class MedicationReminderController {
  MedicationReminderController({
    required this._platform,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  static const String _tag = 'Hatırlatıcı';

  /// Yarım kalan kaydın ("aspirin" → "Hangi vakit?") beklendiği süre.
  static const Duration answerWindow = Duration(minutes: 2);

  static const String _saveFailed =
      'İlaç kaydedilemedi, alarm kurulmadı. Lütfen tekrar dene.';
  static const String _loadFailed =
      'İlaç kaydın okunamadı. Uygulamayı kapatıp yeniden aç.';
  static const String emptyMessage =
      'Kayıtlı ilacın yok. Uzun bas ve söyle. Örneğin: sabah 8 ile 10 arası aspirin.';

  final MedicationAlarmPlatform _platform;
  final DateTime Function() _clock;

  MedicationPlan _plan = MedicationPlan();
  String? _ringingSlot;

  SetMedication? _pending;

  /// "İlaçlarımı listele" sonrası "Hangi vakit?" sorusu açık.
  bool _choosingSlot = false;
  DateTime? _pendingAt;

  /// Son listelenen vakit ve o anda okunan sıra. "İkinciyi sil" bu sıraya göre
  /// çözülür; aradaki bir silme numaraları kaydırmaz.
  DaySlot? _selected;
  List<String> _selectedNames = const <String>[];
  DateTime? _selectedAt;

  /// Listeden adıyla seçilen ilaç: ardından yalnızca "sil" veya "8 ile 10
  /// arası" demek yeter.
  String? _focused;

  MedicationPlan get plan => _plan;

  /// Son okumada alarm çalıyordu.
  bool get isRinging => _ringingSlot != null;

  bool _fresh(DateTime? at) =>
      at != null && _clock().difference(at) <= answerWindow;

  /// Uygulama eksik bir bilgi sordu ve cevabını bekliyor mu?
  bool get isAwaitingAnswer =>
      (_pending != null || _choosingSlot) && _fresh(_pendingAt);

  /// Bir vaktin ilaçları az önce listelendi; "ikinciyi sil" gibi kısa
  /// cümleler o listeye aittir.
  bool get hasSelection => _selected != null && _fresh(_selectedAt);

  SetMedication? get _activePending => _fresh(_pendingAt) ? _pending : null;

  /// Yarım kayıtta söylenen vakit (cevaptaki saati doğru çevirmek için).
  DaySlot? get awaitedSlot => _activePending?.slots.firstOrNull;

  /// Kaydı okur. Alarm ekranından "içtim" denmiş olabileceği için her komuttan
  /// önce ve uygulama öne gelince çağrılır.
  Future<bool> refresh() async {
    try {
      final loaded = await _platform.load();
      _plan = MedicationPlan.fromJson(loaded.plan);
      _ringingSlot = loaded.ringingSlot;
      return true;
    } catch (e, st) {
      log.error(_tag, 'İlaç kaydı okunamadı', e, st);
      return false;
    }
  }

  Future<String> handle(MedicationCommand command) async {
    if (!await refresh()) return _loadFailed;
    return switch (command) {
      SetMedication() => _set(command),
      MarkTaken() => _markTaken(command),
      UndoTaken() => _undo(command),
      ListMedications() => _list(command),
      RemoveMedication() => _remove(command),
      CancelEntry() => _cancelEntry(),
    };
  }

  /// Çift dokunma özeti: üç vaktin bugünkü durumu.
  String summary() => _describe(const <DaySlot>[]);

  Future<AlarmHealth?> _save(MedicationPlan next) async {
    try {
      final health = await _platform.save(next.toJson());
      _plan = next;
      return health;
    } catch (e, st) {
      log.error(_tag, 'İlaç kaydı yazılamadı', e, st);
      return null;
    }
  }

  // --- Kayıt ------------------------------------------------------------------

  Future<String> _set(SetMedication said) async {
    final waiting = _activePending;
    final bareSlot =
        said.slots.isNotEmpty &&
        said.names.isEmpty &&
        said.window == null &&
        !said.invalidWindow &&
        !said.edit;
    if (bareSlot && waiting == null && (isAwaitingAnswer || hasSelection)) {
      return _browse(said.slots);
    }
    if (said.invalidWindow) return _invalidWindow;

    final names = _resolveNumbers(
      said.names.isNotEmpty ? said.names : waiting?.names ?? const <String>[],
    );
    if (names == null) return _numberHelp;
    var slots = said.slots.isNotEmpty
        ? said.slots
        : waiting?.slots ?? const <DaySlot>[];
    var window = said.window ?? waiting?.window;
    final edit = said.edit || (waiting?.edit ?? false);
    var targets = names;

    // Yalnızca kayıtlı bir ilacın adı söylendi: seçilmiş sayılır.
    final homeOnly =
        slots.isEmpty && window == null && !edit && waiting == null;
    if (slots.isEmpty && targets.isNotEmpty) {
      // Vakit söylenmedi: kayıtlı bir ilaçtan söz ediliyor olabilir.
      final homes = _homesOf(targets);
      if (homes.length == 1) {
        slots = homes;
      } else if (homes.length > 1 && (edit || window != null)) {
        return '${_join(targets)} birden çok vakitte kayıtlı. Vaktiyle birlikte söyle. Örneğin: ${homes.first.label.toLowerCase()} ${targets.first} 8 ile 10 arası.';
      }
    }
    if (homeOnly && slots.length == 1 && targets.length == 1) {
      return _focus(slots.single, targets.single);
    }
    if (slots.isEmpty && targets.isEmpty && hasSelection) {
      slots = <DaySlot>[_selected!];
      final focused = _focused;
      final meds = _plan[_selected!].medicines
          .where((m) => focused == null || m.name == focused)
          .toList();
      if (meds.length == 1) targets = <String>[meds.single.name];
      if (meds.length > 1) {
        _ask(SetMedication(slots: slots, window: window, edit: true));
        return 'Hangi ilacın saati: ${_join(meds.map((m) => m.name))}? Uzun bas ve adını söyle.';
      }
    }

    if (slots.isEmpty) {
      _ask(SetMedication(names: targets, window: window, edit: edit));
      final what = targets.isEmpty ? 'Bu saatler' : _join(targets);
      return '$what için hangi vakit? Uzun bas ve sabah, öğle veya akşam de.';
    }
    if (window != null) {
      if (slots.length > 1) {
        return 'Saat aralığını her vakit için ayrı söyle. Örneğin: sabah 8 ile 10 arası aspirin.';
      }
      window = window.adjustedTo(slots.first);
      if (window == null) return _invalidWindow;
    }

    final slot = slots.first;
    final here = _plan[slot].medicines;
    if (targets.isEmpty) {
      if (window == null && !edit) {
        _ask(SetMedication(slots: slots));
        return '${slot.label} hangi ilacı içeceksin? Uzun bas ve ilacın adını söyle.';
      }
      if (here.isEmpty) {
        _ask(SetMedication(slots: slots, window: window));
        return '${slot.label}${window == null ? '' : ' ${window.spoken}'}. Hangi ilacı içeceksin? Uzun bas ve ilacın adını söyle.';
      }
      if (window == null) {
        _ask(SetMedication(slots: slots, edit: true));
        return '${slot.label} şu an ${_plan[slot].window.spoken}. Yeni saati söyle. Örneğin: 8 ile 10 arası.';
      }
    }

    // Söylenen adları kayıtlı adlarla eşle.
    var changesExisting = targets.isEmpty;
    final resolved = <String>[];
    for (final name in targets) {
      final match = _findStored(name, slot, loose: edit || said.slots.isEmpty);
      if (match.problem != null) return match.problem!;
      if (match.name != null) changesExisting = true;
      resolved.add(match.name ?? name);
    }
    if (window == null &&
        edit &&
        slots.length == 1 &&
        resolved.isNotEmpty &&
        resolved.every((n) => here.any((m) => m.name == n))) {
      _ask(SetMedication(slots: slots, names: resolved, edit: true));
      final m = here.firstWhere((m) => m.name == resolved.first);
      return '${m.name} şu an ${_plan[slot].windowOf(m).spoken}. Yeni saati söyle. Örneğin: 8 ile 10 arası.';
    }
    _pending = null;
    _choosingSlot = false;

    final now = _clock();
    var next = _plan;
    var moved = false;
    if (edit && slots.length == 1) {
      // "Akşama al": ilaç eski vaktinden çıkar; bugün içildiyse yeni vakitte de
      // içilmiş sayılır, aynı gün ikinci kez hatırlatılmaz.
      for (final name in resolved) {
        if (here.any((m) => m.name == name)) continue;
        final homes = <({DaySlot slot, String stored})>[
          for (final s in DaySlot.values)
            if (s != slot)
              if (_findStored(name, s, loose: true).name case final String n)
                (slot: s, stored: n),
        ];
        if (homes.isEmpty) continue;
        final from = homes.length == 1
            ? homes.single
            : homes.where((h) => hasSelection && h.slot == _selected).firstOrNull;
        if (from == null) {
          return '$name birden çok vakitte kayıtlı. Önce ilaçlarımı listele de ve vaktini seç.';
        }
        resolved[resolved.indexOf(name)] = from.stored;
        final old = next[from.slot];
        final wasTaken = old.takenOn(now).contains(from.stored);
        next = next.withSlot(from.slot, _without(old, <String>[from.stored]));
        if (wasTaken) {
          next = next.withSlot(
            slot,
            next[slot].copyWith(
              takenDate: SlotPlan.dayKey(now),
              taken: <String>[...next[slot].takenOn(now), from.stored],
            ),
          );
        }
        moved = true;
      }
    }

    for (final s in slots) {
      next = next.withSlot(s, _apply(next[s], resolved, window, now));
    }
    final health = await _save(next);
    if (health == null) return _saveFailed;
    if (hasSelection) _selectedAt = now;

    final affected = <Medicine>[
      for (final s in slots)
        for (final m in next[s].medicines)
          if (resolved.isEmpty || resolved.contains(m.name)) m,
    ];
    final reply = StringBuffer(
      moved ? 'Taşıdım. ' : (changesExisting && window != null ? 'Değiştirdim. ' : 'Kaydettim. '),
    );
    for (final s in slots) {
      for (final group in _byWindow(next[s], next[s].medicines).entries) {
        if (window != null && !group.value.any(affected.contains)) continue;
        reply.write(
          '${s.label}: ${_join(group.value.map((m) => m.name))}. Her gün saat ${group.key.spoken}. ',
        );
      }
    }
    reply.write('Bu sürede içtim demezsen alarm çalacak.');
    final minute = now.hour * 60 + now.minute;
    if (slots.every(
      (s) => next[s].medicines
          .where(affected.contains)
          .every((m) => next[s].windowOf(m).end <= minute),
    )) {
      reply.write(' İlk alarm yarın.');
    }
    if (window == null && !moved && slots.any((s) => next[s].windowSetAt == null)) {
      reply.write(' Saati değiştirmek için, ${slot.label.toLowerCase()} 8 ile 9 arası gibi söyle.');
    }
    if (!changesExisting && !moved) {
      reply.write(' Yanlış duyduysam, ${resolved.last} sil de.');
    }
    return '$reply${_warnings(health)}';
  }

  static const String _invalidWindow =
      'Bu saat aralığı olmadı. Bitiş saati başlangıçtan sonra ve gece on ikiden önce olmalı. Örneğin: sabah 8 ile 10 arası.';
  static const String _numberHelp =
      'Bu numarada bir ilaç yok. Önce ilaçlarımı listele de ve vaktini seç.';

  /// Ad verilmediyse bütün vaktin, verildiyse yalnızca o ilaçların saati değişir.
  static SlotPlan _apply(
    SlotPlan plan,
    List<String> names,
    TimeWindow? window,
    DateTime now,
  ) {
    final all = <Medicine>[
      ...plan.medicines,
      for (final n in names)
        if (!plan.medicines.any((m) => m.name == n))
          Medicine(name: n, addedAt: now),
    ];
    if (window == null) return plan.copyWith(medicines: all);
    if (names.isEmpty || all.every((m) => names.contains(m.name))) {
      return plan.copyWith(
        window: window,
        windowSetAt: now,
        medicines: <Medicine>[
          for (final m in all) Medicine(name: m.name, addedAt: m.addedAt),
        ],
      );
    }
    return plan.copyWith(
      medicines: <Medicine>[
        for (final m in all)
          if (!names.contains(m.name))
            m
          else
            Medicine(
              name: m.name,
              addedAt: m.addedAt,
              window: window == plan.window ? null : window,
              windowSetAt: now,
            ),
      ],
    );
  }

  static SlotPlan _without(SlotPlan plan, List<String> names) => plan.copyWith(
    medicines: plan.medicines.where((m) => !names.contains(m.name)).toList(),
    taken: plan.taken.where((n) => !names.contains(n)).toList(),
  );

  static Map<TimeWindow, List<Medicine>> _byWindow(
    SlotPlan plan,
    Iterable<Medicine> medicines,
  ) {
    final groups = <TimeWindow, List<Medicine>>{};
    for (final m in medicines) {
      groups.putIfAbsent(plan.windowOf(m), () => <Medicine>[]).add(m);
    }
    return groups;
  }

  /// "#2" gibi liste numaralarını ada çevirir; geçersizse `null`.
  List<String>? _resolveNumbers(List<String> names) {
    final out = <String>[];
    for (final n in names) {
      final number = MedicationCommandParser.ordinalOf(n);
      if (number == null) {
        out.add(n);
      } else if (hasSelection && number >= 1 && number <= _selectedNames.length) {
        out.add(_selectedNames[number - 1]);
      } else {
        return null;
      }
    }
    return out;
  }

  /// Adların hepsinin kayıtlı olduğu vakitler; listelenen vakit önceliklidir.
  List<DaySlot> _homesOf(List<String> names) {
    bool holds(DaySlot s) =>
        names.every((n) => _findStored(n, s, loose: true).name != null);
    if (hasSelection && holds(_selected!)) return <DaySlot>[_selected!];
    return DaySlot.values.where(holds).toList();
  }

  /// [said] ilacının [slot] içindeki kayıtlı adı. [loose] değilse yalnızca aynı
  /// adın ek almış hâli sayılır ("vitamin", "vitamin c" yerine geçmez).
  ({String? name, String? problem}) _findStored(
    String said,
    DaySlot slot, {
    required bool loose,
  }) {
    final stored = _plan[slot].medicines.map((m) => m.name).toList();
    if (stored.contains(said)) return (name: said, problem: null);
    final hits = stored
        .where((s) => MedicationCommandParser.isVariantOf(said, s))
        .toList();
    if (hits.isEmpty && loose) {
      hits.addAll(
        stored.where((s) => MedicationCommandParser.sameMedicine(said, s)),
      );
    }
    if (hits.length > 1) {
      return (
        name: null,
        problem: 'Birden çok ilaç uyuyor: ${_join(hits)}. Tam adını söyle.',
      );
    }
    return (name: hits.firstOrNull, problem: null);
  }

  String _focus(DaySlot slot, String said) {
    final name = _findStored(said, slot, loose: true).name!;
    if (!hasSelection || _selected != slot) {
      _selectedNames = _plan[slot].medicines.map((m) => m.name).toList();
    }
    _selected = slot;
    _selectedAt = _clock();
    _focused = name;
    _choosingSlot = false;
    final m = _plan[slot].medicines.firstWhere((m) => m.name == name);
    return '$name, ${slot.label.toLowerCase()} ${_plan[slot].windowOf(m).spoken}. '
        'Uzun bas ve yeni saati söyle, örneğin 8 ile 10 arası. Silmek için sil de.';
  }

  Future<String> _cancelEntry() async {
    _pending = null;
    _choosingSlot = false;
    _selected = null;
    _focused = null;
    return 'Tamam, bir şey değiştirmedim.';
  }

  void _ask(SetMedication pending) {
    _pending = pending;
    _choosingSlot = false;
    _pendingAt = _clock();
  }

  static String _warnings(AlarmHealth health) {
    if (!health.supported) return ' Dikkat: bu telefonda ilaç alarmı çalmaz.';
    final out = StringBuffer();
    if (health.volumePercent == 0) {
      out.write(' Dikkat: telefonunun alarm sesi kapalı, açmazsan alarmı duyamazsın.');
    }
    if (!health.exactAlarms) {
      out.write(' Dikkat: alarm izni kapalı, alarm geç çalabilir.');
    }
    if (!health.notifications) {
      out.write(' Dikkat: bildirim izni kapalı, alarm ekranı açılmayabilir.');
    }
    return out.toString();
  }

  // --- İçildi / içilmedi --------------------------------------------------------

  Future<String> _markTaken(MarkTaken said) async {
    if (_plan.isEmpty) return emptyMessage;
    final now = _clock();
    final slot = said.slot ?? _currentSlot(now);
    if (slot == null) {
      final anyPending = DaySlot.values.any((s) => _plan[s].pendingOn(now).isNotEmpty);
      return anyPending
          ? 'Hangi vaktin ilacı? Örneğin, sabah ilacımı içtim de.'
          : 'Bugünkü ilaçlarının hepsi zaten içildi olarak kayıtlı.';
    }
    final plan = _plan[slot];
    if (plan.medicines.isEmpty) return '${slot.label} için kayıtlı ilacın yok.';

    final all = plan.medicines.map((m) => m.name).toList();
    List<String> done;
    if (said.names.isEmpty) {
      done = _dueNow(plan, now);
      if (done.isEmpty) {
        return '${slot.label} ilaçların zaten içildi olarak kayıtlı.';
      }
    } else {
      final match = _match(said.names, all);
      if (match.problem != null) return match.problem!;
      done = match.names;
    }

    final taken = <String>{...plan.takenOn(now), ...done}.toList();
    final updated = plan.copyWith(takenDate: SlotPlan.dayKey(now), taken: taken);
    if (await _save(_plan.withSlot(slot, updated)) == null) {
      return 'Kaydedemedim, alarm yine çalabilir. Lütfen tekrar söyle.';
    }
    final left = updated.pendingOn(now);
    return '${slot.label}, içildi olarak kaydettim: ${_join(done)}.'
        '${left.isEmpty ? '' : ' Kalan: ${_join(left)}.'}'
        ' Yanlışsa içmedim de.';
  }

  /// Vakit söylenmediyse: çalan alarmın vakti, yoksa başlamış (veya 2 saat
  /// içinde başlayacak) ve ilacı bekleyen en yakın vakit.
  DaySlot? _currentSlot(DateTime now) {
    bool waits(DaySlot s) => _plan[s].pendingOn(now).isNotEmpty;
    for (final s in DaySlot.values) {
      if (s.name == _ringingSlot && waits(s)) return s;
    }
    final minute = now.hour * 60 + now.minute;
    final waiting = DaySlot.values.where(waits).toList()
      ..sort((a, b) => _firstStart(a, now).compareTo(_firstStart(b, now)));
    final started = waiting.where((s) => _firstStart(s, now) <= minute);
    if (started.isNotEmpty) return started.last;
    final soon = waiting.where((s) => _firstStart(s, now) - minute <= 120);
    return soon.firstOrNull;
  }

  /// Vaktin bugün içilmemiş ilaçlarından en erken başlayanın saati.
  int _firstStart(DaySlot slot, DateTime now) {
    final p = _plan[slot];
    final left = p.pendingOn(now);
    return p.medicines
        .where((m) => left.contains(m.name))
        .map((m) => p.windowOf(m).start)
        .fold(24 * 60, (a, b) => a < b ? a : b);
  }

  /// "İçtim" denince işaretlenecekler: saati başlamış olanlar. Aynı vaktin daha
  /// geç saatli ilacı içilmiş sayılmaz. Hiçbiri başlamadıysa hepsi.
  static List<String> _dueNow(SlotPlan plan, DateTime now) {
    final left = plan.pendingOn(now);
    final minute = now.hour * 60 + now.minute;
    final started = <String>[
      for (final m in plan.medicines)
        if (left.contains(m.name) && plan.windowOf(m).start <= minute) m.name,
    ];
    return started.isEmpty ? left : started;
  }

  Future<String> _undo(UndoTaken said) async {
    if (_plan.isEmpty) return emptyMessage;
    final now = _clock();
    final marked = DaySlot.values.where((s) => _plan[s].takenOn(now).isNotEmpty);
    final slot = said.slot ?? marked.lastOrNull;
    if (slot == null || _plan[slot].takenOn(now).isEmpty) {
      return 'Tamam. İçildi olarak kaydedilmiş bir ilaç yok, hatırlatma sürüyor.';
    }
    final updated = _plan[slot].copyWith(
      takenDate: SlotPlan.dayKey(now),
      taken: const <String>[],
    );
    if (await _save(_plan.withSlot(slot, updated)) == null) return _saveFailed;
    return 'Düzelttim. ${slot.label} ilaçların içilmedi olarak kayıtlı: ${_join(updated.pendingOn(now))}.';
  }

  // --- Silme --------------------------------------------------------------------

  Future<String> _remove(RemoveMedication said) async {
    if (_plan.isEmpty) return emptyMessage;
    if (said.names.isEmpty &&
        said.slots.isEmpty &&
        !said.everything &&
        !(hasSelection && _focused != null)) {
      return 'Hangi ilacı sileyim? Örneğin, sabah aspirini sil de.';
    }
    final focused = hasSelection ? _focused : null;
    final names = _resolveNumbers(
      said.names.isEmpty &&
              said.slots.isEmpty &&
              !said.everything &&
              focused != null
          ? <String>[focused]
          : said.names,
    );
    if (names == null) return _numberHelp;
    // Liste açıkken vakit söylenmediyse yalnızca listelenen vakitten silinir.
    final fromSelection =
        said.slots.isEmpty &&
        hasSelection &&
        (names.isEmpty ||
            !_match(names, _plan[_selected!].medicines.map((m) => m.name).toList())
                .missing);
    final slots = fromSelection
        ? <DaySlot>[_selected!]
        : (said.slots.isEmpty ? DaySlot.values : said.slots);
    var next = _plan;
    final removed = <String>[];
    for (final slot in slots) {
      final meds = next[slot].medicines;
      if (meds.isEmpty) continue;
      var gone = meds.map((m) => m.name).toList();
      if (names.isNotEmpty) {
        final match = _match(names, gone);
        if (match.ambiguous) return match.problem!;
        gone = match.names;
      }
      if (gone.isEmpty) continue;
      removed.add('${slot.label}: ${_join(gone)}');
      next = next.withSlot(slot, _without(next[slot], gone));
    }
    if (removed.isEmpty) {
      return names.isEmpty
          ? 'Bu vakit için kayıtlı ilacın yok.'
          : '${_join(names)} adında kayıtlı ilaç bulamadım.';
    }
    if (await _save(next) == null) {
      return 'Silemedim, ilaç hâlâ kayıtlı. Lütfen tekrar dene.';
    }
    if (hasSelection) _selectedAt = _clock();
    _focused = null;
    return 'Sildim. ${removed.join('. ')}. Bunlar için artık alarm çalmayacak.';
  }

  ({List<String> names, bool ambiguous, bool missing, String? problem}) _match(
    List<String> said,
    List<String> stored,
  ) {
    final found = <String>{};
    for (final name in said) {
      if (stored.contains(name)) {
        found.add(name);
        continue;
      }
      final hits = stored
          .where((s) => MedicationCommandParser.sameMedicine(name, s))
          .toList();
      if (hits.length > 1) {
        return (
          names: const <String>[],
          ambiguous: true,
          missing: false,
          problem: 'Birden çok ilaç uyuyor: ${_join(hits)}. Tam adını söyle.',
        );
      }
      if (hits.isEmpty) {
        return (
          names: const <String>[],
          ambiguous: false,
          missing: true,
          problem: '$name adında kayıtlı ilaç bulamadım. Kayıtlı olanlar: ${_join(stored)}.',
        );
      }
      found.add(hits.single);
    }
    return (names: found.toList(), ambiguous: false, missing: false, problem: null);
  }

  // --- Okuma --------------------------------------------------------------------

  Future<String> _list(ListMedications said) async {
    if (_plan.isEmpty) return emptyMessage;
    if (said.everything) return _browse(DaySlot.values);
    if (said.slots.isNotEmpty) {
      return said.browse ? _browse(said.slots) : _describe(said.slots);
    }
    if (!said.browse) return _describe(said.slots);
    _pending = null;
    _choosingSlot = true;
    _pendingAt = _clock();
    final counts = <String>[
      for (final s in DaySlot.values)
        '${s.label}: ${_plan[s].medicines.isEmpty ? 'boş' : '${_plan[s].medicines.length} ilaç'}.',
    ].join(' ');
    return '$counts Hangisini listeleyeyim? Uzun bas ve sabah, öğle veya akşam de.';
  }

  /// Seçilen vaktin ilaçlarını numarayla okur; sonraki kısa cümleler bu listeye
  /// aittir.
  String _browse(List<DaySlot> slots) {
    _pending = null;
    _choosingSlot = false;
    _selected = null;
    _focused = null;
    if (slots.length > 1) return _describe(slots);
    final slot = slots.single;
    final plan = _plan[slot];
    if (plan.medicines.isEmpty) {
      _choosingSlot = true;
      _pendingAt = _clock();
      return '${slot.label} için kayıtlı ilacın yok. Başka vakit için sabah, öğle veya akşam de.';
    }
    _selected = slot;
    _selectedAt = _clock();
    _selectedNames = plan.medicines.map((m) => m.name).toList();
    final left = plan.pendingOn(_clock());
    final lines = <String>[
      for (final (i, m) in plan.medicines.indexed)
        '${i + 1}: ${m.name}, ${plan.windowOf(m).spoken}, ${left.contains(m.name) ? 'bugün henüz içilmedi' : 'bugün içildi'}.',
    ].join(' ');
    final first = plan.medicines.first.name;
    return '${slot.label} ilaçların. $lines '
        'Saatini değiştirmek için, $first 8 ile 10 arası de. '
        'Silmek için, $first sil veya birinciyi sil de.';
  }

  String _describe(List<DaySlot> slots) {
    if (_plan.isEmpty) return emptyMessage;
    final now = _clock();
    final parts = <String>[];
    for (final slot in slots.isEmpty ? DaySlot.values : slots) {
      final p = _plan[slot];
      if (p.medicines.isEmpty) {
        if (slots.isNotEmpty) parts.add('${slot.label} için kayıtlı ilacın yok.');
        continue;
      }
      final left = p.pendingOn(now).toSet();
      for (final group in _byWindow(p, p.medicines).entries) {
        final names = group.value.map((m) => m.name);
        final done = names.where((n) => !left.contains(n));
        final waiting = names.where(left.contains);
        final state = <String>[
          if (done.isNotEmpty) '${_join(done)} içildi',
          if (waiting.isNotEmpty) '${_join(waiting)} henüz içilmedi',
        ].join(', ');
        parts.add('${slot.label}, ${group.key.spoken}: $state.');
      }
    }
    return parts.join(' ');
  }

  static String _join(Iterable<String> items) {
    final list = items.toList();
    if (list.length < 2) return list.join();
    return '${list.sublist(0, list.length - 1).join(', ')} ve ${list.last}';
  }
}
