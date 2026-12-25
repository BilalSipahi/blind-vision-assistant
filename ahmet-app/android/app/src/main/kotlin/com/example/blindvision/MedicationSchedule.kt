package com.example.blindvision

import java.util.Calendar
import java.util.TimeZone

/**
 * İlaç alarmının ne zaman çalacağını hesaplayan saf kurallar (Android'e bağlı değil).
 *
 * Bir vakitte farklı saatli ilaçlar olabilir: aynı saatte bitenler tek [Slot]
 * grubudur ve her grubun tekrar sayacı ayrıdır.
 *
 * Alarm, saat aralığı bittiğinde o gün içilmemiş ilaç varsa çalar;
 * "içtim" denmezse 10 dakika arayla toplam 3 kez tekrarlanır.
 */
object MedicationSchedule {
    const val MAX_RINGS = 3
    const val RETRY_MS = 10 * 60_000L

    /** Telefon kapalıyken kaçan alarm en çok bu kadar geç çalar. */
    const val LATE_LIMIT_MS = 3 * 60 * 60_000L
    private const val SOON_MS = 3_000L

    data class Med(val name: String, val addedAt: Long)

    data class Slot(
        val key: String,
        val label: String,
        val endMinute: Int,
        val windowSetAt: Long,
        val meds: List<Med>,
        val takenDate: String,
        val taken: Set<String>,
    )

    /** Bir vaktin bugünkü çalma geçmişi. */
    data class Rings(
        val date: String = "",
        val count: Int = 0,
        val lastAt: Long = 0,
        val deferUntil: Long = 0,
    )

    fun dayKey(millis: Long, zone: TimeZone = TimeZone.getDefault()): String {
        val c = Calendar.getInstance(zone).apply { timeInMillis = millis }
        return "%04d-%02d-%02d".format(
            java.util.Locale.ROOT,
            c.get(Calendar.YEAR),
            c.get(Calendar.MONTH) + 1,
            c.get(Calendar.DAY_OF_MONTH),
        )
    }

    fun windowEnd(slot: Slot, now: Long, plusDays: Int, zone: TimeZone = TimeZone.getDefault()): Long =
        Calendar.getInstance(zone).apply {
            timeInMillis = now
            add(Calendar.DAY_OF_YEAR, plusDays)
            set(Calendar.HOUR_OF_DAY, slot.endMinute / 60)
            set(Calendar.MINUTE, slot.endMinute % 60)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
        }.timeInMillis

    /** Bugün içilmesi gereken ama içildi denmemiş ilaçlar. */
    fun dueToday(slot: Slot, now: Long, zone: TimeZone = TimeZone.getDefault()): List<String> {
        val end = windowEnd(slot, now, 0, zone)
        val taken = if (slot.takenDate == dayKey(now, zone)) slot.taken else emptySet()
        return slot.meds
            .filter { it.name !in taken && maxOf(it.addedAt, slot.windowSetAt) <= end }
            .map { it.name }
    }

    /** Aralık bitti, içilmemiş ilaç var ve tekrar hakkı dolmadı mı? */
    fun shouldRing(slot: Slot, rings: Rings, now: Long, zone: TimeZone = TimeZone.getDefault()): Boolean {
        val late = now - windowEnd(slot, now, 0, zone)
        val count = if (rings.date == dayKey(now, zone)) rings.count else 0
        return late in 0 until LATE_LIMIT_MS && count < MAX_RINGS && dueToday(slot, now, zone).isNotEmpty()
    }

    /** Saati geçmiş, içildi denmemiş ilaçlar (saati gelmeyenler sayılmaz). */
    fun overdue(groups: List<Slot>, now: Long, zone: TimeZone = TimeZone.getDefault()): List<String> =
        groups.filter { windowEnd(it, now, 0, zone) <= now }.flatMap { dueToday(it, now, zone) }

    /** Sıradaki alarm anı; ilaç yoksa `null`. */
    fun nextTrigger(slot: Slot, rings: Rings, now: Long, zone: TimeZone = TimeZone.getDefault()): Long? {
        if (slot.meds.isEmpty()) return null
        val end = windowEnd(slot, now, 0, zone)
        if (end > now && dueToday(slot, now, zone).isNotEmpty()) return end
        if (shouldRing(slot, rings, now, zone)) {
            if (rings.date != dayKey(now, zone)) return now + SOON_MS
            if (rings.deferUntil > now) return rings.deferUntil
            if (rings.count == 0) return now + SOON_MS
            return maxOf(rings.lastAt + RETRY_MS, now + SOON_MS)
        }
        return windowEnd(slot, now, 1, zone)
    }
}
