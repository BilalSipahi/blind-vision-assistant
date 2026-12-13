package com.example.blindvision.reminder

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Calendar

class ReminderFeatureTest {

    @Test
    fun parseDailyMedicationCommand() {
        val result = TurkishReminderVoiceParser.parse("Her gün saat 9'da tansiyon ilacımı hatırlat")
        assertTrue(result is ReminderVoiceCommand.AddReminder)
        val item = (result as ReminderVoiceCommand.AddReminder).item
        assertEquals(ReminderType.MEDICATION, item.type)
        assertEquals(ReminderRepeat.DAILY, item.repeat)
        assertEquals(9, item.hour)
        assertEquals(0, item.minute)
        assertTrue(item.title.lowercase().contains("tansiyon"))
    }

    @Test
    fun parseEveningMedicationWithMinutes() {
        val result = TurkishReminderVoiceParser.parse("akşam saat 8 buçukta vitamin ilacımı hatırlat")
        assertTrue(result is ReminderVoiceCommand.AddReminder)
        val item = (result as ReminderVoiceCommand.AddReminder).item
        assertEquals(ReminderType.MEDICATION, item.type)
        assertEquals(20, item.hour)
        assertEquals(30, item.minute)
    }

    @Test
    fun parseWeeklyHospitalAppointment() {
        val result = TurkishReminderVoiceParser.parse("Her pazartesi saat 10:30'da Şehir Hastanesi randevusu")
        assertTrue(result is ReminderVoiceCommand.AddReminder)
        val item = (result as ReminderVoiceCommand.AddReminder).item
        assertEquals(ReminderType.APPOINTMENT, item.type)
        assertEquals(ReminderRepeat.WEEKLY, item.repeat)
        assertEquals(Calendar.MONDAY, item.dayOfWeek)
        assertEquals(10, item.hour)
        assertEquals(30, item.minute)
        assertNotNull(item.location)
    }

    @Test
    fun parseTomorrowAppointment() {
        val fixedNow = Calendar.getInstance().apply {
            set(2026, Calendar.DECEMBER, 13, 14, 0, 0)
            set(Calendar.MILLISECOND, 0)
        }.timeInMillis

        val result = TurkishReminderVoiceParser.parse("Yarın saat 14'te Devlet Hastanesi randevusu", fixedNow)
        assertTrue(result is ReminderVoiceCommand.AddReminder)
        val item = (result as ReminderVoiceCommand.AddReminder).item
        assertEquals(ReminderType.APPOINTMENT, item.type)
        assertEquals(ReminderRepeat.ONCE, item.repeat)
        assertEquals(14, item.hour)
        assertEquals(0, item.minute)
        assertNotNull(item.onceDateMillis)
    }

    @Test
    fun parseMarkTakenAndSnooze() {
        assertEquals(ReminderVoiceCommand.MarkTaken, TurkishReminderVoiceParser.parse("aldım"))
        assertEquals(ReminderVoiceCommand.MarkTaken, TurkishReminderVoiceParser.parse("ilacı içtim"))

        val snooze = TurkishReminderVoiceParser.parse("15 dakika ertele")
        assertTrue(snooze is ReminderVoiceCommand.Snooze)
        assertEquals(15, (snooze as ReminderVoiceCommand.Snooze).minutes)
    }

    @Test
    fun parseListDeleteAndNavigate() {
        assertEquals(ReminderVoiceCommand.ListReminders, TurkishReminderVoiceParser.parse("hatırlatmalarımı oku"))

        val delete = TurkishReminderVoiceParser.parse("tansiyon ilacını sil")
        assertTrue(delete is ReminderVoiceCommand.DeleteReminder)
        assertTrue((delete as ReminderVoiceCommand.DeleteReminder).query.contains("tansiyon"))

        val nav = TurkishReminderVoiceParser.parse("Şehir Hastanesine götür")
        assertTrue(nav is ReminderVoiceCommand.Navigate)
        assertNotNull((nav as ReminderVoiceCommand.Navigate).destinationQuery)
    }

    @Test
    fun computeNextTriggerMillisForDailyRollsOverWhenPassed() {
        val now = Calendar.getInstance().apply {
            set(2026, Calendar.DECEMBER, 13, 15, 0, 0)
            set(Calendar.MILLISECOND, 0)
        }.timeInMillis

        val item = ReminderItem(
            title = "Tansiyon",
            type = ReminderType.MEDICATION,
            repeat = ReminderRepeat.DAILY,
            hour = 9,
            minute = 30
        )

        val next = ReminderScheduleCalculator.computeNextTriggerMillis(item, now)
        assertNotNull(next)
        val cal = Calendar.getInstance().apply { timeInMillis = next!! }
        assertEquals(14, cal.get(Calendar.DAY_OF_MONTH))
        assertEquals(9, cal.get(Calendar.HOUR_OF_DAY))
        assertEquals(30, cal.get(Calendar.MINUTE))
    }

    @Test
    fun computeNextTriggerMillisForDisabledReturnsNull() {
        val item = ReminderItem(
            title = "Kapalı",
            type = ReminderType.MEDICATION,
            repeat = ReminderRepeat.DAILY,
            hour = 9,
            minute = 0,
            enabled = false
        )
        assertNull(ReminderScheduleCalculator.computeNextTriggerMillis(item))
    }

    @Test
    fun computeNextTriggerMillisForWeeklyPicksCorrectWeekday() {
        // Sunday 2026-12-13 12:00 -> next Monday is 2026-12-14
        val now = Calendar.getInstance().apply {
            set(2026, Calendar.DECEMBER, 13, 12, 0, 0)
            set(Calendar.MILLISECOND, 0)
        }.timeInMillis

        val item = ReminderItem(
            title = "Kontrol",
            type = ReminderType.APPOINTMENT,
            repeat = ReminderRepeat.WEEKLY,
            hour = 10,
            minute = 30,
            dayOfWeek = Calendar.MONDAY
        )

        val next = ReminderScheduleCalculator.computeNextTriggerMillis(item, now)
        assertNotNull(next)
        val cal = Calendar.getInstance().apply { timeInMillis = next!! }
        assertEquals(Calendar.MONDAY, cal.get(Calendar.DAY_OF_WEEK))
        assertEquals(14, cal.get(Calendar.DAY_OF_MONTH))
        assertEquals(10, cal.get(Calendar.HOUR_OF_DAY))
        assertEquals(30, cal.get(Calendar.MINUTE))
    }
}
