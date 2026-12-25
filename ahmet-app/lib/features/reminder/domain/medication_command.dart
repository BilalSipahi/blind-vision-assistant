import 'medication_plan.dart';

/// Söylenen cümlenin ilaç hatırlatıcıdaki karşılığı.
sealed class MedicationCommand {
  const MedicationCommand();
}

/// "Sabah 8 ile 10 arası aspirin", "akşam tansiyon ilacı".
///
/// Vakit, ilaç veya aralıktan biri eksik olabilir ("aspirin", "sabah");
/// eksik parça kullanıcıya sorulur.
class SetMedication extends MedicationCommand {
  const SetMedication({
    this.slots = const <DaySlot>[],
    this.names = const <String>[],
    this.window,
    this.invalidWindow = false,
    this.edit = false,
  });

  final List<DaySlot> slots;
  final List<String> names;
  final TimeWindow? window;

  /// Saat söylendi ama geçerli bir aralık değil (ör. gece yarısını geçiyor).
  final bool invalidWindow;

  /// Kayıtlı ilacı değiştirme isteği: "saatini değiştir", "8 ile 9 arası yap",
  /// "akşama al". Yeni ilaç eklemek yerine kayıtlı olan güncellenir / taşınır.
  final bool edit;
}

/// "Vazgeç": yarım kalan kaydı bırakır.
class CancelEntry extends MedicationCommand {
  const CancelEntry();
}

/// "İçtim", "sabah ilacımı içtim", "aspirini içtim".
class MarkTaken extends MedicationCommand {
  const MarkTaken({this.slot, this.names = const <String>[]});
  final DaySlot? slot;
  final List<String> names;
}

/// "İçmedim": yanlış işaretlemeyi geri alır.
class UndoTaken extends MedicationCommand {
  const UndoTaken({this.slot});
  final DaySlot? slot;
}

/// "İlaçlarım neler", "sabah ilacımı içtim mi".
class ListMedications extends MedicationCommand {
  const ListMedications({
    this.slots = const <DaySlot>[],
    this.browse = false,
    this.everything = false,
  });
  final List<DaySlot> slots;

  /// "İlaçlarımı listele": vakit sorulur, ilaçlar numarayla okunur ve
  /// ardından değiştirilip silinebilir.
  final bool browse;

  /// Vakit sorusuna "hepsi" cevabı.
  final bool everything;
}

/// "Sabah aspirini sil", "akşam ilaçlarını sil", "bütün ilaçları sil".
class RemoveMedication extends MedicationCommand {
  const RemoveMedication({
    this.slots = const <DaySlot>[],
    this.names = const <String>[],
    this.everything = false,
  });
  final List<DaySlot> slots;
  final List<String> names;

  /// "Hepsini / bütün ilaçları" açıkça söylendi.
  final bool everything;
}
