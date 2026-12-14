package com.example.blindvision.reminder

import java.util.Calendar
import java.util.Locale

enum class ReminderSessionStep {
    IDLE,
    AWAITING_CHOICE,
    AWAITING_TITLE,
    AWAITING_SCHEDULE,
    AWAITING_CONTINUE
}

sealed interface ReminderSessionOutcome {
    /** Ignore utterance (background noise while in standby). */
    data object Ignore : ReminderSessionOutcome

    /** Speak prompt and automatically listen for next reply (mode remains active). */
    data class SpeakAndListen(val prompt: String) : ReminderSessionOutcome

    /** Save reminder, speak confirmation, and ask if user wants to add another. */
    data class SaveAndAskContinue(
        val item: ReminderItem,
        val confirmationPrompt: String
    ) : ReminderSessionOutcome

    /** Execute a direct command (list, mark taken, snooze, navigate, delete). */
    data class ExecuteCommand(
        val command: ReminderVoiceCommand,
        val keepModeOpen: Boolean = false
    ) : ReminderSessionOutcome

    /** Exit reminder mode cleanly back to obstacle detection. */
    data class ExitMode(val farewellMessage: String) : ReminderSessionOutcome
}

/**
 * Pure JVM conversational state machine for 100% eyes-free Turkish voice reminder management.
 *
 * Supports:
 * - Wake-word activation from standby ("hatırlatıcı modu", "hatırlatıcı aç", "ilaç ekle", "randevu ekle")
 * - Direct one-shot voice commands ("her gün saat 9'da tansiyon ilacımı hatırlat", "hatırlatmalarımı oku", ...)
 * - Guided step-by-step voice flow (Type -> Name/Place -> Time/Repeat -> Confirm)
 */
class ReminderVoiceSession(
    private val nowProvider: () -> Long = { System.currentTimeMillis() }
) {
    private val trLocale = Locale("tr", "TR")

    var step: ReminderSessionStep = ReminderSessionStep.IDLE
        private set

    var draftType: ReminderType? = null
        private set

    var draftTitle: String? = null
        private set

    private var consecutiveMisses: Int = 0

    val isActive: Boolean
        get() = step != ReminderSessionStep.IDLE

    fun openManually(): ReminderSessionOutcome.SpeakAndListen {
        resetDraft()
        step = ReminderSessionStep.AWAITING_CHOICE
        return ReminderSessionOutcome.SpeakAndListen(
            "Hatırlatıcı modu açıldı. İlaç mı, randevu mu eklemek istersiniz? " +
                "İsterseniz doğrudan saat ve adını birlikte de söyleyebilirsiniz."
        )
    }

    fun closeManually(): ReminderSessionOutcome.ExitMode {
        resetAll()
        return ReminderSessionOutcome.ExitMode("Hatırlatıcı modu kapatıldı.")
    }

    fun onListeningMiss(): ReminderSessionOutcome {
        if (!isActive) return ReminderSessionOutcome.Ignore
        consecutiveMisses += 1
        if (consecutiveMisses >= 2) {
            resetAll()
            return ReminderSessionOutcome.ExitMode(
                "Ses alınamadı, hatırlatıcı modu kapatıldı. Tekrar açmak için hatırlatıcı modu deyin."
            )
        }
        return ReminderSessionOutcome.SpeakAndListen(
            "Sizi duyamadım, tekrar söyler misiniz? Çıkmak için iptal diyebilirsiniz."
        )
    }

    fun onSpokenText(rawText: String): ReminderSessionOutcome {
        val trimmed = rawText.trim()
        if (trimmed.isEmpty()) return onListeningMiss()

        val norm = TurkishReminderVoiceParser.normalize(trimmed)
        consecutiveMisses = 0

        // 1. Standby (IDLE): only wake up on explicit wake phrases or valid reminder commands
        if (step == ReminderSessionStep.IDLE) {
            return handleStandbyUtterance(trimmed, norm)
        }

        // 2. Global exit words while inside Reminder Mode
        if (isExitWord(norm)) {
            resetAll()
            return ReminderSessionOutcome.ExitMode("Hatırlatıcı modu kapatıldı, engel takibine dönüldü.")
        }

        // 3. Global help
        if (norm.contains("yardim") || norm.contains("ne diyebilirim")) {
            return ReminderSessionOutcome.SpeakAndListen(
                "İlaç veya randevu diyerek adım adım ekleyebilir, " +
                    "hatırlatmalarımı oku diyebilir veya çıkmak için iptal diyebilirsiniz."
            )
        }

        // 4. Direct complete one-shot add command works from choice/continue steps
        // (Do NOT intercept AWAITING_TITLE or AWAITING_SCHEDULE so draftType/draftTitle are preserved!)
        val parsedDirect = TurkishReminderVoiceParser.parse(trimmed, nowProvider())
        if (parsedDirect is ReminderVoiceCommand.AddReminder &&
            (step == ReminderSessionStep.AWAITING_CHOICE || step == ReminderSessionStep.AWAITING_CONTINUE)
        ) {
            step = ReminderSessionStep.AWAITING_CONTINUE
            draftType = null
            draftTitle = null
            return ReminderSessionOutcome.SaveAndAskContinue(
                item = parsedDirect.item,
                confirmationPrompt = "Kaydedildi: ${parsedDirect.item.spokenDescription()}. " +
                    "Başka bir hatırlatıcı eklemek ister misiniz? Evet veya hayır deyin."
            )
        }

        // 5. Direct list/delete/navigate/mark-taken/snooze/sos inside mode
        if (parsedDirect is ReminderVoiceCommand.ListReminders ||
            parsedDirect is ReminderVoiceCommand.DeleteReminder ||
            parsedDirect is ReminderVoiceCommand.Navigate ||
            parsedDirect is ReminderVoiceCommand.MarkTaken ||
            parsedDirect is ReminderVoiceCommand.Snooze ||
            parsedDirect is ReminderVoiceCommand.TriggerSos ||
            parsedDirect is ReminderVoiceCommand.CancelSos
        ) {
            val keepOpen = parsedDirect is ReminderVoiceCommand.ListReminders ||
                parsedDirect is ReminderVoiceCommand.DeleteReminder
            if (!keepOpen) {
                resetAll()
            } else {
                step = ReminderSessionStep.AWAITING_CHOICE
            }
            return ReminderSessionOutcome.ExecuteCommand(parsedDirect, keepModeOpen = keepOpen)
        }

        // 6. Step-by-step guided conversation
        return when (step) {
            ReminderSessionStep.AWAITING_CHOICE -> handleChoiceStep(norm)
            ReminderSessionStep.AWAITING_TITLE -> handleTitleStep(trimmed, norm)
            ReminderSessionStep.AWAITING_SCHEDULE -> handleScheduleStep(norm)
            ReminderSessionStep.AWAITING_CONTINUE -> handleContinueStep(norm)
            ReminderSessionStep.IDLE -> ReminderSessionOutcome.Ignore
        }
    }

    private fun handleStandbyUtterance(raw: String, norm: String): ReminderSessionOutcome {
        // Explicit wake phrases for specific types
        if ((norm.contains("ilac") && (norm.contains("ekle") || norm.contains("mod") || norm.contains("kur") || norm.contains("hatirlatma"))) &&
            TurkishReminderVoiceParser.extractTime(norm) == null
        ) {
            resetDraft()
            draftType = ReminderType.MEDICATION
            step = ReminderSessionStep.AWAITING_TITLE
            return ReminderSessionOutcome.SpeakAndListen(
                "İlaç hatırlatıcı modu açıldı. Hangi ilacı ekleyelim? İlacın adını söyleyin."
            )
        }

        if ((norm.contains("randevu") && (norm.contains("ekle") || norm.contains("mod") || norm.contains("kur") || norm.contains("hatirlatma"))) &&
            TurkishReminderVoiceParser.extractTime(norm) == null
        ) {
            resetDraft()
            draftType = ReminderType.APPOINTMENT
            step = ReminderSessionStep.AWAITING_TITLE
            return ReminderSessionOutcome.SpeakAndListen(
                "Randevu hatırlatıcı modu açıldı. Hangi hastane veya randevuyu ekleyelim?"
            )
        }

        // General wake phrase ("hatırlatıcı modu", "hatırlatıcı aç", "hatırlatıcı")
        if (isWakePhrase(norm)) {
            return openManually()
        }

        // Check if user directly spoke a full reminder command without wake word
        val direct = TurkishReminderVoiceParser.parse(raw, nowProvider())
        return when (direct) {
            is ReminderVoiceCommand.AddReminder -> {
                step = ReminderSessionStep.AWAITING_CONTINUE
                ReminderSessionOutcome.SaveAndAskContinue(
                    item = direct.item,
                    confirmationPrompt = "Kaydedildi: ${direct.item.spokenDescription()}. " +
                        "Başka bir hatırlatıcı eklemek ister misiniz?"
                )
            }
            is ReminderVoiceCommand.ListReminders,
            is ReminderVoiceCommand.MarkTaken,
            is ReminderVoiceCommand.Snooze,
            is ReminderVoiceCommand.Navigate,
            is ReminderVoiceCommand.DeleteReminder,
            is ReminderVoiceCommand.TriggerSos,
            is ReminderVoiceCommand.CancelSos -> {
                ReminderSessionOutcome.ExecuteCommand(direct, keepModeOpen = false)
            }
            else -> ReminderSessionOutcome.Ignore
        }
    }

    private fun handleChoiceStep(norm: String): ReminderSessionOutcome {
        return when {
            norm.contains("ilac") || norm.contains("hap") || norm.contains("vitamin") -> {
                draftType = ReminderType.MEDICATION
                step = ReminderSessionStep.AWAITING_TITLE
                ReminderSessionOutcome.SpeakAndListen("Hangi ilacı hatırlatayım? İlacın adını söyleyin.")
            }
            norm.contains("randevu") || norm.contains("hastane") || norm.contains("doktor") || norm.contains("yer") -> {
                draftType = ReminderType.APPOINTMENT
                step = ReminderSessionStep.AWAITING_TITLE
                ReminderSessionOutcome.SpeakAndListen("Randevunun adını veya gideceğiniz hastaneyi söyleyin.")
            }
            else -> {
                ReminderSessionOutcome.SpeakAndListen(
                    "İlaç mı yoksa randevu mu eklemek istersiniz? Çıkmak için iptal diyebilirsiniz."
                )
            }
        }
    }

    private fun handleTitleStep(raw: String, norm: String): ReminderSessionOutcome {
        val type = draftType ?: ReminderType.MEDICATION
        val timeInSameSentence = TurkishReminderVoiceParser.extractTime(norm)
        if (timeInSameSentence != null) {
            // User gave both title and time in one go
            val parsed = TurkishReminderVoiceParser.parse(
                rawText = if (type == ReminderType.APPOINTMENT) "$raw randevusu" else "$raw ilacı",
                nowMillis = nowProvider()
            )
            if (parsed is ReminderVoiceCommand.AddReminder) {
                step = ReminderSessionStep.AWAITING_CONTINUE
                draftType = null
                draftTitle = null
                return ReminderSessionOutcome.SaveAndAskContinue(
                    item = parsed.item,
                    confirmationPrompt = "Kaydedildi: ${parsed.item.spokenDescription()}. " +
                        "Başka bir hatırlatıcı eklemek ister misiniz?"
                )
            }
        }

        val cleanedTitle = cleanSpokenTitle(raw)
        if (cleanedTitle.length < 2) {
            return ReminderSessionOutcome.SpeakAndListen(
                if (type == ReminderType.MEDICATION) "İlacın adını tekrar söyler misiniz?"
                else "Hastane veya randevu adını tekrar söyler misiniz?"
            )
        }

        draftTitle = cleanedTitle
        step = ReminderSessionStep.AWAITING_SCHEDULE
        val example = if (type == ReminderType.MEDICATION) {
            "Her gün saat 9 veya akşam 8 buçuk diyebilirsiniz."
        } else {
            "Her pazartesi saat 10:30 veya yarın saat 14 diyebilirsiniz."
        }
        return ReminderSessionOutcome.SpeakAndListen("$cleanedTitle. Saat kaçta hatırlatayım? $example")
    }

    private fun handleScheduleStep(norm: String): ReminderSessionOutcome {
        val type = draftType ?: ReminderType.MEDICATION
        val title = draftTitle ?: if (type == ReminderType.MEDICATION) "İlaç" else "Hastane Randevusu"

        val time = TurkishReminderVoiceParser.extractTime(norm)
            ?: extractBareHour(norm)
            ?: return ReminderSessionOutcome.SpeakAndListen(
                "Saati anlayamadım. Örneğin saat 9, 14:30 veya her pazartesi saat 10 diyebilirsiniz."
            )

        val dayOfWeek = extractDayOfWeek(norm)
        val isTomorrow = norm.contains("yarin")
        val isToday = norm.contains("bugun")
        val isDaily = norm.contains("her gun") || norm.contains("gunluk")
        val isWeekly = dayOfWeek != null && !isTomorrow && !isToday

        val repeat = when {
            isTomorrow || isToday -> ReminderRepeat.ONCE
            isWeekly -> ReminderRepeat.WEEKLY
            isDaily -> ReminderRepeat.DAILY
            type == ReminderType.MEDICATION -> ReminderRepeat.DAILY
            else -> ReminderRepeat.ONCE
        }

        val now = nowProvider()
        val onceDateMillis = when {
            repeat == ReminderRepeat.ONCE && isTomorrow -> Calendar.getInstance().apply {
                timeInMillis = now
                add(Calendar.DAY_OF_YEAR, 1)
            }.timeInMillis
            repeat == ReminderRepeat.ONCE && isToday -> now
            else -> null
        }

        val item = ReminderItem(
            title = title,
            type = type,
            repeat = repeat,
            hour = time.first,
            minute = time.second,
            dayOfWeek = if (repeat == ReminderRepeat.WEEKLY) dayOfWeek else null,
            onceDateMillis = onceDateMillis,
            location = if (type == ReminderType.APPOINTMENT) title else null,
            enabled = true
        )

        resetDraft()
        step = ReminderSessionStep.AWAITING_CONTINUE
        return ReminderSessionOutcome.SaveAndAskContinue(
            item = item,
            confirmationPrompt = "Kaydedildi: ${item.spokenDescription()}. " +
                "Başka bir hatırlatıcı eklemek ister misiniz? Evet veya hayır deyin."
        )
    }

    private fun handleContinueStep(norm: String): ReminderSessionOutcome {
        return when {
            norm.contains("evet") || norm.contains("ekle") || norm.contains("baska") || norm.contains("olur") || norm.contains("tamam") -> {
                step = ReminderSessionStep.AWAITING_CHOICE
                ReminderSessionOutcome.SpeakAndListen("İlaç mı yoksa randevu mu eklemek istersiniz?")
            }
            norm.contains("ilac") -> handleChoiceStep(norm)
            norm.contains("randevu") -> handleChoiceStep(norm)
            else -> {
                resetAll()
                ReminderSessionOutcome.ExitMode("Tamam, hatırlatıcı modu kapatıldı. Engel takibine devam ediliyor.")
            }
        }
    }

    private fun isWakePhrase(norm: String): Boolean {
        return norm.contains("hatirlatici mod") ||
            norm.contains("hatirlatma mod") ||
            norm.contains("hatirlatici ac") ||
            norm.contains("hatirlaticiyi ac") ||
            norm.contains("hatirlatici ekle") ||
            norm.contains("hatirlatma ekle") ||
            norm == "hatirlatici" ||
            norm == "hatirlatma" ||
            norm.contains("asistani ac")
    }

    private fun isExitWord(norm: String): Boolean {
        return norm == "iptal" ||
            norm == "kapat" ||
            norm == "cik" ||
            norm == "vazgec" ||
            norm == "yeter" ||
            norm.contains("modu kapat") ||
            norm.contains("hatirlaticiyi kapat") ||
            norm.contains("iptal et")
    }

    /** When specifically waiting for a time, accept a bare number like "9" or "14". */
    private fun extractBareHour(norm: String): Pair<Int, Int>? {
        val m = Regex("""\b([01]?\d|2[0-3])\b""").find(norm) ?: return null
        var hour = m.groupValues[1].toInt()
        if ((norm.contains("aksam") || norm.contains("gece")) && hour in 1..11) {
            hour += 12
        }
        return hour to 0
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

    private fun cleanSpokenTitle(raw: String): String {
        val cleaned = raw
            .replace(Regex("""(?iuU)\b(ilacımı|ilacimi|ilacım|ilacim|ilacı|ilaci|ilaç|ilac|randevumu|randevusu|randevum|randevu|olsun|ekle|hatırlat|hatirlat)\b"""), " ")
            .replace(Regex("""\s+"""), " ")
            .trim(' ', ',', '.', '-')
        if (cleaned.isEmpty()) return ""
        return cleaned.replaceFirstChar { ch ->
            if (ch.isLowerCase()) ch.titlecase(trLocale) else ch.toString()
        }
    }

    private fun resetDraft() {
        draftType = null
        draftTitle = null
        consecutiveMisses = 0
    }

    private fun resetAll() {
        step = ReminderSessionStep.IDLE
        resetDraft()
    }
}
