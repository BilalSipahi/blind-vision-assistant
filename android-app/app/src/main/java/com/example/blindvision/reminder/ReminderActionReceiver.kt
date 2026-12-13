package com.example.blindvision.reminder

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

class ReminderActionReceiver : BroadcastReceiver() {

    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return

        if (action == Intent.ACTION_BOOT_COMPLETED) {
            ReminderScheduler.rescheduleAll(context)
            return
        }

        val reminderId = intent.getStringExtra(ReminderScheduler.EXTRA_REMINDER_ID) ?: return
        val repository = ReminderRepository(context)
        val reminder = repository.getById(reminderId) ?: return

        when (action) {
            ReminderScheduler.ACTION_TRIGGER_REMINDER -> {
                ReminderNotificationHelper.showReminderNotification(context, reminder)
                // Re-schedule next occurrence for DAILY / WEEKLY reminders immediately.
                if (reminder.repeat != ReminderRepeat.ONCE && reminder.enabled) {
                    ReminderScheduler.schedule(context, reminder)
                }
            }

            ReminderScheduler.ACTION_MARK_TAKEN -> {
                val updated = repository.markCompleted(reminderId)
                ReminderNotificationHelper.cancelNotification(context, reminder)
                if (updated != null && updated.enabled && updated.repeat != ReminderRepeat.ONCE) {
                    ReminderScheduler.schedule(context, updated)
                } else {
                    ReminderScheduler.cancel(context, reminder)
                }
            }

            ReminderScheduler.ACTION_SNOOZE -> {
                val minutes = intent.getIntExtra(
                    ReminderScheduler.EXTRA_SNOOZE_MINUTES,
                    ReminderScheduleCalculator.DEFAULT_SNOOZE_MINUTES
                )
                ReminderNotificationHelper.cancelNotification(context, reminder)
                ReminderScheduler.scheduleSnooze(context, reminder, minutes)
            }

            ReminderScheduler.ACTION_NAVIGATE -> {
                ReminderNotificationHelper.cancelNotification(context, reminder)
                val target = reminder.location?.takeIf { it.isNotBlank() } ?: reminder.title
                GoogleMapsLauncher.openWalkingDirections(context, target)
            }
        }
    }
}
