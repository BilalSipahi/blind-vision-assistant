package com.example.blindvision.reminder

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.RingtoneManager
import androidx.core.app.NotificationCompat
import com.example.blindvision.MainActivity

object ReminderNotificationHelper {

    const val CHANNEL_ID = "blindvision_reminders"
    private const val CHANNEL_NAME = "İlaç ve Randevu Hatırlatıcıları"
    private const val CHANNEL_DESCRIPTION = "İlaç saatleri ve haftalık/tek seferlik randevu uyarıları"

    fun ensureChannel(context: Context) {
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return

        val soundUri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
            ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
        val audioAttributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_ALARM)
            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
            .build()

        val channel = NotificationChannel(
            CHANNEL_ID,
            CHANNEL_NAME,
            NotificationManager.IMPORTANCE_HIGH
        ).apply {
            description = CHANNEL_DESCRIPTION
            enableVibration(true)
            vibrationPattern = longArrayOf(0, 400, 200, 400, 200, 600)
            setSound(soundUri, audioAttributes)
        }
        manager.createNotificationChannel(channel)
    }

    fun showReminderNotification(context: Context, reminder: ReminderItem) {
        ensureChannel(context)
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        val openAppIntent = Intent(context, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra(ReminderScheduler.EXTRA_REMINDER_ID, reminder.id)
        }
        val openPendingIntent = PendingIntent.getActivity(
            context,
            reminder.requestCode(),
            openAppIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val doneIntent = Intent(context, ReminderActionReceiver::class.java).apply {
            action = ReminderScheduler.ACTION_MARK_TAKEN
            putExtra(ReminderScheduler.EXTRA_REMINDER_ID, reminder.id)
        }
        val donePendingIntent = PendingIntent.getBroadcast(
            context,
            reminder.requestCode() + 2000,
            doneIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val snoozeIntent = Intent(context, ReminderActionReceiver::class.java).apply {
            action = ReminderScheduler.ACTION_SNOOZE
            putExtra(ReminderScheduler.EXTRA_REMINDER_ID, reminder.id)
            putExtra(ReminderScheduler.EXTRA_SNOOZE_MINUTES, ReminderScheduleCalculator.DEFAULT_SNOOZE_MINUTES)
        }
        val snoozePendingIntent = PendingIntent.getBroadcast(
            context,
            reminder.requestCode() + 3000,
            snoozeIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val title = when (reminder.type) {
            ReminderType.MEDICATION -> "İlaç Zamanı: ${reminder.title}"
            ReminderType.APPOINTMENT -> "Randevu: ${reminder.title}"
        }
        val body = reminder.alarmAnnouncement()

        val builder = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.ic_lock_idle_alarm)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setCategory(NotificationCompat.CATEGORY_ALARM)
            .setAutoCancel(true)
            .setOngoing(true)
            .setContentIntent(openPendingIntent)
            .setFullScreenIntent(openPendingIntent, true)
            .addAction(
                android.R.drawable.ic_menu_send,
                if (reminder.type == ReminderType.MEDICATION) "Aldım" else "Tamam",
                donePendingIntent
            )
            .addAction(
                android.R.drawable.ic_popup_reminder,
                "10 dk Ertele",
                snoozePendingIntent
            )

        val destination = reminder.location?.takeIf { it.isNotBlank() }
            ?: if (reminder.type == ReminderType.APPOINTMENT) reminder.title else null
        if (!destination.isNullOrBlank()) {
            val navIntent = Intent(context, ReminderActionReceiver::class.java).apply {
                action = ReminderScheduler.ACTION_NAVIGATE
                putExtra(ReminderScheduler.EXTRA_REMINDER_ID, reminder.id)
            }
            val navPendingIntent = PendingIntent.getBroadcast(
                context,
                reminder.requestCode() + 4000,
                navIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            builder.addAction(
                android.R.drawable.ic_dialog_map,
                "Götür",
                navPendingIntent
            )
        }

        manager.notify(reminder.requestCode(), builder.build())
    }

    fun cancelNotification(context: Context, reminder: ReminderItem) {
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.cancel(reminder.requestCode())
    }
}
