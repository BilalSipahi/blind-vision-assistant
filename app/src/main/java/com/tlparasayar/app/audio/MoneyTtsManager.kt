package com.tlparasayar.app.audio

import android.content.Context
import android.os.SystemClock
import android.speech.tts.TextToSpeech
import java.util.Locale

/**
 * Manages Turkish (tr-TR) Text-to-Speech announcements with cooldown throttling.
 */
class MoneyTtsManager(context: Context) : TextToSpeech.OnInitListener {

    private var tts: TextToSpeech? = TextToSpeech(context.applicationContext, this)
    private var isInitialized = false
    private var lastSpokenAtMs = 0L

    @Volatile
    var isEnabled: Boolean = true

    override fun onInit(status: Int) {
        if (status == TextToSpeech.SUCCESS) {
            val trLocale = Locale("tr", "TR")
            val result = tts?.setLanguage(trLocale)
            isInitialized = result != TextToSpeech.LANG_MISSING_DATA &&
                result != TextToSpeech.LANG_NOT_SUPPORTED
            if (isInitialized) {
                tts?.setSpeechRate(1.05f)
            }
        } else {
            isInitialized = false
        }
    }

    fun speakTotal(text: String, forceManual: Boolean = false) {
        if (!isEnabled || !isInitialized) return

        val now = SystemClock.elapsedRealtime()
        val cooldown = if (forceManual) MANUAL_COOLDOWN_MS else AUTO_COOLDOWN_MS
        if (now - lastSpokenAtMs < cooldown) return

        lastSpokenAtMs = now
        tts?.speak(text, TextToSpeech.QUEUE_FLUSH, null, "tl_total_$now")
    }

    fun stop() {
        tts?.stop()
    }

    fun shutdown() {
        tts?.stop()
        tts?.shutdown()
        tts = null
        isInitialized = false
    }

    companion object {
        private const val AUTO_COOLDOWN_MS = 1800L
        private const val MANUAL_COOLDOWN_MS = 450L
    }
}
