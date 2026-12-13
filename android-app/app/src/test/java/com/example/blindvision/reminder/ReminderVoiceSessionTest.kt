package com.example.blindvision.reminder

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Calendar

class ReminderVoiceSessionTest {

    @Test
    fun standbyIgnoresRandomChatter() {
        val session = ReminderVoiceSession()
        val outcome = session.onSpokenText("bugün hava çok güzel görünüyor")
        assertEquals(ReminderSessionOutcome.Ignore, outcome)
        assertFalse(session.isActive)
    }

    @Test
    fun wakePhraseOpensModeAndGuidesMedicationStepByStep() {
        val session = ReminderVoiceSession()

        // 1. User says wake phrase hands-free
        val wake = session.onSpokenText("hatırlatıcı modu")
        assertTrue(wake is ReminderSessionOutcome.SpeakAndListen)
        assertTrue(session.isActive)
        assertEquals(ReminderSessionStep.AWAITING_CHOICE, session.step)

        // 2. User chooses medication
        val choice = session.onSpokenText("ilaç")
        assertTrue(choice is ReminderSessionOutcome.SpeakAndListen)
        assertEquals(ReminderSessionStep.AWAITING_TITLE, session.step)

        // 3. User says medication name
        val title = session.onSpokenText("Tansiyon ilacım")
        assertTrue(title is ReminderSessionOutcome.SpeakAndListen)
        assertEquals(ReminderSessionStep.AWAITING_SCHEDULE, session.step)

        // 4. User says schedule
        val saved = session.onSpokenText("her gün saat 9")
        assertTrue(saved is ReminderSessionOutcome.SaveAndAskContinue)
        val item = (saved as ReminderSessionOutcome.SaveAndAskContinue).item
        assertEquals(ReminderType.MEDICATION, item.type)
        assertEquals(ReminderRepeat.DAILY, item.repeat)
        assertEquals(9, item.hour)
        assertEquals(0, item.minute)
        assertEquals("Tansiyon", item.title)

        // 5. User says "hayır" -> exits back to obstacle detection
        val exit = session.onSpokenText("hayır")
        assertTrue(exit is ReminderSessionOutcome.ExitMode)
        assertFalse(session.isActive)
    }

    @Test
    fun specificWakePhraseForAppointmentSkipsChoiceStep() {
        val session = ReminderVoiceSession()

        val wake = session.onSpokenText("randevu ekle")
        assertTrue(wake is ReminderSessionOutcome.SpeakAndListen)
        assertEquals(ReminderSessionStep.AWAITING_TITLE, session.step)
        assertEquals(ReminderType.APPOINTMENT, session.draftType)

        val title = session.onSpokenText("Şehir Hastanesi")
        assertTrue(title is ReminderSessionOutcome.SpeakAndListen)
        assertEquals(ReminderSessionStep.AWAITING_SCHEDULE, session.step)

        val saved = session.onSpokenText("her pazartesi saat 10:30")
        assertTrue(saved is ReminderSessionOutcome.SaveAndAskContinue)
        val item = (saved as ReminderSessionOutcome.SaveAndAskContinue).item
        assertEquals(ReminderType.APPOINTMENT, item.type)
        assertEquals(ReminderRepeat.WEEKLY, item.repeat)
        assertEquals(Calendar.MONDAY, item.dayOfWeek)
        assertEquals(10, item.hour)
        assertEquals(30, item.minute)
        assertEquals("Şehir Hastanesi", item.location)
    }

    @Test
    fun cancelWordExitsFromAnyStep() {
        val session = ReminderVoiceSession()
        session.onSpokenText("hatırlatıcı aç")
        session.onSpokenText("ilaç")
        assertTrue(session.isActive)

        val exit = session.onSpokenText("iptal")
        assertTrue(exit is ReminderSessionOutcome.ExitMode)
        assertFalse(session.isActive)
        assertEquals(ReminderSessionStep.IDLE, session.step)
    }

    @Test
    fun twoConsecutiveSilencesAutoCloseMode() {
        val session = ReminderVoiceSession()
        session.openManually()

        val firstMiss = session.onListeningMiss()
        assertTrue(firstMiss is ReminderSessionOutcome.SpeakAndListen)
        assertTrue(session.isActive)

        val secondMiss = session.onListeningMiss()
        assertTrue(secondMiss is ReminderSessionOutcome.ExitMode)
        assertFalse(session.isActive)
    }
}
