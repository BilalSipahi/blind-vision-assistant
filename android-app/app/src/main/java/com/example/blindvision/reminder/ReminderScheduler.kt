package com.example.blindvision.reminder

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build

object ReminderScheduler {

    const val ACTION_TRIGGER_REMINDER = "com.example.blindvision.action.TRIGGER_REMINDER"
    const val ACTION_MARK_TAKEN = "com.example.blindvision.action.MARK_TAKEN"
    const val ACTION_SNOOZE = "com.example.blindvision.action.SNOOZE"
    const val ACTION_NAVIGATE = "com.example.blindvision.action.NAVIGATE"

    const val EXTRA_REMINDER_ID = "extra_reminder_id"
    const val EXTRA_SNOOZE_MINUTES = "extra_snooze_minutes"

    fun schedule(context: Context, reminder: ReminderItem) {
        cancel(context, reminder)
        val triggerAt = ReminderScheduleCalculator.computeNextTriggerMillis(reminder) ?: return
        setAlarm(context, reminder.requestCode(), reminder.id, triggerAt)
    }

    fun scheduleSnooze(
        context: Context,
        reminder: ReminderItem,
        minutes: Int = ReminderScheduleCalculator.DEFAULT_SNOOZE_MINUTES
    ) {
        val triggerAt = ReminderScheduleCalculator.computeSnoozeTriggerMillis(minutes)
        val snoozeRequestCode = reminder.requestCode() + 1000
        setAlarm(context, snoozeRequestCode, reminder.id, triggerAt)
    }

    fun cancel(context: Context, reminder: ReminderItem) {
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        listOf(reminder.requestCode(), reminder.requestCode() + 1000).forEach { code ->
            val pendingIntent = buildTriggerPendingIntent(context, code, reminder.id)
            alarmManager.cancel(pendingIntent)
        }
    }

    fun rescheduleAll(context: Context) {
        val repository = ReminderRepository(context)
        repository.getAll().forEach { item ->
            if (item.enabled) {
                schedule(context, item)
            } else {
                cancel(context, item)
            }
        }
    }

    private fun setAlarm(
        context: Context,
        requestCode: Int,
        reminderId: String,
        triggerAtMillis: Long
    ) {
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        val pendingIntent = buildTriggerPendingIntent(context, requestCode, reminderId)

        val canUseExact = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            alarmManager.canScheduleExactAlarms()
        } else {
            true
        }

        if (canUseExact) {
            try {
                alarmManager.setExactAndAllowWhileIdle(
                    AlarmManager.RTC_WAKEUP,
                    triggerAtMillis,
                    pendingIntent
                )
                return
            } catch (_: SecurityException) {
                // Fall back to inexact allow-while-idle below.
            }
        }

        alarmManager.setAndAllowWhileIdle(
            AlarmManager.RTC_WAKEUP,
            triggerAtMillis,
            pendingIntent
        )
    }

    private fun buildTriggerPendingIntent(
        context: Context,
        requestCode: Int,
        reminderId: String
    ): PendingIntent {
        val intent = Intent(context, ReminderActionReceiver::class.java).apply {
            action = ACTION_TRIGGER_REMINDER
            putExtra(EXTRA_REMINDER_ID, reminderId)
        }
        return PendingIntent.getBroadcast(
            context,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }
}
