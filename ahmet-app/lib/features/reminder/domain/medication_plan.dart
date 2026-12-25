import 'dart:convert';

/// İlaç içilen üç vakit. Dakikalar gece yarısından itibaren sayılır.
enum DaySlot {
  morning('Sabah', 8 * 60, 10 * 60),
  noon('Öğle', 12 * 60, 14 * 60),
  evening('Akşam', 19 * 60, 21 * 60);

  const DaySlot(this.label, this.defaultStart, this.defaultEnd);

  final String label;

  /// Kullanıcı saat söylemediyse kullanılan aralık.
  final int defaultStart;
  final int defaultEnd;
}

/// Gün içinde bir saat aralığı (dakika cinsinden, bitiş dahil değil).
class TimeWindow {
  const TimeWindow(this.start, this.end);

  final int start;
  final int end;

  bool get isValid => start >= 0 && end > start && end < 24 * 60;

  /// Vakit sonradan belli olduysa ("8 ile 9 arası" → "akşam") öğleden sonraya
  /// alır. Gece yarısını geçiyorsa `null`.
  TimeWindow? adjustedTo(DaySlot slot) {
    final h = start ~/ 60;
    final late =
        (slot == DaySlot.evening && h >= 1 && h <= 11) ||
        (slot == DaySlot.noon && h >= 1 && h <= 6);
    if (!late) return this;
    final moved = TimeWindow(start + 720, end + 720);
    return moved.isValid ? moved : null;
  }

  /// "8 ile 10 arası", "19:30 ile 21 arası".
  String get spoken => '${_clock(start)} ile ${_clock(end)} arası';

  static String _clock(int minutes) {
    final m = minutes % 60;
    final h = minutes ~/ 60;
    return m == 0 ? '$h' : '$h:${m.toString().padLeft(2, '0')}';
  }

  @override
  bool operator ==(Object other) =>
      other is TimeWindow && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(start, end);

  @override
  String toString() => spoken;
}

class Medicine {
  const Medicine({
    required this.name,
    required this.addedAt,
    this.window,
    this.windowSetAt,
  });

  final String name;

  /// Bu ilaca özel saat aralığı (`null` = vaktin ortak aralığı).
  final TimeWindow? window;
  final DateTime? windowSetAt;

  /// Kayıt anı: aralığı bittikten sonra eklenen ilaç o gün için alarm çalmaz.
  final DateTime addedAt;
}

/// Bir vaktin ilaçları, saat aralığı ve bugün içilenler.
class SlotPlan {
  const SlotPlan({
    required this.window,
    this.windowSetAt,
    this.medicines = const <Medicine>[],
    this.takenDate,
    this.taken = const <String>[],
  });

  final TimeWindow window;

  /// Kullanıcının aralığı belirlediği an (`null` = varsayılan aralık).
  final DateTime? windowSetAt;
  final List<Medicine> medicines;

  /// [taken] listesinin ait olduğu gün (`2026-12-25`); başka günse geçersizdir.
  final String? takenDate;
  final List<String> taken;

  TimeWindow windowOf(Medicine m) => m.window ?? window;

  static String dayKey(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  List<String> takenOn(DateTime day) =>
      takenDate == dayKey(day) ? taken : const <String>[];

  List<String> pendingOn(DateTime day) {
    final done = takenOn(day).toSet();
    return <String>[
      for (final m in medicines)
        if (!done.contains(m.name)) m.name,
    ];
  }

  SlotPlan copyWith({
    TimeWindow? window,
    DateTime? windowSetAt,
    List<Medicine>? medicines,
    String? takenDate,
    List<String>? taken,
  }) => SlotPlan(
    window: window ?? this.window,
    windowSetAt: windowSetAt ?? this.windowSetAt,
    medicines: medicines ?? this.medicines,
    takenDate: takenDate ?? this.takenDate,
    taken: taken ?? this.taken,
  );
}

/// Üç vaktin tamamı. Android tarafı aynı JSON'u okuyarak alarm kurar
/// (`MedicationStore.kt`); alan adları iki tarafta aynı kalmalı.
class MedicationPlan {
  MedicationPlan([Map<DaySlot, SlotPlan>? slots])
    : slots = <DaySlot, SlotPlan>{
        for (final s in DaySlot.values)
          s:
              slots?[s] ??
              SlotPlan(window: TimeWindow(s.defaultStart, s.defaultEnd)),
      };

  final Map<DaySlot, SlotPlan> slots;

  SlotPlan operator [](DaySlot slot) => slots[slot]!;

  bool get isEmpty => slots.values.every((s) => s.medicines.isEmpty);

  MedicationPlan withSlot(DaySlot slot, SlotPlan plan) =>
      MedicationPlan(<DaySlot, SlotPlan>{...slots, slot: plan});

  String toJson() => jsonEncode(<String, Object?>{
    'v': 1,
    'slots': <String, Object?>{
      for (final e in slots.entries)
        e.key.name: <String, Object?>{
          'label': e.key.label,
          'start': e.value.window.start,
          'end': e.value.window.end,
          'windowSetAt': e.value.windowSetAt?.millisecondsSinceEpoch ?? 0,
          'meds': <Object?>[
            for (final m in e.value.medicines)
              <String, Object?>{
                'name': m.name,
                'addedAt': m.addedAt.millisecondsSinceEpoch,
                if (m.window != null) ...<String, Object?>{
                  'start': m.window!.start,
                  'end': m.window!.end,
                },
                'windowSetAt': m.windowSetAt?.millisecondsSinceEpoch ?? 0,
              },
          ],
          'takenDate': e.value.takenDate ?? '',
          'taken': e.value.taken,
        },
    },
  });

  /// Bozuk veride [FormatException] fırlatır: ilaç listesi sessizce boş
  /// sayılıp üzerine yazılmasın.
  static MedicationPlan fromJson(String? source) {
    if (source == null || source.trim().isEmpty) return MedicationPlan();
    try {
      final root = jsonDecode(source) as Map<String, dynamic>;
      final slots = root['slots'] as Map<String, dynamic>;
      DateTime? time(Object? ms) => ms is int && ms > 0
          ? DateTime.fromMillisecondsSinceEpoch(ms)
          : null;
      return MedicationPlan(<DaySlot, SlotPlan>{
        for (final s in DaySlot.values)
          if (slots[s.name] case final Map<String, dynamic> j)
            s: SlotPlan(
              window: TimeWindow(j['start'] as int, j['end'] as int),
              windowSetAt: time(j['windowSetAt']),
              medicines: <Medicine>[
                for (final m in j['meds'] as List<dynamic>)
                  Medicine(
                    name: (m as Map<String, dynamic>)['name'] as String,
                    addedAt: time(m['addedAt']) ?? DateTime(2000),
                    window: m['end'] is int
                        ? TimeWindow(m['start'] as int, m['end'] as int)
                        : null,
                    windowSetAt: time(m['windowSetAt']),
                  ),
              ],
              takenDate: j['takenDate'] as String?,
              taken: (j['taken'] as List<dynamic>).cast<String>(),
            ),
      });
    } catch (e) {
      throw FormatException('İlaç kaydı okunamadı: $e');
    }
  }
}
