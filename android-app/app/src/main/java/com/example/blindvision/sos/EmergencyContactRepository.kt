package com.example.blindvision.sos

import android.content.Context

data class EmergencyConfig(
    val contactName: String = "",
    val contactPhone: String = "",
    val fallDetectionEnabled: Boolean = true
) {
    val hasContact: Boolean
        get() = contactPhone.trim().length >= 5
}

class EmergencyContactRepository(context: Context) {

    private val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    fun load(): EmergencyConfig = EmergencyConfig(
        contactName = prefs.getString(KEY_NAME, "") ?: "",
        contactPhone = prefs.getString(KEY_PHONE, "") ?: "",
        fallDetectionEnabled = prefs.getBoolean(KEY_FALL_ENABLED, true)
    )

    fun save(config: EmergencyConfig) {
        prefs.edit()
            .putString(KEY_NAME, config.contactName.trim())
            .putString(KEY_PHONE, config.contactPhone.trim())
            .putBoolean(KEY_FALL_ENABLED, config.fallDetectionEnabled)
            .apply()
    }

    companion object {
        private const val PREFS_NAME = "blindvision_sos_prefs"
        private const val KEY_NAME = "emergency_contact_name"
        private const val KEY_PHONE = "emergency_contact_phone"
        private const val KEY_FALL_ENABLED = "fall_detection_enabled"
    }
}
