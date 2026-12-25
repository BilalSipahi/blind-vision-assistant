package com.example.blindvision

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.os.Build
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject

/**
 * İlaç kaydı (tek kaynak) ve alarmların kurulması. JSON biçimi Dart
 * tarafındaki `medication_plan.dart` ile aynıdır.
 */
object MedicationAlarms {
    private const val TAG = "IlacAlarmi"
    private const val PREFS = "medication_reminder"
    private const val KEY_PLAN = "plan"
    const val EXTRA_SLOT = "slot"
    val SLOT_KEYS = listOf("morning", "noon", "evening")

    private fun prefs(context: Context): SharedPreferences =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun planJson(context: Context): String? = prefs(context).getString(KEY_PLAN, null)

    /** Diske yazılana kadar bekler: kaydedildi denip kaybolmasın. */
    fun savePlan(context: Context, json: String): Boolean {
        JSONObject(json).getJSONObject("slots")
        if (!prefs(context).edit().putString(KEY_PLAN, json).commit()) return false
        rescheduleAll(context)
        return true
    }

    /** Vaktin ilaçları, alarm saatine göre gruplanmış. */
    fun groups(context: Context, key: String): List<MedicationSchedule.Slot> {
        val json = planJson(context) ?: return emptyList()
        val s = JSONObject(json).getJSONObject("slots").optJSONObject(key) ?: return emptyList()
        val meds = s.getJSONArray("meds")
        val taken = s.getJSONArray("taken")
        val takenNames = (0 until taken.length()).map { taken.getString(it) }.toSet()
        return (0 until meds.length()).map { meds.getJSONObject(it) }
            .groupBy { it.optInt("end", s.getInt("end")) }
            .map { (end, list) ->
                MedicationSchedule.Slot(
                    key = "$key.$end",
                    label = s.getString("label"),
                    endMinute = end,
                    windowSetAt = 0,
                    meds = list.map { m ->
                        // Kendi saati olmayan ilaç, vaktin saat değişikliğine uyar.
                        val slotSetAt = if (m.has("end")) 0 else s.optLong("windowSetAt")
                        MedicationSchedule.Med(
                            m.getString("name"),
                            maxOf(m.optLong("addedAt"), m.optLong("windowSetAt"), slotSetAt),
                        )
                    },
                    takenDate = s.optString("takenDate"),
                    taken = takenNames,
                )
            }
    }

    fun overdue(context: Context, key: String, now: Long): List<String> =
        MedicationSchedule.overdue(groups(context, key), now)

    /** [key] burada grubun anahtarıdır ("morning.540"). */
    fun rings(context: Context, key: String): MedicationSchedule.Rings {
        val p = prefs(context)
        return MedicationSchedule.Rings(
            date = p.getString("$key.date", "") ?: "",
            count = p.getInt("$key.count", 0),
            lastAt = p.getLong("$key.lastAt", 0),
            deferUntil = p.getLong("$key.deferUntil", 0),
        )
    }

    private fun saveRings(context: Context, key: String, r: MedicationSchedule.Rings) {
        prefs(context).edit()
            .putString("$key.date", r.date)
            .putInt("$key.count", r.count)
            .putLong("$key.lastAt", r.lastAt)
            .putLong("$key.deferUntil", r.deferUntil)
            .commit()
    }

    fun recordRing(context: Context, key: String, now: Long) {
        val today = MedicationSchedule.dayKey(now)
        val old = rings(context, key)
        val count = if (old.date == today) old.count else 0
        saveRings(context, key, MedicationSchedule.Rings(today, count + 1, now, 0))
    }

    /** Çalma sayılmaz; [delayMs] sonra yeniden çalar. */
    fun deferRing(context: Context, key: String, now: Long, delayMs: Long) {
        for (group in groups(context, key)) {
            val old = rings(context, group.key)
            val today = MedicationSchedule.dayKey(now)
            // Yalnızca az önce çalan grup ertelenir.
            if (old.date != today || now - old.lastAt > MedicationSchedule.RETRY_MS) continue
            saveRings(
                context,
                group.key,
                old.copy(count = maxOf(0, old.count - 1), deferUntil = now + delayMs),
            )
        }
        reschedule(context, key)
    }

    /**
     * Alarmda söylenen (saati geçmiş) ilaçları içildi sayar. Aynı vaktin daha geç
     * saatli ilacına dokunmaz.
     */
    fun markOverdueTaken(context: Context, key: String, now: Long): Boolean {
        val root = JSONObject(planJson(context) ?: return false)
        val s = root.getJSONObject("slots").optJSONObject(key) ?: return false
        val today = MedicationSchedule.dayKey(now)
        val names = linkedSetOf<String>()
        if (s.optString("takenDate") == today) {
            val old = s.getJSONArray("taken")
            for (i in 0 until old.length()) names.add(old.getString(i))
        }
        names.addAll(overdue(context, key, now))
        s.put("takenDate", today).put("taken", JSONArray(names.toList()))
        return savePlan(context, root.toString())
    }

    fun rescheduleAll(context: Context) = SLOT_KEYS.forEach { reschedule(context, it) }

    fun reschedule(context: Context, key: String) {
        val app = context.applicationContext
        val manager = app.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        val fire = PendingIntent.getBroadcast(
            app,
            SLOT_KEYS.indexOf(key),
            Intent(app, MedicationAlarmReceiver::class.java)
                .setAction(MedicationAlarmReceiver.ACTION_FIRE)
                .putExtra(EXTRA_SLOT, key),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        manager.cancel(fire)
        val now = System.currentTimeMillis()
        val at = try {
            groups(app, key)
                .mapNotNull { MedicationSchedule.nextTrigger(it, rings(app, it.key), now) }
                .minOrNull()
        } catch (e: Exception) {
            Log.e(TAG, "Kayıt okunamadı", e)
            null
        } ?: return
        if (canUseExact(app)) {
            try {
                // Çalar saat türü: uyku kipinde (Doze) bile tam zamanında çalar ve
                // arka plandan ön plan servisi başlatmaya izin verir.
                val show = PendingIntent.getActivity(
                    app,
                    100,
                    Intent(app, MainActivity::class.java),
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                )
                manager.setAlarmClock(AlarmManager.AlarmClockInfo(at, show), fire)
                return
            } catch (e: SecurityException) {
                Log.w(TAG, "Kesin alarm reddedildi", e)
            }
        }
        manager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, fire)
    }

    fun canUseExact(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return true
        val manager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        return manager.canScheduleExactAlarms()
    }
}
