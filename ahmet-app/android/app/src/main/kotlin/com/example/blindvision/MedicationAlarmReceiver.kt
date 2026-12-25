package com.example.blindvision

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log

/** Alarm anı, bildirim düğmeleri ve telefonun yeniden başlaması / saat değişimi. */
class MedicationAlarmReceiver : BroadcastReceiver() {

    companion object {
        private const val TAG = "IlacAlarmi"
        const val ACTION_FIRE = "com.blindvision.action.MEDICATION_FIRE"
        const val ACTION_TAKEN = "com.blindvision.action.MEDICATION_TAKEN"
        const val ACTION_SILENCE = "com.blindvision.action.MEDICATION_SILENCE"
    }

    override fun onReceive(context: Context, intent: Intent) {
        val key = intent.getStringExtra(MedicationAlarms.EXTRA_SLOT)
        try {
            when (intent.action) {
                ACTION_FIRE -> if (key != null) fire(context, key)
                ACTION_TAKEN -> if (key != null) MedicationAlarmService.taken(context, key)
                ACTION_SILENCE -> MedicationAlarmService.silence()
                Intent.ACTION_BOOT_COMPLETED,
                Intent.ACTION_MY_PACKAGE_REPLACED,
                Intent.ACTION_TIME_CHANGED,
                Intent.ACTION_TIMEZONE_CHANGED,
                -> MedicationAlarms.rescheduleAll(context)
            }
        } catch (e: Exception) {
            Log.e(TAG, "İşlenemedi: ${intent.action}", e)
        }
    }

    private fun fire(context: Context, key: String) {
        val now = System.currentTimeMillis()
        val ringing = MedicationAlarms.groups(context, key).filter {
            MedicationSchedule.shouldRing(it, MedicationAlarms.rings(context, it.key), now)
        }
        if (ringing.isNotEmpty()) {
            ringing.forEach { MedicationAlarms.recordRing(context, it.key, now) }
            MedicationAlarmService.start(context, key)
        }
        // Sonraki tekrar veya yarınki alarm, servis başlatılamasa da kurulur.
        MedicationAlarms.reschedule(context, key)
    }
}
