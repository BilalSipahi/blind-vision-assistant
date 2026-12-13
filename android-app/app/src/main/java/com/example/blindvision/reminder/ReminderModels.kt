package com.example.blindvision.reminder

import java.util.Calendar
import java.util.UUID

enum class ReminderType(val labelTr: String) {
    MEDICATION("İlaç"),
    APPOINTMENT("Randevu")
}

enum class ReminderRepeat(val labelTr: String) {
    ONCE("Tek seferlik"),
    DAILY("Her gün"),
    WEEKLY("Her hafta")
}

data class ReminderItem(
    val id: String = UUID.randomUUID().toString(),
    val title: String,
    val type: ReminderType,
    val repeat: ReminderRepeat,
    val hour: Int,
    val minute: Int,
    /** Calendar.SUNDAY (1) .. Calendar.SATURDAY (7), used when repeat == WEEKLY. */
    val dayOfWeek: Int? = null,
    /** Epoch millis for the specific date when repeat == ONCE (optional). */
    val onceDateMillis: Long? = null,
    /** Optional destination name/address for Google Maps walking navigation. */
    val location: String? = null,
    val enabled: Boolean = true,
    /** Last time user marked this reminder as taken/done. */
    val lastCompletedAtMillis: Long? = null
) {
    fun requestCode(): Int = id.hashCode() and 0x7FFFFFFF

    fun spokenDescription(): String {
        val timeText = "%02d:%02d".format(hour, minute)
        val scheduleText = when (repeat) {
            ReminderRepeat.DAILY -> "her gün saat $timeText"
            ReminderRepeat.WEEKLY -> {
                val dayName = ReminderScheduleCalculator.dayOfWeekNameTr(dayOfWeek ?: Calendar.MONDAY)
                "her $dayName saat $timeText"
            }
            ReminderRepeat.ONCE -> {
                if (onceDateMillis != null) {
                    val cal = Calendar.getInstance().apply { timeInMillis = onceDateMillis }
                    "${cal.get(Calendar.DAY_OF_MONTH)} ${ReminderScheduleCalculator.monthNameTr(cal.get(Calendar.MONTH))} saat $timeText"
                } else {
                    "saat $timeText"
                }
            }
        }
        val locationSuffix = if (!location.isNullOrBlank()) ", konum: $location" else ""
        return "${type.labelTr}: $title, $scheduleText$locationSuffix"
    }

    fun alarmAnnouncement(): String {
        val timeText = "%02d:%02d".format(hour, minute)
        return when (type) {
            ReminderType.MEDICATION ->
                "Saat $timeText. $title ilacınızı alma zamanı. Aldım ya da 10 dakika ertele diyebilirsiniz."
            ReminderType.APPOINTMENT -> {
                val loc = if (!location.isNullOrBlank()) " Yer: $location." else ""
                "Saat $timeText. $title randevunuzu hatırlatıyorum.$loc Götür diyerek Google Haritalar'da yürüyüş rotası açabilirsiniz."
            }
        }
    }

    fun shortScheduleLabel(): String {
        val timeText = "%02d:%02d".format(hour, minute)
        return when (repeat) {
            ReminderRepeat.DAILY -> "Her gün • $timeText"
            ReminderRepeat.WEEKLY -> {
                val day = ReminderScheduleCalculator.dayOfWeekNameTr(dayOfWeek ?: Calendar.MONDAY)
                "Her $day • $timeText"
            }
            ReminderRepeat.ONCE -> {
                if (onceDateMillis != null) {
                    val cal = Calendar.getInstance().apply { timeInMillis = onceDateMillis }
                    "${cal.get(Calendar.DAY_OF_MONTH)} ${ReminderScheduleCalculator.monthNameTr(cal.get(Calendar.MONTH))} • $timeText"
                } else {
                    "Tek seferlik • $timeText"
                }
            }
        }
    }
}
