package com.example.blindvision.reminder

import java.util.Calendar

object ReminderScheduleCalculator {

    const val DEFAULT_SNOOZE_MINUTES = 10

    fun computeNextTriggerMillis(
        reminder: ReminderItem,
        nowMillis: Long = System.currentTimeMillis()
    ): Long? {
        if (!reminder.enabled) return null

        val cal = Calendar.getInstance().apply {
            timeInMillis = nowMillis
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
        }

        return when (reminder.repeat) {
            ReminderRepeat.DAILY -> {
                cal.set(Calendar.HOUR_OF_DAY, reminder.hour.coerceIn(0, 23))
                cal.set(Calendar.MINUTE, reminder.minute.coerceIn(0, 59))
                if (cal.timeInMillis <= nowMillis) {
                    cal.add(Calendar.DAY_OF_YEAR, 1)
                }
                cal.timeInMillis
            }

            ReminderRepeat.WEEKLY -> {
                val targetDay = reminder.dayOfWeek ?: Calendar.MONDAY
                cal.set(Calendar.HOUR_OF_DAY, reminder.hour.coerceIn(0, 23))
                cal.set(Calendar.MINUTE, reminder.minute.coerceIn(0, 59))
                val currentDay = cal.get(Calendar.DAY_OF_WEEK)
                var daysAhead = (targetDay - currentDay + 7) % 7
                if (daysAhead == 0 && cal.timeInMillis <= nowMillis) {
                    daysAhead = 7
                }
                cal.add(Calendar.DAY_OF_YEAR, daysAhead)
                cal.timeInMillis
            }

            ReminderRepeat.ONCE -> {
                if (reminder.onceDateMillis != null) {
                    val target = Calendar.getInstance().apply {
                        timeInMillis = reminder.onceDateMillis
                        set(Calendar.HOUR_OF_DAY, reminder.hour.coerceIn(0, 23))
                        set(Calendar.MINUTE, reminder.minute.coerceIn(0, 59))
                        set(Calendar.SECOND, 0)
                        set(Calendar.MILLISECOND, 0)
                    }
                    if (target.timeInMillis <= nowMillis) null else target.timeInMillis
                } else {
                    cal.set(Calendar.HOUR_OF_DAY, reminder.hour.coerceIn(0, 23))
                    cal.set(Calendar.MINUTE, reminder.minute.coerceIn(0, 59))
                    if (cal.timeInMillis <= nowMillis) {
                        cal.add(Calendar.DAY_OF_YEAR, 1)
                    }
                    cal.timeInMillis
                }
            }
        }
    }

    fun computeSnoozeTriggerMillis(
        minutes: Int = DEFAULT_SNOOZE_MINUTES,
        nowMillis: Long = System.currentTimeMillis()
    ): Long = nowMillis + (minutes.coerceAtLeast(1) * 60_000L)

    fun dayOfWeekNameTr(dayOfWeek: Int): String = when (dayOfWeek) {
        Calendar.MONDAY -> "Pazartesi"
        Calendar.TUESDAY -> "Salı"
        Calendar.WEDNESDAY -> "Çarşamba"
        Calendar.THURSDAY -> "Perşembe"
        Calendar.FRIDAY -> "Cuma"
        Calendar.SATURDAY -> "Cumartesi"
        Calendar.SUNDAY -> "Pazar"
        else -> "Pazartesi"
    }

    fun monthNameTr(monthZeroBased: Int): String = when (monthZeroBased) {
        Calendar.JANUARY -> "Ocak"
        Calendar.FEBRUARY -> "Şubat"
        Calendar.MARCH -> "Mart"
        Calendar.APRIL -> "Nisan"
        Calendar.MAY -> "Mayıs"
        Calendar.JUNE -> "Haziran"
        Calendar.JULY -> "Temmuz"
        Calendar.AUGUST -> "Ağustos"
        Calendar.SEPTEMBER -> "Eylül"
        Calendar.OCTOBER -> "Ekim"
        Calendar.NOVEMBER -> "Kasım"
        Calendar.DECEMBER -> "Aralık"
        else -> ""
    }
}
