package com.example.blindvision

import android.app.KeyguardManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.media.ToneGenerator
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.VibrationEffect
import android.os.Vibrator
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.util.Log
import java.util.Locale

/**
 * İlaç alarmını çalan ön plan servisi: alarm sesi + Türkçe cümle, birkaç tur.
 *
 * Ses "alarm" kanalından çıkar: telefon sessizdeyken de duyulur ve Android
 * 17'nin arka plan ses kısıtı kesin alarm izni olan uygulamada buna izin verir.
 */
class MedicationAlarmService : Service() {

    companion object {
        private const val TAG = "IlacAlarmi"
        private const val CHANNEL_ID = "blindvision_medication"
        private const val NOTIFICATION_ID = 4201
        private const val MISSED_BASE_ID = 4210
        private const val ROUNDS = 4
        private const val TONE_MS = 3_000L
        private const val PAUSE_MS = 6_000L

        private val main = Handler(Looper.getMainLooper())

        @Volatile
        private var instance: MedicationAlarmService? = null

        /** Alarm başladı / sustu (Dart tarafına bildirmek için). */
        @Volatile
        var onRingingChanged: ((Boolean) -> Unit)? = null

        /** Alarm ekranı kapansın. */
        @Volatile
        var onFinished: (() -> Unit)? = null

        val ringingSlot: String? get() = instance?.slotKey

        fun start(context: Context, key: String) {
            val intent = Intent(context, MedicationAlarmService::class.java)
                .putExtra(MedicationAlarms.EXTRA_SLOT, key)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        /** Susturur; içilmediyse kurulmuş olan sonraki tekrar yine çalar. */
        fun silence() {
            main.post { instance?.finish(showMissed = true) }
        }

        fun taken(context: Context, key: String) {
            val saved = MedicationAlarms.markOverdueTaken(context, key, System.currentTimeMillis())
            if (!saved) return
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.cancel(MISSED_BASE_ID + MedicationAlarms.SLOT_KEYS.indexOf(key))
            main.post { instance?.confirmTaken() }
        }

        /** Uygulama içinden "içtim" denip bekleyen ilaç kalmadıysa alarm biter. */
        fun stopIfNothingDue(context: Context) {
            val now = System.currentTimeMillis()
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            MedicationAlarms.SLOT_KEYS.forEachIndexed { i, key ->
                if (MedicationAlarms.overdue(context, key, now).isEmpty()) {
                    manager.cancel(MISSED_BASE_ID + i)
                    if (ringingSlot == key) main.post { instance?.finish(showMissed = false) }
                }
            }
        }
    }

    private var slotKey: String? = null
    private var label = ""
    private var meds: List<String> = emptyList()
    private var round = 0
    private var finished = false
    private var confirming = false

    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var player: MediaPlayer? = null
    private var tone: ToneGenerator? = null
    private var wakeLock: PowerManager.WakeLock? = null

    private val alarmAttributes: AudioAttributes = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_ALARM)
        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
        .build()

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val key = intent?.getStringExtra(MedicationAlarms.EXTRA_SLOT)
        // Android, startForeground çağrılmazsa uygulamayı kapatır: önce o yapılır.
        try {
            slotKey = key
            label = key?.let { MedicationAlarms.groups(this, it).firstOrNull()?.label } ?: ""
            meds = key?.let { MedicationAlarms.overdue(this, it, System.currentTimeMillis()) } ?: emptyList()
            val notification = buildNotification(ringing = true)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (e: Exception) {
            Log.e(TAG, "Ön plana geçilemedi", e)
            stopSelf()
            return START_NOT_STICKY
        }
        if (key == null || meds.isEmpty()) {
            stopSelf()
            return START_NOT_STICKY
        }
        instance = this
        finished = false
        confirming = false
        round = 0
        main.removeCallbacksAndMessages(null)
        wakeLock = wakeLock ?: (getSystemService(Context.POWER_SERVICE) as PowerManager)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "blindvision:ilac")
            .apply { setReferenceCounted(false) }
        wakeLock?.acquire(3 * 60_000L)
        onRingingChanged?.invoke(true)
        if (tts == null) startTts()
        playRound()
        return START_NOT_STICKY
    }

    private fun startTts() {
        tts = TextToSpeech(applicationContext) { status ->
            main.post {
                val engine = tts
                if (status != TextToSpeech.SUCCESS || engine == null) {
                    Log.w(TAG, "TTS açılamadı, yalnızca alarm sesi çalar")
                    return@post
                }
                engine.setAudioAttributes(alarmAttributes)
                val language = engine.setLanguage(Locale("tr", "TR"))
                ttsReady = language >= TextToSpeech.LANG_AVAILABLE
                engine.setSpeechRate(1.0f)
                engine.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                    override fun onStart(id: String?) = Unit
                    override fun onDone(id: String?) = onSpoken(id)

                    @Deprecated("Eski sürümler için")
                    override fun onError(id: String?) = onSpoken(id)
                })
            }
        }
    }

    private fun playRound() {
        if (finished) return
        if (round >= ROUNDS) {
            finish(showMissed = true)
            return
        }
        round++
        startTone()
        vibrate()
        main.postDelayed({
            stopTone()
            // Konuşma bitiş olayı gelmezse tur yine de ilerler.
            main.postDelayed(nextRound, 25_000L)
            if (!speak(sentence(), "round")) onSpoken("round")
        }, TONE_MS)
    }

    private val nextRound = Runnable { playRound() }

    private fun onSpoken(id: String?) {
        main.post {
            if (id == "taken") {
                finish(showMissed = false)
            } else if (!finished && !confirming) {
                main.removeCallbacks(nextRound)
                main.postDelayed(nextRound, PAUSE_MS)
            }
        }
    }

    private fun speak(text: String, id: String): Boolean {
        if (!ttsReady) return false
        return tts?.speak(text, TextToSpeech.QUEUE_FLUSH, Bundle(), id) == TextToSpeech.SUCCESS
    }

    /**
     * "Henüz söylemedin": kullanıcı içip söylemeyi unutmuş olabilir; ikinci kez
     * içmeye yönlendiren bir cümle kurulmaz.
     */
    private fun sentence(): String {
        val how = when {
            MainActivity.isVisible ->
                "İçtiysen ekrana uzun bas ve içtim de. Susturmak için bir kez dokun."
            canShowFullScreen() ->
                "İçtiysen ekrana iki saniye basılı tut. Susturmak için bir kez dokun."
            else -> "İçtiysen Blind Vision'ı aç ve içtim de."
        }
        return "İlaç hatırlatması. $label ilacını içtiğini henüz söylemedin: ${meds.joinToString(", ")}. $how"
    }

    private fun canShowFullScreen(): Boolean {
        val keyguard = getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager
        val power = getSystemService(Context.POWER_SERVICE) as PowerManager
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (!MedicationAlarmActivity.isShown && !keyguard.isKeyguardLocked && power.isInteractive) return false
        return MedicationAlarmActivity.isShown ||
            Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE ||
            manager.canUseFullScreenIntent()
    }

    private fun startTone() {
        stopTone()
        try {
            val uri = RingtoneManager.getActualDefaultRingtoneUri(this, RingtoneManager.TYPE_ALARM)
                ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
            player = MediaPlayer().apply {
                setAudioAttributes(alarmAttributes)
                setDataSource(this@MedicationAlarmService, uri)
                isLooping = true
                prepare()
                start()
            }
        } catch (e: Exception) {
            Log.w(TAG, "Alarm sesi açılamadı, bip çalınıyor", e)
            player?.release()
            player = null
            try {
                tone = ToneGenerator(AudioManager.STREAM_ALARM, ToneGenerator.MAX_VOLUME)
                    .apply { startTone(ToneGenerator.TONE_CDMA_ALERT_CALL_GUARD, TONE_MS.toInt()) }
            } catch (e: RuntimeException) {
                Log.e(TAG, "Bip de çalınamadı", e)
            }
        }
    }

    private fun stopTone() {
        player?.let {
            try {
                it.stop()
            } catch (_: IllegalStateException) {
            }
            it.release()
        }
        player = null
        tone?.release()
        tone = null
    }

    private fun vibrate() {
        @Suppress("DEPRECATION")
        val vibrator = getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator ?: return
        val pattern = longArrayOf(0, 500, 300, 500, 300, 500)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            vibrator.vibrate(VibrationEffect.createWaveform(pattern, -1), alarmAttributes)
        } else {
            @Suppress("DEPRECATION")
            vibrator.vibrate(pattern, -1)
        }
    }

    /** "İçtim" ekran veya bildirimden geldi: sesli onay verip kapanır. */
    private fun confirmTaken() {
        if (finished) return
        confirming = true
        main.removeCallbacksAndMessages(null)
        stopTone()
        val said = speak(
            "${meds.joinToString(", ")}, içildi olarak kaydedildi. Yanlışsa Blind Vision'ı aç ve içmedim de.",
            "taken",
        )
        if (said) main.postDelayed({ finish(showMissed = false) }, 12_000L) else finish(showMissed = false)
    }

    private fun finish(showMissed: Boolean) {
        if (finished) return
        finished = true
        main.removeCallbacksAndMessages(null)
        stopTone()
        tts?.stop()
        if (showMissed) {
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.notify(
                MISSED_BASE_ID + MedicationAlarms.SLOT_KEYS.indexOf(slotKey),
                buildNotification(ringing = false),
            )
        }
        stopSelf()
    }

    override fun onDestroy() {
        finished = true
        if (instance === this) {
            instance = null
            main.removeCallbacksAndMessages(null)
            onRingingChanged?.invoke(false)
            onFinished?.invoke()
        }
        stopTone()
        tts?.shutdown()
        tts = null
        wakeLock?.let { if (it.isHeld) it.release() }
        super.onDestroy()
    }

    private fun buildNotification(ringing: Boolean): Notification {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            manager.getNotificationChannel(CHANNEL_ID) == null
        ) {
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "İlaç alarmı", NotificationManager.IMPORTANCE_HIGH).apply {
                    description = "İlaç saatinde içtim denmezse sesli uyarır."
                    // Sesi ve titreşimi servis kendisi çalar.
                    setSound(null, null)
                    enableVibration(false)
                    lockscreenVisibility = Notification.VISIBILITY_PRIVATE
                },
            )
        }
        val key = slotKey ?: ""
        val index = MedicationAlarms.SLOT_KEYS.indexOf(key)
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        fun action(name: String, code: Int): PendingIntent = PendingIntent.getBroadcast(
            this,
            code * 10 + index,
            Intent(this, MedicationAlarmReceiver::class.java)
                .setAction(name)
                .putExtra(MedicationAlarms.EXTRA_SLOT, key),
            flags,
        )
        val screen = PendingIntent.getActivity(
            this,
            200 + index,
            Intent(this, if (ringing) MedicationAlarmActivity::class.java else MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                .putExtra(MedicationAlarms.EXTRA_SLOT, key),
            flags,
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this).setPriority(Notification.PRIORITY_MAX)
        }
        builder
            .setContentTitle("$label ilacını içtin mi?")
            .setContentText(meds.joinToString(", "))
            .setSmallIcon(applicationInfo.icon)
            .setCategory(Notification.CATEGORY_ALARM)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setContentIntent(screen)
            .setAutoCancel(!ringing)
            .setOngoing(ringing)
        @Suppress("DEPRECATION")
        builder.addAction(Notification.Action.Builder(0, "İçtim", action(MedicationAlarmReceiver.ACTION_TAKEN, 1)).build())
        if (ringing) {
            @Suppress("DEPRECATION")
            builder.addAction(Notification.Action.Builder(0, "Sustur", action(MedicationAlarmReceiver.ACTION_SILENCE, 2)).build())
            builder.setFullScreenIntent(screen, true)
        }
        return builder.build()
    }
}
