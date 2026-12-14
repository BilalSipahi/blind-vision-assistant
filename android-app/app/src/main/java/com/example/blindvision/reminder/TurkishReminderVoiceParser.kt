package com.example.blindvision.reminder

import java.util.Calendar
import java.util.Locale

sealed interface ReminderVoiceCommand {
    data class AddReminder(val item: ReminderItem) : ReminderVoiceCommand
    data object ListReminders : ReminderVoiceCommand
    data object MarkTaken : ReminderVoiceCommand
    data class Snooze(val minutes: Int = ReminderScheduleCalculator.DEFAULT_SNOOZE_MINUTES) : ReminderVoiceCommand
    data class Navigate(val destinationQuery: String?) : ReminderVoiceCommand
    data class DeleteReminder(val query: String) : ReminderVoiceCommand
    data object TriggerSos : ReminderVoiceCommand
    data object CancelSos : ReminderVoiceCommand
    data object Help : ReminderVoiceCommand
    data class Unknown(val rawText: String) : ReminderVoiceCommand
}

/**
 * Pure JVM Turkish voice command parser for medication reminders, weekly/one-time
 * appointments, snoozing, marking taken, deleting, listing, and Google Maps navigation.
 */
object TurkishReminderVoiceParser {

    private val TR_LOCALE = Locale("tr", "TR")

    fun parse(
        rawText: String,
        nowMillis: Long = System.currentTimeMillis()
    ): ReminderVoiceCommand {
        val trimmed = rawText.trim()
        if (trimmed.isEmpty()) return ReminderVoiceCommand.Unknown("")

        val norm = normalize(trimmed)

        // 0. Emergency SOS & Fall Cancel (highest priority!)
        if (isSosTriggerCommand(norm)) {
            return ReminderVoiceCommand.TriggerSos
        }
        if (isSosCancelCommand(norm)) {
            return ReminderVoiceCommand.CancelSos
        }

        // 1. Help
        if (norm.contains("yardim") || norm.contains("ne diyebilirim") || norm.contains("komutlar")) {
            return ReminderVoiceCommand.Help
        }

        // 2. Active reminder actions: Mark taken / done
        if (isMarkTakenCommand(norm)) {
            return ReminderVoiceCommand.MarkTaken
        }

        // 3. Snooze
        if (norm.contains("ertele") || norm.contains("sonra hatirlat") || norm.contains("birazdan hatirlat")) {
            val minutes = extractMinutes(norm) ?: ReminderScheduleCalculator.DEFAULT_SNOOZE_MINUTES
            return ReminderVoiceCommand.Snooze(minutes)
        }

        // 4. List reminders
        if (isListCommand(norm)) {
            return ReminderVoiceCommand.ListReminders
        }

        // 5. Delete reminder
        if (norm.contains("sil") || norm.contains("iptal et") || norm.contains("kaldir")) {
            val query = norm
                .replace(Regex("""\b(sil|iptal et|iptal|kaldir|hatirlatmayi|hatirlatmasini|randevuyu|randevumu|ilaci|ilacimi)\b"""), " ")
                .replace(Regex("""\s+"""), " ")
                .trim()
            return ReminderVoiceCommand.DeleteReminder(query)
        }

        // 6. Navigation ("götür", "yol tarifi")
        if (isNavigationCommand(norm)) {
            val dest = extractDestination(trimmed, norm)
            return ReminderVoiceCommand.Navigate(dest)
        }

        // 7. Add medication / appointment reminder
        val time = extractTime(norm)
        val dayOfWeek = extractDayOfWeek(norm)
        val isMedication = norm.contains("ilac") || norm.contains("hap") || norm.contains("vitamin") ||
            norm.contains("tablet") || norm.contains("surup") || norm.contains("damla") ||
            norm.contains("insulin") || norm.contains("tansiyon")
        val isAppointment = norm.contains("randevu") || norm.contains("hastane") ||
            norm.contains("doktor") || norm.contains("klinik") || norm.contains("eczane") ||
            norm.contains("kontrol") || norm.contains("muayene") || norm.contains("saglik ocagi") ||
            norm.contains("disci")

        if (time != null || isMedication || isAppointment || norm.contains("hatirlat")) {
            if (time == null) {
                return ReminderVoiceCommand.Unknown(trimmed)
            }

            val type = if (isAppointment && !isMedication) {
                ReminderType.APPOINTMENT
            } else {
                ReminderType.MEDICATION
            }

            val isTomorrow = norm.contains("yarin")
            val isToday = norm.contains("bugun")
            val isWeekly = dayOfWeek != null && (norm.contains("her ") || norm.contains("hafta") || !isTomorrow && !isToday)

            val repeat = when {
                isTomorrow || isToday -> ReminderRepeat.ONCE
                isWeekly -> ReminderRepeat.WEEKLY
                type == ReminderType.MEDICATION -> ReminderRepeat.DAILY
                dayOfWeek != null -> ReminderRepeat.WEEKLY
                else -> ReminderRepeat.ONCE
            }

            val onceDateMillis = if (repeat == ReminderRepeat.ONCE && isTomorrow) {
                Calendar.getInstance().apply {
                    timeInMillis = nowMillis
                    add(Calendar.DAY_OF_YEAR, 1)
                }.timeInMillis
            } else if (repeat == ReminderRepeat.ONCE && isToday) {
                nowMillis
            } else {
                null
            }

            val title = extractTitle(trimmed, type)
            val location = if (type == ReminderType.APPOINTMENT) title else null

            return ReminderVoiceCommand.AddReminder(
                ReminderItem(
                    title = title,
                    type = type,
                    repeat = repeat,
                    hour = time.first,
                    minute = time.second,
                    dayOfWeek = if (repeat == ReminderRepeat.WEEKLY) dayOfWeek else null,
                    onceDateMillis = onceDateMillis,
                    location = location,
                    enabled = true
                )
            )
        }

        return ReminderVoiceCommand.Unknown(trimmed)
    }

    fun isSosTriggerCommand(norm: String): Boolean {
        return norm.contains("acil durum") ||
            norm.contains("yardim cagir") ||
            norm.contains("yardim edin") ||
            norm.contains("imdat") ||
            norm.contains("dustum") ||
            norm == "sos" ||
            norm.startsWith("sos ") ||
            norm.endsWith(" sos")
    }

    fun isSosCancelCommand(norm: String): Boolean {
        return norm.contains("iyiyim") ||
            norm.contains("yanlis alarm") ||
            norm.contains("sorun yok") ||
            norm.contains("bir sey yok") ||
            norm.contains("bisey yok") ||
            norm.contains("alarmi iptal")
    }

    private fun isMarkTakenCommand(norm: String): Boolean {
        val exactWords = listOf("aldim", "ictim", "tamam", "yaptim", "tamamlandi", "bitti")
        return exactWords.any { word ->
            norm == word || norm.startsWith("$word ") || norm.endsWith(" $word") || norm.contains(" $word ")
        }
    }

    private fun isListCommand(norm: String): Boolean {
        return norm.contains("hatirlatmalarimi") ||
            norm.contains("hatirlatmalar") ||
            norm.contains("bugunku ilac") ||
            norm.contains("ilaclarimi oku") ||
            norm.contains("ilaclarim") ||
            norm.contains("randevularimi oku") ||
            norm.contains("randevularim") ||
            norm.contains("siradaki hatirlatma")
    }

    private fun isNavigationCommand(norm: String): Boolean {
        return (norm.contains("gotur") || norm.contains("yol tarifi") || norm.contains("haritada ac")) &&
            !norm.contains("hatirlat")
    }

    private fun extractDestination(raw: String, norm: String): String? {
        val regex = Regex("""(.+?)\s+(?:gotur|yol tarifi|haritada ac)""")
        val match = regex.find(norm)?.groupValues?.getOrNull(1)?.trim() ?: return null
        val cleaned = match
            .replace(Regex("""^(beni|bizi|oraya|randevuya|randevuma)\s*"""), "")
            .replace(Regex("""\b(hastaneye|hastanesine)\b""")) { m ->
                if (m.value == "hastanesine") "hastanesi" else "hastane"
            }
            .replace(Regex("""(e|a|ye|ya|ne|na)$"""), "")
            .trim()
        return cleaned.takeIf { it.length >= 2 }
    }

    private fun extractMinutes(norm: String): Int? {
        val match = Regex("""(\d{1,3})\s*(?:dakika|dk)""").find(norm)
        return match?.groupValues?.getOrNull(1)?.toIntOrNull()?.coerceIn(1, 180)
    }

    /**
     * Extracts (hour, minute) from patterns like:
     * - "09:30", "9.30", "21:00"
     * - "saat 9'da", "saat 14 te", "saat 9 bucukta"
     * - "sabah 8'de", "aksam 7'de"
     */
    internal fun extractTime(norm: String): Pair<Int, Int>? {
        val colonMatch = Regex("""\b([01]?\d|2[0-3])\s*[:.]\s*([0-5]\d)\b""").find(norm)
        if (colonMatch != null) {
            var hour = colonMatch.groupValues[1].toInt()
            val minute = colonMatch.groupValues[2].toInt()
            hour = adjustForTimeOfDay(hour, norm)
            return hour to minute
        }

        val halfMatch = Regex("""\b(?:saat\s+)?([01]?\d|2[0-3])\s*bucuk""").find(norm)
        if (halfMatch != null) {
            val hour = adjustForTimeOfDay(halfMatch.groupValues[1].toInt(), norm)
            return hour to 30
        }

        val quarterMatch = Regex("""\b(?:saat\s+)?([01]?\d|2[0-3])\s*ceyrek""").find(norm)
        if (quarterMatch != null) {
            val hour = adjustForTimeOfDay(quarterMatch.groupValues[1].toInt(), norm)
            return hour to 15
        }

        val hourWordMatch = Regex("""\bsaat\s+([01]?\d|2[0-3])\b""").find(norm)
        if (hourWordMatch != null) {
            val hour = adjustForTimeOfDay(hourWordMatch.groupValues[1].toInt(), norm)
            return hour to 0
        }

        val periodHourMatch = Regex("""\b(?:sabah|ogle|oglen|aksam|gece)\s+([01]?\d|2[0-3])\b""").find(norm)
        if (periodHourMatch != null) {
            val hour = adjustForTimeOfDay(periodHourMatch.groupValues[1].toInt(), norm)
            return hour to 0
        }

        return null
    }

    private fun adjustForTimeOfDay(rawHour: Int, norm: String): Int {
        if (rawHour in 13..23) return rawHour
        return when {
            (norm.contains("aksam") || norm.contains("gece")) && rawHour in 1..11 -> rawHour + 12
            norm.contains("ogleden sonra") && rawHour in 1..11 -> rawHour + 12
            else -> rawHour
        }
    }

    private fun extractDayOfWeek(norm: String): Int? = when {
        norm.contains("pazartesi") -> Calendar.MONDAY
        norm.contains("sali") -> Calendar.TUESDAY
        norm.contains("carsamba") -> Calendar.WEDNESDAY
        norm.contains("persembe") -> Calendar.THURSDAY
        norm.contains("cumartesi") -> Calendar.SATURDAY
        norm.contains("cuma") -> Calendar.FRIDAY
        norm.contains("pazar") -> Calendar.SUNDAY
        else -> null
    }

    private fun extractTitle(raw: String, type: ReminderType): String {
        var text = raw.trim()
        val noisePatterns = listOf(
            Regex("""(?iu)\b(her\s+gün|her\s+gun|her\s+hafta|her|yarın|yarin|bugün|bugun)\b"""),
            Regex("""(?iu)\b(pazartesi|salı|sali|çarşamba|carsamba|perşembe|persembe|cumartesi|cuma|pazar)(?:leri|ları|lari|günü|gunu)?\b"""),
            Regex("""(?iu)\b(?:saat\s+)?(?:[01]?\d|2[0-3])\s*[:.]\s*[0-5]\d(?:\s*'?[dt][ae])?\b"""),
            Regex("""(?iu)\b(?:saat\s+)?(?:[01]?\d|2[0-3])\s*(?:buçuk|bucuk|çeyrek|ceyrek)(?:ta|te)?\b"""),
            Regex("""(?iu)\bsaat\s+(?:[01]?\d|2[0-3])(?:\s*'?[dt][ae]|'?[dt]a|'?[dt]e)?\b"""),
            Regex("""(?iu)\b(sabah|öğle|ogle|öğlen|oglen|öğleden\s+sonra|ogleden\s+sonra|akşam|aksam|gece)\b"""),
            Regex("""(?iu)\b(hatırlat|hatirlat|hatırlatma\s+ekle|hatirlatma\s+ekle|ekle|kur|ayarla|alarm|var|olacak)\b"""),
            Regex("""(?iu)\b(ilacımı|ilacimi|ilacım|ilacim|ilaç|ilac|randevumu|randevum|randevusu|randevu)\b""")
        )
        noisePatterns.forEach { regex ->
            text = regex.replace(text, " ")
        }
        text = text
            .replace(Regex("""['’](?:da|de|ta|te)\b""", RegexOption.IGNORE_CASE), "")
            .replace(Regex("""\b(da|de|ta|te)\b""", RegexOption.IGNORE_CASE), " ")
            .replace(Regex("""\s+"""), " ")
            .trim(' ', ',', '.', '-', '\'', '’')

        if (text.length < 2) {
            return if (type == ReminderType.MEDICATION) "İlaç" else "Hastane Randevusu"
        }

        // Capitalize first letter nicely in Turkish locale
        return text.replaceFirstChar { ch ->
            if (ch.isLowerCase()) ch.titlecase(TR_LOCALE) else ch.toString()
        }
    }

    internal fun normalize(input: String): String {
        return input
            .lowercase(TR_LOCALE)
            .replace('ç', 'c')
            .replace('ğ', 'g')
            .replace('ı', 'i')
            .replace('ö', 'o')
            .replace('ş', 's')
            .replace('ü', 'u')
            .replace(Regex("""['’]"""), " ")
            .replace(Regex("""\s+"""), " ")
            .trim()
    }
}
