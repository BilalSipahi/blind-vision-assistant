package com.example.blindvision.tts

import android.content.Context
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import com.example.blindvision.decision.NavigationDecision
import com.example.blindvision.detector.DetectorFilterConfig
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap

/**
 * Abstraction over the speech synthesis engine so [AccessibleTtsManager]'s Turkish formatting,
 * cooldown, and interruption rules can be unit-tested cleanly on the JVM.
 */
interface SpeechEngine {
    val isReady: Boolean
    val isSpeaking: Boolean
    fun speakFlush(text: String, utteranceId: String)
    fun setOnUtteranceFinishedListener(listener: ((String) -> Unit)?) {}
    fun stop()
    fun shutdown()
}

/**
 * Lifecycle-aware Turkish (`tr-TR`) accessible Text-to-Speech manager.
 *
 * - Maps every class in `app/src/main/assets/labels.txt` to concise, natural Turkish phrases.
 * - Prevents spam via a 3.5-second (`3500L` ms) cooldown per `(class, direction)` pair.
 * - Never bloats the speech queue: interrupts ongoing speech with `QUEUE_FLUSH` ONLY when a
 *   different, higher-priority obstacle arrives.
 * - Provides [speakImmediateSummary] to summarize the scene immediately without waiting for cooldown.
 */
class AccessibleTtsManager internal constructor(
    private val speechEngine: SpeechEngine,
    private val cooldownMs: Long = DEFAULT_COOLDOWN_MS,
    private val nowMsProvider: () -> Long = { System.currentTimeMillis() },
    customLabelToTurkish: Map<String, String> = emptyMap()
) : DefaultLifecycleObserver {

    constructor(
        context: Context,
        lifecycle: Lifecycle? = null,
        cooldownMs: Long = DEFAULT_COOLDOWN_MS,
        customLabelToTurkish: Map<String, String> = emptyMap()
    ) : this(
        speechEngine = AndroidTtsEngine(context.applicationContext),
        cooldownMs = cooldownMs,
        customLabelToTurkish = customLabelToTurkish
    ) {
        lifecycle?.addObserver(this)
    }

    val labelToTurkishMap: Map<String, String> = buildMap {
        putAll(DEFAULT_LABEL_TO_TURKISH_MAP)
        customLabelToTurkish.forEach { (raw, turkish) ->
            put(DetectorFilterConfig.normalizeClassName(raw), turkish)
        }
    }

    private val lastSpokenAtByKey = ConcurrentHashMap<String, Long>()
    private val pendingUtteranceCallbacks = ConcurrentHashMap<String, () -> Unit>()
    private val speechLock = Any()

    init {
        speechEngine.setOnUtteranceFinishedListener { utteranceId ->
            pendingUtteranceCallbacks.remove(utteranceId)?.invoke()
        }
    }

    @Volatile
    private var activeSpokenKey: String? = null

    @Volatile
    private var activeSpokenPriority: Float = Float.NEGATIVE_INFINITY

    @Volatile
    private var isMuted: Boolean = false

    fun isSpeakingNow(): Boolean = speechEngine.isSpeaking

    fun setMuted(muted: Boolean) {
        isMuted = muted
        if (muted) {
            stop()
        }
    }

    fun isMuted(): Boolean = isMuted

    fun translateLabel(rawLabel: String): String {
        val key = DetectorFilterConfig.normalizeClassName(rawLabel)
        return labelToTurkishMap[key] ?: rawLabel.trim()
    }

    fun formatDecisionPhrase(decision: NavigationDecision): String {
        val turkishName = translateLabel(decision.rawLabel)
        return "${decision.direction.labelTr} $turkishName"
    }

    /**
     * Announces a [NavigationDecision] according to cooldown and priority-interruption rules.
     *
     * @return the spoken Turkish phrase if speech was triggered, or `null` if suppressed.
     */
    fun announceDecision(decision: NavigationDecision): String? = synchronized(speechLock) {
        if (isMuted || !speechEngine.isReady) return null

        val key = buildCooldownKey(decision)
        val now = nowMsProvider()
        val lastSpoken = lastSpokenAtByKey[key]
        if (lastSpoken != null && (now - lastSpoken) < cooldownMs) {
            return null
        }

        val speakingNow = speechEngine.isSpeaking
        if (speakingNow) {
            val isDifferentObstacle = key != activeSpokenKey
            val isHigherPriority = decision.priorityScore > activeSpokenPriority
            if (!isDifferentObstacle || !isHigherPriority) {
                return null
            }
        }

        val phrase = formatDecisionPhrase(decision)
        lastSpokenAtByKey[key] = now
        activeSpokenKey = key
        activeSpokenPriority = decision.priorityScore

        speechEngine.speakFlush(phrase, "NAV_${now}")
        return phrase
    }

    /**
     * Immediately summarizes the most critical obstacles currently in the scene in a single
     * concise Turkish sentence, bypassing cooldown and interrupting ongoing speech.
     *
     * @return the spoken summary sentence if speech was triggered, or `null` if muted/not ready.
     */
    fun speakImmediateSummary(
        decisions: List<NavigationDecision>,
        maxItems: Int = 3,
        ignoreMute: Boolean = true
    ): String? = synchronized(speechLock) {
        if ((!ignoreMute && isMuted) || !speechEngine.isReady) return null

        val summary = buildSummarySentence(decisions, maxItems)
        val now = nowMsProvider()

        // Mark summarized obstacles as spoken so regular loop doesn't immediately repeat them
        decisions
            .distinctBy { buildCooldownKey(it) }
            .take(maxItems.coerceAtLeast(1))
            .forEach { decision ->
                lastSpokenAtByKey[buildCooldownKey(decision)] = now
            }

        activeSpokenKey = SUMMARY_KEY
        activeSpokenPriority = decisions.firstOrNull()?.priorityScore ?: 0f

        speechEngine.speakFlush(summary, "SUMMARY_${now}")
        return summary
    }

    fun buildSummarySentence(
        decisions: List<NavigationDecision>,
        maxItems: Int = 3
    ): String {
        val topUnique = decisions
            .sortedByDescending { it.priorityScore }
            .distinctBy { buildCooldownKey(it) }
            .take(maxItems.coerceAtLeast(1))

        if (topUnique.isEmpty()) {
            return "Önünüzde engel görünmüyor."
        }

        val phrases = topUnique.mapIndexed { index, decision ->
            val rawPhrase = formatDecisionPhrase(decision)
            if (index == 0) rawPhrase else rawPhrase.replaceFirstChar { it.lowercase(TR_LOCALE) }
        }

        return when (phrases.size) {
            1 -> "${phrases[0]}."
            2 -> "${phrases[0]} ve ${phrases[1]}."
            else -> "${phrases.dropLast(1).joinToString(", ")} ve ${phrases.last()}."
        }
    }

    fun speakSystemMessage(
        message: String,
        ignoreMute: Boolean = false,
        onFinished: (() -> Unit)? = null
    ) = synchronized(speechLock) {
        if ((!ignoreMute && isMuted) || !speechEngine.isReady || message.isBlank()) {
            onFinished?.invoke()
            return
        }
        val now = nowMsProvider()
        val utteranceId = "SYS_${now}_${System.nanoTime()}"
        activeSpokenKey = SYSTEM_KEY
        activeSpokenPriority = Float.POSITIVE_INFINITY
        if (onFinished != null) {
            pendingUtteranceCallbacks[utteranceId] = onFinished
        }
        speechEngine.speakFlush(message, utteranceId)
    }

    fun resetCooldowns() = synchronized(speechLock) {
        lastSpokenAtByKey.clear()
        activeSpokenKey = null
        activeSpokenPriority = Float.NEGATIVE_INFINITY
    }

    fun stop() = synchronized(speechLock) {
        pendingUtteranceCallbacks.clear()
        speechEngine.stop()
        activeSpokenKey = null
        activeSpokenPriority = Float.NEGATIVE_INFINITY
    }

    fun shutdown() = synchronized(speechLock) {
        pendingUtteranceCallbacks.clear()
        speechEngine.stop()
        speechEngine.shutdown()
        lastSpokenAtByKey.clear()
        activeSpokenKey = null
        activeSpokenPriority = Float.NEGATIVE_INFINITY
    }

    override fun onPause(owner: LifecycleOwner) {
        stop()
    }

    override fun onStop(owner: LifecycleOwner) {
        stop()
    }

    override fun onDestroy(owner: LifecycleOwner) {
        shutdown()
        owner.lifecycle.removeObserver(this)
    }

    private fun buildCooldownKey(decision: NavigationDecision): String =
        "${decision.normalizedLabel}|${decision.direction.name}"

    companion object {
        const val DEFAULT_COOLDOWN_MS = 3500L
        private const val SUMMARY_KEY = "__SUMMARY__"
        private const val SYSTEM_KEY = "__SYSTEM__"
        private val TR_LOCALE = Locale("tr", "TR")

        /**
         * Complete Turkish translation dictionary covering all 22 classes in
         * `app/src/main/assets/labels.txt`.
         */
        val DEFAULT_LABEL_TO_TURKISH_MAP: Map<String, String> = mapOf(
            "belokan kanan" to "sağa dönüş",
            "belokan kiri" to "sola dönüş",
            "genangan air" to "su birikintisi",
            "gerobak" to "el arabası",
            "hambatan" to "engel",
            "jalan rusak" to "bozuk yol",
            "kotak sampah" to "çöp kutusu",
            "kursi" to "sandalye",
            "lubang" to "çukur",
            "mobil" to "araba",
            "motor" to "motosiklet",
            "orang" to "insan",
            "pagar" to "çit",
            "palang gerbang" to "bariyer",
            "penghalang jalan" to "yol engeli",
            "pintu" to "kapı",
            "pohon" to "ağaç",
            "pot" to "saksı",
            "selokan" to "su kanalı",
            "tangga" to "merdiven",
            "tiang" to "direk",
            "zebra cross" to "yaya geçidi",
            "yaya_gecidi" to "yaya geçidi"
        )
    }
}

private class AndroidTtsEngine(context: Context) : SpeechEngine, TextToSpeech.OnInitListener {
    private val tts: TextToSpeech = TextToSpeech(context, this)

    @Volatile
    private var onUtteranceFinished: ((String) -> Unit)? = null

    @Volatile
    override var isReady: Boolean = false
        private set

    @Volatile
    private var speakingFlag: Boolean = false

    override fun setOnUtteranceFinishedListener(listener: ((String) -> Unit)?) {
        onUtteranceFinished = listener
    }

    override val isSpeaking: Boolean
        get() = speakingFlag || (isReady && try {
            tts.isSpeaking
        } catch (_: Exception) {
            false
        })

    override fun onInit(status: Int) {
        if (status == TextToSpeech.SUCCESS) {
            val turkishLocale = Locale("tr", "TR")
            val langResult = tts.setLanguage(turkishLocale)
            if (langResult != TextToSpeech.LANG_MISSING_DATA &&
                langResult != TextToSpeech.LANG_NOT_SUPPORTED
            ) {
                tts.setSpeechRate(1.05f)
            }
            tts.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                override fun onStart(utteranceId: String?) {
                    speakingFlag = true
                }

                override fun onDone(utteranceId: String?) {
                    speakingFlag = false
                    if (utteranceId != null) {
                        onUtteranceFinished?.invoke(utteranceId)
                    }
                }

                @Deprecated("Deprecated in Java")
                override fun onError(utteranceId: String?) {
                    speakingFlag = false
                    if (utteranceId != null) {
                        onUtteranceFinished?.invoke(utteranceId)
                    }
                }

                override fun onError(utteranceId: String?, errorCode: Int) {
                    speakingFlag = false
                    if (utteranceId != null) {
                        onUtteranceFinished?.invoke(utteranceId)
                    }
                }
            })
            isReady = true
        }
    }

    override fun speakFlush(text: String, utteranceId: String) {
        if (!isReady) return
        speakingFlag = true
        tts.speak(text, TextToSpeech.QUEUE_FLUSH, null, utteranceId)
    }

    override fun stop() {
        speakingFlag = false
        if (isReady) {
            try {
                tts.stop()
            } catch (_: Exception) {
            }
        }
    }

    override fun shutdown() {
        isReady = false
        speakingFlag = false
        try {
            tts.stop()
            tts.shutdown()
        } catch (_: Exception) {
        }
    }
}
