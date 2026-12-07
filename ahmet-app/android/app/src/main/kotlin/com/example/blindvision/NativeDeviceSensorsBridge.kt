package com.example.blindvision

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import kotlin.math.abs
import kotlin.math.sqrt

/**
 * Android yerleşik ivmeölçer (TYPE_ACCELEROMETER) üzerinden:
 * 1. Telefonun yere düşmesini (serbest düşüş + darbe imzası) algılar ve
 *    görme engelli kullanıcının telefonu sesten bulması için 'drop_detected' olayı üretir.
 * 2. Kullanıcı telefonu yerden kaldırıp eline aldığında 'picked_up' olayı gönderir.
 *
 * Ek Gradle paketi gerektirmez; tüm Android cihazlarda doğrudan çalışır.
 */
class NativeDeviceSensorsBridge(
    context: Context,
    private val onEvent: (type: String, payload: Map<String, Any>) -> Unit
) : SensorEventListener {

    private val sensorManager =
        context.getSystemService(Context.SENSOR_SERVICE) as? SensorManager
    private val accelerometer: Sensor? =
        sensorManager?.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)

    private var isListening = false
    private var lastFreeFallMs = 0L
    private var lastDropEventMs = 0L
    private var dropArmedForPickup = false
    private var dropTimestampMs = 0L
    private var uprightHoldCount = 0

    fun start(): Boolean {
        if (isListening || sensorManager == null || accelerometer == null) {
            return isListening
        }
        isListening = sensorManager.registerListener(
            this,
            accelerometer,
            SensorManager.SENSOR_DELAY_GAME
        )
        return isListening
    }

    fun stop() {
        if (!isListening) return
        sensorManager?.unregisterListener(this)
        isListening = false
    }

    fun acknowledgePickup() {
        dropArmedForPickup = false
        uprightHoldCount = 0
    }

    override fun onSensorChanged(event: SensorEvent?) {
        if (event == null || event.sensor.type != Sensor.TYPE_ACCELEROMETER) return
        val ax = event.values[0]
        val ay = event.values[1]
        val az = event.values[2]
        val mag = sqrt((ax * ax + ay * ay + az * az).toDouble()).toFloat()
        val now = System.currentTimeMillis()

        // 1. Serbest düşüş (ağırlıksızlık: normal 9.81 m/s^2 yerine < 3.0 m/s^2)
        if (mag < 3.0f) {
            lastFreeFallMs = now
        }

        // 2. Serbest düşüşten sonraki 700 ms içinde sert darbe (> 21.5 m/s^2) -> DÜŞME!
        val recentlyInFreeFall = (now - lastFreeFallMs) in 40..700
        val dropCooldownPassed = (now - lastDropEventMs) >= 6000L
        if (recentlyInFreeFall && mag > 21.5f && dropCooldownPassed) {
            lastDropEventMs = now
            dropTimestampMs = now
            dropArmedForPickup = true
            uprightHoldCount = 0
            lastFreeFallMs = 0L
            onEvent(
                "drop_detected",
                mapOf(
                    "impactG" to (mag / 9.81f).toDouble(),
                    "timestampMs" to now
                )
            )
            return
        }

        // 3. Düşen telefon yerden alınıp dik tutulursa bulucu sinyali otomatik sustur
        if (dropArmedForPickup && (now - dropTimestampMs) >= 2200L) {
            val looksHeldUpright = abs(az) < 7.5f && (abs(ay) > 5.2f || abs(ax) > 5.2f)
            if (looksHeldUpright) {
                uprightHoldCount++
                if (uprightHoldCount >= 12) {
                    dropArmedForPickup = false
                    uprightHoldCount = 0
                    onEvent("picked_up", mapOf("timestampMs" to now))
                }
            } else {
                uprightHoldCount = 0
            }
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {
        // Kullanılmıyor
    }
}
