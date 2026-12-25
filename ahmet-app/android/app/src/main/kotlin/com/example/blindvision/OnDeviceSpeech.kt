package com.example.blindvision

import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionSupport
import android.speech.RecognitionSupportCallback
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer

/** Türkçe konuşmanın telefonun içinde tanınıp tanınamayacağını söyler. */
object OnDeviceSpeech {
    const val INSTALLED = "installed"
    const val DOWNLOADABLE = "downloadable"
    const val UNSUPPORTED = "unsupported"

    /** Tanıyıcı telefonda var, dil listesi öğrenilemedi. */
    const val UNKNOWN = "unknown"

    private const val TIMEOUT_MS = 1500L

    fun statusFor(installed: List<String>, supported: List<String>): String {
        fun List<String>.hasTurkish() = any { it.lowercase() == "tr" || it.lowercase().startsWith("tr-") }
        return when {
            installed.hasTurkish() -> INSTALLED
            supported.hasTurkish() -> DOWNLOADABLE
            else -> UNSUPPORTED
        }
    }

    /** Ana iş parçacığında çağrılır; [done] tam bir kez çağrılır. */
    fun status(context: Context, done: (String) -> Unit) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
            !SpeechRecognizer.isOnDeviceRecognitionAvailable(context)
        ) {
            done(UNSUPPORTED)
            return
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            done(UNKNOWN)
            return
        }
        val recognizer = SpeechRecognizer.createOnDeviceSpeechRecognizer(context)
        val handler = Handler(Looper.getMainLooper())
        var finished = false
        fun finish(status: String) {
            if (finished) return
            finished = true
            handler.removeCallbacksAndMessages(null)
            recognizer.destroy()
            done(status)
        }
        handler.postDelayed({ finish(UNKNOWN) }, TIMEOUT_MS)
        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
            .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            .putExtra(RecognizerIntent.EXTRA_LANGUAGE, "tr-TR")
        recognizer.checkRecognitionSupport(
            intent,
            context.mainExecutor,
            object : RecognitionSupportCallback {
                override fun onSupportResult(support: RecognitionSupport) =
                    finish(statusFor(support.installedOnDeviceLanguages, support.supportedOnDeviceLanguages))

                override fun onError(error: Int) = finish(UNKNOWN)
            },
        )
    }
}
