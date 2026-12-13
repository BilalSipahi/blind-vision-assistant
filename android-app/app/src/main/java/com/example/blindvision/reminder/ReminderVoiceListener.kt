package com.example.blindvision.reminder

import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer

/**
 * Main-thread-safe Turkish SpeechRecognizer controller that supports:
 * 1. Hands-free background wake-word standby ("hatırlatıcı modu", "ilaç ekle", "randevu ekle", ...)
 * 2. Active guided Reminder Mode listening (automatically triggered right after TTS finishes)
 *
 * Automatically defers listening whenever TTS is speaking so the mic never hears the app's own voice.
 */
class ReminderVoiceListener(
    private val context: Context,
    private val isTtsSpeaking: () -> Boolean,
    private val onListeningChanged: (isListening: Boolean, isActiveSession: Boolean) -> Unit,
    private val onResult: (text: String, isActiveSession: Boolean) -> Unit,
    private val onSessionMiss: () -> Unit,
    private val onHardError: (String) -> Unit
) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private var speechRecognizer: SpeechRecognizer? = null

    private var standbyEnabled: Boolean = false
    private var activeSessionMode: Boolean = false
    private var isPausedForSpeech: Boolean = false
    private var isCurrentlyListening: Boolean = false
    private var isDestroyed: Boolean = false

    private val restartRunnable = Runnable {
        if (!isDestroyed && !isPausedForSpeech && (standbyEnabled || activeSessionMode)) {
            startInternal(forActiveSession = activeSessionMode)
        }
    }

    fun isAvailable(): Boolean = SpeechRecognizer.isRecognitionAvailable(context)

    fun setStandbyEnabled(enabled: Boolean) {
        mainHandler.post {
            standbyEnabled = enabled
            if (enabled && !activeSessionMode && !isPausedForSpeech && !isDestroyed) {
                scheduleStart(delayMs = 500L)
            } else if (!enabled && !activeSessionMode) {
                cancelRecognizer()
            }
        }
    }

    /** Temporarily pause mic while the app is speaking TTS. */
    fun pauseForTts() {
        mainHandler.post {
            isPausedForSpeech = true
            mainHandler.removeCallbacks(restartRunnable)
            cancelRecognizer()
        }
    }

    /** Resume listening after TTS finishes; if [forActiveSession] is true, listens for the user's answer. */
    fun resumeAfterTts(forActiveSession: Boolean) {
        mainHandler.post {
            if (isDestroyed) return@post
            activeSessionMode = forActiveSession
            isPausedForSpeech = false
            if (forActiveSession || standbyEnabled) {
                scheduleStart(delayMs = if (forActiveSession) 250L else 600L)
            }
        }
    }

    /** Start an immediate active listening turn (e.g. triggered by Volume Down or Long Press). */
    fun startActiveListeningNow() {
        mainHandler.post {
            if (isDestroyed) return@post
            activeSessionMode = true
            isPausedForSpeech = false
            mainHandler.removeCallbacks(restartRunnable)
            startInternal(forActiveSession = true)
        }
    }

    fun exitActiveSession() {
        mainHandler.post {
            activeSessionMode = false
            if (!isPausedForSpeech && standbyEnabled && !isDestroyed) {
                scheduleStart(delayMs = 600L)
            } else {
                cancelRecognizer()
            }
        }
    }

    fun destroy() {
        mainHandler.post {
            isDestroyed = true
            standbyEnabled = false
            activeSessionMode = false
            mainHandler.removeCallbacks(restartRunnable)
            cancelRecognizer()
        }
    }

    private fun scheduleStart(delayMs: Long) {
        mainHandler.removeCallbacks(restartRunnable)
        mainHandler.postDelayed(restartRunnable, delayMs)
    }

    private fun startInternal(forActiveSession: Boolean) {
        if (isDestroyed || isPausedForSpeech) return
        if (!isAvailable()) {
            if (forActiveSession) {
                onHardError("Bu cihazda ses tanıma hizmeti kullanılamıyor.")
            }
            return
        }

        // Never open mic while TTS is speaking (prevents feedback loop)
        if (isTtsSpeaking()) {
            scheduleStart(delayMs = 450L)
            return
        }

        cancelRecognizer()

        val recognizer = try {
            SpeechRecognizer.createSpeechRecognizer(context)
        } catch (_: Exception) {
            if (forActiveSession) {
                onHardError("Ses tanıma başlatılamadı.")
            } else if (standbyEnabled) {
                scheduleStart(delayMs = 2000L)
            }
            return
        }

        speechRecognizer = recognizer
        recognizer.setRecognitionListener(object : RecognitionListener {
            override fun onReadyForSpeech(params: Bundle?) {
                isCurrentlyListening = true
                onListeningChanged(true, forActiveSession)
            }

            override fun onBeginningOfSpeech() {}
            override fun onRmsChanged(rmsdB: Float) {}
            override fun onBufferReceived(buffer: ByteArray?) {}

            override fun onEndOfSpeech() {
                isCurrentlyListening = false
                onListeningChanged(false, forActiveSession)
            }

            override fun onError(error: Int) {
                isCurrentlyListening = false
                onListeningChanged(false, forActiveSession)
                if (isDestroyed || isPausedForSpeech) return

                if (error == SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS) {
                    standbyEnabled = false
                    activeSessionMode = false
                    onHardError("Sesli hatırlatıcı için mikrofon izni gerekli.")
                    return
                }

                if (forActiveSession) {
                    when (error) {
                        SpeechRecognizer.ERROR_NO_MATCH,
                        SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> onSessionMiss()
                        SpeechRecognizer.ERROR_NETWORK,
                        SpeechRecognizer.ERROR_NETWORK_TIMEOUT -> {
                            activeSessionMode = false
                            onHardError("Ses tanıma için internet bağlantısı veya çevrimdışı Türkçe dil paketi gerekli.")
                        }
                        else -> onSessionMiss()
                    }
                } else if (standbyEnabled) {
                    // Silent, gentle retry in hands-free wake-word standby
                    val backoffMs = when (error) {
                        SpeechRecognizer.ERROR_NO_MATCH,
                        SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> 700L
                        SpeechRecognizer.ERROR_RECOGNIZER_BUSY,
                        SpeechRecognizer.ERROR_CLIENT -> 1500L
                        else -> 2500L
                    }
                    scheduleStart(delayMs = backoffMs)
                }
            }

            override fun onResults(results: Bundle?) {
                isCurrentlyListening = false
                onListeningChanged(false, forActiveSession)
                val matches = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                val text = matches?.firstOrNull()?.trim().orEmpty()

                if (text.isNotEmpty()) {
                    onResult(text, forActiveSession)
                } else if (forActiveSession) {
                    onSessionMiss()
                } else if (standbyEnabled && !isPausedForSpeech && !isDestroyed) {
                    scheduleStart(delayMs = 700L)
                }
            }

            override fun onPartialResults(partialResults: Bundle?) {}
            override fun onEvent(eventType: Int, params: Bundle?) {}
        })

        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, "tr-TR")
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_PREFERENCE, "tr-TR")
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
            if (forActiveSession) {
                putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS, 1800L)
                putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_POSSIBLY_COMPLETE_SILENCE_LENGTH_MILLIS, 1500L)
            }
        }

        try {
            recognizer.startListening(intent)
        } catch (_: Exception) {
            isCurrentlyListening = false
            onListeningChanged(false, forActiveSession)
            if (forActiveSession) {
                onSessionMiss()
            } else if (standbyEnabled) {
                scheduleStart(delayMs = 1800L)
            }
        }
    }

    private fun cancelRecognizer() {
        isCurrentlyListening = false
        onListeningChanged(false, activeSessionMode)
        try {
            speechRecognizer?.stopListening()
            speechRecognizer?.cancel()
            speechRecognizer?.destroy()
        } catch (_: Exception) {
        }
        speechRecognizer = null
    }
}
