package com.example.blindvision.sos

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager

class FallSensorMonitor(
    context: Context,
    private val onFallDetected: (FallDetectionEvent) -> Unit
) : SensorEventListener {

    private val sensorManager = context.applicationContext.getSystemService(Context.SENSOR_SERVICE) as SensorManager
    private val accelerometer: Sensor? = sensorManager.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
    private val algorithm = FallDetectorAlgorithm()

    @Volatile
    private var isListening = false

    val isHardwareAvailable: Boolean
        get() = accelerometer != null

    fun start() {
        val sensor = accelerometer ?: return
        if (isListening) return
        algorithm.reset()
        sensorManager.registerListener(this, sensor, SensorManager.SENSOR_DELAY_GAME)
        isListening = true
    }

    fun stop() {
        if (!isListening) return
        sensorManager.unregisterListener(this)
        isListening = false
        algorithm.reset()
    }

    override fun onSensorChanged(event: SensorEvent) {
        if (event.sensor.type != Sensor.TYPE_ACCELEROMETER || event.values.size < 3) return
        val timestampMs = event.timestamp / 1_000_000L
        val fallEvent = algorithm.onAccelerometerSample(
            x = event.values[0],
            y = event.values[1],
            z = event.values[2],
            timestampMs = timestampMs
        )
        if (fallEvent != null) {
            onFallDetected(fallEvent)
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
}
