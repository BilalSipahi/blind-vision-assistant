package com.example.blindvision.sos

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationManager
import android.net.Uri
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.telephony.SmsManager
import androidx.core.content.ContextCompat
import java.util.Locale

data class SosDispatchResult(
    val smsSentDirectly: Boolean,
    val openedFallbackApp: Boolean,
    val includedLocation: Boolean,
    val spokenSummaryTr: String
)

object EmergencySosDispatcher {

    fun vibrateSosPattern(context: Context) {
        val pattern = longArrayOf(
            0, 180, 120, 180, 120, 180, // S (...)
            240, 420, 150, 420, 150, 420, // O (---)
            240, 180, 120, 180, 120, 180  // S (...)
        )
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val vm = context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as VibratorManager
                vm.defaultVibrator.vibrate(VibrationEffect.createWaveform(pattern, -1))
            } else {
                @Suppress("DEPRECATION")
                val vibrator = context.getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
                vibrator.vibrate(VibrationEffect.createWaveform(pattern, -1))
            }
        } catch (_: Exception) {
        }
    }

    fun dispatchEmergency(
        context: Context,
        config: EmergencyConfig,
        reason: String
    ): SosDispatchResult {
        vibrateSosPattern(context)

        val location = getBestLastKnownLocation(context)
        val locationPart = if (location != null) {
            String.format(
                Locale.US,
                " Konum: https://maps.google.com/?q=%.6f,%.6f",
                location.latitude,
                location.longitude
            )
        } else {
            " Konum alınamadı."
        }

        val message = "ACİL DURUM (BlindVision): $reason.$locationPart"
        val phone = config.contactPhone.trim()
        val contactLabel = config.contactName.trim().ifEmpty { phone.ifEmpty { "acil kişi" } }

        if (phone.length < 5) {
            // No emergency contact saved: open dialer ready for 112
            val openedDialer = openDialer(context, "112")
            return SosDispatchResult(
                smsSentDirectly = false,
                openedFallbackApp = openedDialer,
                includedLocation = location != null,
                spokenSummaryTr = "Kayıtlı acil kişi bulunamadı. 112 acil arama ekranı açıldı. Lütfen çevredeki biri yardım etsin!"
            )
        }

        val hasSmsPerm = ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.SEND_SMS
        ) == PackageManager.PERMISSION_GRANTED

        if (hasSmsPerm) {
            val sent = sendDirectSms(context, phone, message)
            if (sent) {
                val locNote = if (location != null) "konumunuzla birlikte" else "acil mesaj"
                return SosDispatchResult(
                    smsSentDirectly = true,
                    openedFallbackApp = false,
                    includedLocation = location != null,
                    spokenSummaryTr = "Acil durum! $contactLabel kişisine $locNote SMS gönderildi. Yardım çağrısı aktif."
                )
            }
        }

        val openedSms = openSmsComposer(context, phone, message)
        return SosDispatchResult(
            smsSentDirectly = false,
            openedFallbackApp = openedSms,
            includedLocation = location != null,
            spokenSummaryTr = "Acil durum! $contactLabel için konumlu SMS ekranı açıldı."
        )
    }

    private fun sendDirectSms(context: Context, phone: String, message: String): Boolean {
        return try {
            val smsManager = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                context.getSystemService(SmsManager::class.java)
            } else {
                @Suppress("DEPRECATION")
                SmsManager.getDefault()
            } ?: return false
            val parts = smsManager.divideMessage(message)
            if (parts.size > 1) {
                smsManager.sendMultipartTextMessage(phone, null, parts, null, null)
            } else {
                smsManager.sendTextMessage(phone, null, message, null, null)
            }
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun openSmsComposer(context: Context, phone: String, message: String): Boolean {
        return try {
            val intent = Intent(Intent.ACTION_SENDTO, Uri.parse("smsto:${Uri.encode(phone)}")).apply {
                putExtra("sms_body", message)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(intent)
            true
        } catch (_: Exception) {
            openDialer(context, phone)
        }
    }

    private fun openDialer(context: Context, phone: String): Boolean {
        return try {
            val intent = Intent(Intent.ACTION_DIAL, Uri.parse("tel:${Uri.encode(phone)}")).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }

    @SuppressLint("MissingPermission")
    private fun getBestLastKnownLocation(context: Context): Location? {
        val fine = ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.ACCESS_FINE_LOCATION
        ) == PackageManager.PERMISSION_GRANTED
        val coarse = ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.ACCESS_COARSE_LOCATION
        ) == PackageManager.PERMISSION_GRANTED
        if (!fine && !coarse) return null

        return try {
            val lm = context.getSystemService(Context.LOCATION_SERVICE) as LocationManager
            val providers = lm.getProviders(true)
            var best: Location? = null
            for (provider in providers) {
                val loc = try {
                    lm.getLastKnownLocation(provider)
                } catch (_: Exception) {
                    null
                } ?: continue
                if (best == null || loc.accuracy < best.accuracy || loc.time > best.time + 120_000L) {
                    best = loc
                }
            }
            best
        } catch (_: Exception) {
            null
        }
    }
}
