package com.example.blindvision

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log

/**
 * Kamera + mikrofon tipli ön plan servisi.
 *
 * Ekran kilitlenince veya başka uygulamaya geçilince Android, kamera ve
 * mikrofonu yalnızca görünür bir ön plan servisi varsa kullanmaya izin verir.
 * Bu servis o sürede engel uyarılarının sürmesini sağlar; işi kendisi yapmaz,
 * yalnızca süreci ve izinleri ayakta tutar.
 *
 * Android 14+ kuralı: camera/microphone tipli servis yalnızca uygulama
 * görünürken ve izinler verilmişken başlatılabilir. Bu yüzden Dart tarafı
 * servisi uygulama ön plandayken başlatır.
 */
class GuidanceForegroundService : Service() {

    companion object {
        private const val TAG = "OnPlanServisi"
        private const val CHANNEL_ID = "blindvision_guidance"
        private const val NOTIFICATION_ID = 4101
        const val ACTION_STOP = "com.blindvision.action.STOP_GUIDANCE"
        private const val EXTRA_CAMERA = "camera"
        private const val EXTRA_MICROPHONE = "microphone"

        @Volatile
        var isRunning: Boolean = false
            private set(value) {
                if (field == value) return
                field = value
                onRunningChanged?.invoke(value)
            }

        /** Servis ön plana geçti / kapandı (ekranı açık tutma kararı için). */
        @Volatile
        var onRunningChanged: ((Boolean) -> Unit)? = null

        /** Kullanıcı bildirimdeki "Durdur" düğmesine bastığında çağrılır. */
        @Volatile
        var onStoppedByUser: (() -> Unit)? = null

        /** Başlatma isteği gönderildiyse `true`; sistem reddederse `false`. */
        /**
         * Yalnızca izni verilmiş türlerle başlatılmalı: Android 14+ izni olmayan
         * tür için SecurityException fırlatır.
         */
        fun start(context: Context, camera: Boolean, microphone: Boolean): Boolean {
            if (!camera && !microphone) return false
            return try {
                val intent = Intent(context, GuidanceForegroundService::class.java)
                    .putExtra(EXTRA_CAMERA, camera)
                    .putExtra(EXTRA_MICROPHONE, microphone)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
                true
            } catch (e: Exception) {
                // Android 12+: arka plandan başlatma yasak (ForegroundServiceStartNotAllowedException).
                Log.w(TAG, "Ön plan servisi başlatılamadı", e)
                false
            }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, GuidanceForegroundService::class.java))
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            Log.i(TAG, "Kullanıcı bildirimden durdurdu")
            stopSelf()
            onStoppedByUser?.invoke()
            return START_NOT_STICKY
        }
        try {
            val notification = buildNotification()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                var types = 0
                if (intent?.getBooleanExtra(EXTRA_CAMERA, true) != false) {
                    types = types or ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA
                }
                if (intent?.getBooleanExtra(EXTRA_MICROPHONE, true) != false) {
                    types = types or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
                }
                startForeground(NOTIFICATION_ID, notification, types)
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
            isRunning = true
        } catch (e: Exception) {
            // İzin yoksa veya uygulama görünür değilse SecurityException /
            // ForegroundServiceStartNotAllowedException gelir; servis kapanır.
            Log.w(TAG, "startForeground reddedildi", e)
            isRunning = false
            stopSelf()
        }
        // Süreç ölürse kendiliğinden yeniden başlamasın: kamera ancak uygulama görünürken açılabilir.
        return START_NOT_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        // Kullanıcı uygulamayı son uygulamalardan kaydırıp kapattı.
        stopSelf()
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        isRunning = false
        super.onDestroy()
    }

    private fun buildNotification(): Notification {
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            manager.getNotificationChannel(CHANNEL_ID) == null
        ) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Sesli rehberlik",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "BlindVision ekran kapalıyken engel uyarılarını sürdürür."
                setShowBadge(false)
            }
            manager.createNotificationChannel(channel)
        }

        val immutable = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_IMMUTABLE
        } else {
            0
        }
        val openApp = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or immutable,
        )
        val stopIntent = PendingIntent.getService(
            this,
            1,
            Intent(this, GuidanceForegroundService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_UPDATE_CURRENT or immutable,
        )

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        @Suppress("DEPRECATION")
        val stopAction = Notification.Action.Builder(0, "Durdur", stopIntent).build()
        return builder
            .setContentTitle("BlindVision sesli rehberlik açık")
            .setContentText("Kamera ve mikrofon engel uyarıları için kullanılıyor.")
            .setSmallIcon(applicationInfo.icon)
            .setOngoing(true)
            .setContentIntent(openApp)
            .addAction(stopAction)
            .build()
    }
}
