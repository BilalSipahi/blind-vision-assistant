package com.example.blindvision

import com.example.blindvision.MedicationSchedule.Med
import com.example.blindvision.MedicationSchedule.Rings
import com.example.blindvision.MedicationSchedule.Slot
import java.util.Calendar
import java.util.TimeZone
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MedicationScheduleTest {
    private val zone = TimeZone.getTimeZone("Europe/Istanbul")

    private fun at(day: Int, hour: Int, minute: Int = 0): Long =
        Calendar.getInstance(zone).apply {
            clear()
            set(2026, Calendar.DECEMBER, day, hour, minute, 0)
        }.timeInMillis

    private fun slot(
        vararg meds: Med = arrayOf(Med("aspirin", 0)),
        taken: Set<String> = emptySet(),
        takenDate: String = "2026-12-25",
        windowSetAt: Long = 0,
    ) = Slot("morning", "Sabah", 10 * 60, windowSetAt, meds.toList(), takenDate, taken)

    private fun next(slot: Slot, rings: Rings, now: Long) =
        MedicationSchedule.nextTrigger(slot, rings, now, zone)

    private fun rings(slot: Slot, rings: Rings, now: Long) =
        MedicationSchedule.shouldRing(slot, rings, now, zone)

    @Test
    fun `ilaç yoksa alarm yok`() = assertNull(next(slot(meds = emptyArray()), Rings(), at(25, 8)))

    @Test
    fun `aralık bitince çalar, önce çalmaz`() {
        assertEquals(at(25, 10), next(slot(), Rings(), at(25, 8)))
        assertFalse(rings(slot(), Rings(), at(25, 9, 59)))
        assertTrue(rings(slot(), Rings(), at(25, 10)))
    }

    @Test
    fun `içildiyse bugün çalmaz, yarına kurulur`() {
        val s = slot(taken = setOf("aspirin"))
        assertEquals(at(26, 10), next(s, Rings(), at(25, 8)))
        assertFalse(rings(s, Rings(), at(25, 10)))
    }

    @Test
    fun `dünkü içtim bugüne sayılmaz`() =
        assertTrue(rings(slot(taken = setOf("aspirin"), takenDate = "2026-12-24"), Rings(), at(25, 10)))

    @Test
    fun `iki ilaçtan biri içilmediyse yalnızca o hatırlatılır`() {
        val s = slot(Med("aspirin", 0), Med("vitamin", 0), taken = setOf("aspirin"))
        assertEquals(listOf("vitamin"), MedicationSchedule.dueToday(s, at(25, 10), zone))
    }

    @Test
    fun `10 dakika arayla en çok 3 kez çalar, sonra yarın`() {
        val once = Rings("2026-12-25", 1, at(25, 10))
        assertEquals(at(25, 10, 10), next(slot(), once, at(25, 10, 1)))
        assertTrue(rings(slot(), once, at(25, 10, 10)))
        val three = Rings("2026-12-25", 3, at(25, 10, 20))
        assertEquals(at(26, 10), next(slot(), three, at(25, 10, 21)))
        assertFalse(rings(slot(), three, at(25, 10, 30)))
        // Ertesi gün sayaç sıfırdan başlar.
        assertTrue(rings(slot(), three, at(26, 10)))
    }

    @Test
    fun `ertelenen alarm söylenen anda çalar`() {
        val deferred = Rings("2026-12-25", 0, at(25, 10), at(25, 10, 2))
        assertEquals(at(25, 10, 2), next(slot(), deferred, at(25, 10, 1)))
    }

    @Test
    fun `aralık bittikten sonra eklenen ilaç veya saat yarın başlar`() {
        val now = at(25, 12)
        assertEquals(at(26, 10), next(slot(Med("aspirin", at(25, 11))), Rings(), now))
        assertEquals(at(26, 10), next(slot(windowSetAt = at(25, 11)), Rings(), now))
    }

    @Test
    fun `saati gelmemiş ilaç, çalan alarma katılmaz`() {
        val early = slot(Med("aspirin", 0))
        val later = Slot("morning.660", "Sabah", 11 * 60, 0, listOf(Med("parol", 0)), "", emptySet())
        val groups = listOf(early, later)
        assertEquals(listOf("aspirin"), MedicationSchedule.overdue(groups, at(25, 10), zone))
        assertEquals(listOf("aspirin", "parol"), MedicationSchedule.overdue(groups, at(25, 11), zone))
        assertEquals(emptyList<String>(), MedicationSchedule.overdue(groups, at(25, 9), zone))
    }

    @Test
    fun `telefon kapalıyken kaçan alarm 3 saate kadar hemen çalar`() {
        assertEquals(at(25, 11) + 3_000, next(slot(), Rings(), at(25, 11)))
        assertEquals(at(26, 10), next(slot(), Rings(), at(25, 14)))
    }
}
