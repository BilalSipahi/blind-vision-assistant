import '../../../core/models/app_mode.dart';
import '../../../services/audio/binaural_synthesizer.dart' show Earcon;
import '../mode_controller.dart';

/// Hatırlatıcı: sabah, öğle ve akşam ilaçları (`features/reminder/`).
///
/// Kamera karesi işlenmez; kayıt sesle yapılır, alarmı Android çalar.
class ReminderMode extends ModeController {
  ReminderMode(super.services, super.host);

  @override
  AppMode get mode => AppMode.reminder;

  @override
  Earcon get earcon => Earcon.modeReminder;

  @override
  String buildSummary() => services.medicationSummary();
}
