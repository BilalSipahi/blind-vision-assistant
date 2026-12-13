package com.example.blindvision.reminder

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject

class ReminderRepository(context: Context) {

    private val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    @Synchronized
    fun getAll(): List<ReminderItem> {
        val raw = prefs.getString(KEY_REMINDERS, null) ?: return emptyList()
        return try {
            val array = JSONArray(raw)
            buildList {
                for (i in 0 until array.length()) {
                    val obj = array.optJSONObject(i) ?: continue
                    fromJson(obj)?.let(::add)
                }
            }.sortedWith(compareBy<ReminderItem>({ !it.enabled }, { it.hour }, { it.minute }))
        } catch (_: Exception) {
            emptyList()
        }
    }

    @Synchronized
    fun getById(id: String): ReminderItem? = getAll().firstOrNull { it.id == id }

    @Synchronized
    fun upsert(item: ReminderItem): List<ReminderItem> {
        val mutable = getAll().toMutableList()
        val index = mutable.indexOfFirst { it.id == item.id }
        if (index >= 0) {
            mutable[index] = item
        } else {
            mutable.add(item)
        }
        saveAll(mutable)
        return mutable.sortedWith(compareBy<ReminderItem>({ !it.enabled }, { it.hour }, { it.minute }))
    }

    @Synchronized
    fun delete(id: String): ReminderItem? {
        val mutable = getAll().toMutableList()
        val index = mutable.indexOfFirst { it.id == id }
        if (index < 0) return null
        val removed = mutable.removeAt(index)
        saveAll(mutable)
        return removed
    }

    @Synchronized
    fun markCompleted(id: String, nowMillis: Long = System.currentTimeMillis()): ReminderItem? {
        val current = getById(id) ?: return null
        val updated = if (current.repeat == ReminderRepeat.ONCE) {
            current.copy(enabled = false, lastCompletedAtMillis = nowMillis)
        } else {
            current.copy(lastCompletedAtMillis = nowMillis)
        }
        upsert(updated)
        return updated
    }

    @Synchronized
    fun setEnabled(id: String, enabled: Boolean): ReminderItem? {
        val current = getById(id) ?: return null
        val updated = current.copy(enabled = enabled)
        upsert(updated)
        return updated
    }

    private fun saveAll(items: List<ReminderItem>) {
        val array = JSONArray()
        items.forEach { array.put(toJson(it)) }
        prefs.edit().putString(KEY_REMINDERS, array.toString()).apply()
    }

    private fun toJson(item: ReminderItem): JSONObject = JSONObject().apply {
        put("id", item.id)
        put("title", item.title)
        put("type", item.type.name)
        put("repeat", item.repeat.name)
        put("hour", item.hour)
        put("minute", item.minute)
        if (item.dayOfWeek != null) put("dayOfWeek", item.dayOfWeek)
        if (item.onceDateMillis != null) put("onceDateMillis", item.onceDateMillis)
        if (!item.location.isNullOrBlank()) put("location", item.location)
        put("enabled", item.enabled)
        if (item.lastCompletedAtMillis != null) put("lastCompletedAtMillis", item.lastCompletedAtMillis)
    }

    private fun fromJson(obj: JSONObject): ReminderItem? = try {
        val title = obj.getString("title")
        val type = ReminderType.valueOf(obj.getString("type"))
        val repeat = ReminderRepeat.valueOf(obj.getString("repeat"))
        ReminderItem(
            id = obj.getString("id"),
            title = title,
            type = type,
            repeat = repeat,
            hour = obj.getInt("hour"),
            minute = obj.getInt("minute"),
            dayOfWeek = if (obj.has("dayOfWeek")) obj.getInt("dayOfWeek") else null,
            onceDateMillis = if (obj.has("onceDateMillis")) obj.getLong("onceDateMillis") else null,
            location = if (obj.has("location")) obj.getString("location") else null,
            enabled = obj.optBoolean("enabled", true),
            lastCompletedAtMillis = if (obj.has("lastCompletedAtMillis")) obj.getLong("lastCompletedAtMillis") else null
        )
    } catch (_: Exception) {
        null
    }

    companion object {
        private const val PREFS_NAME = "blindvision_reminders"
        private const val KEY_REMINDERS = "reminders_json"
    }
}
