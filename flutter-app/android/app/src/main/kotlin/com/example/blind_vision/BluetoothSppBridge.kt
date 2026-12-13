package com.example.blind_vision

import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothManager as AndroidBluetoothManager
import android.bluetooth.BluetoothSocket
import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.EventChannel
import java.io.BufferedReader
import java.io.InputStreamReader
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean

class BluetoothSppBridge(private val context: Context) : EventChannel.StreamHandler {
    private val sppUuid: UUID = UUID.fromString("00001101-0000-1000-8000-00805F9B34FB")
    private val mainHandler = Handler(Looper.getMainLooper())
    private val isRunning = AtomicBoolean(false)

    @Volatile
    private var eventSink: EventChannel.EventSink? = null

    @Volatile
    private var socket: BluetoothSocket? = null

    @Volatile
    private var workerThread: Thread? = null

    @Volatile
    private var targetDeviceName: String = "BlindVision_ESP32"

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
        if (arguments is String && arguments.isNotBlank()) {
            targetDeviceName = arguments
        }
        start(targetDeviceName)
    }

    override fun onCancel(arguments: Any?) {
        stop()
        eventSink = null
    }

    fun start(deviceName: String = "BlindVision_ESP32") {
        targetDeviceName = deviceName
        if (isRunning.getAndSet(true)) {
            return
        }

        workerThread = Thread {
            connectAndListenLoop()
        }.apply {
            name = "BlindVision-BT-SPP"
            isDaemon = true
            start()
        }
    }

    fun stop() {
        isRunning.set(false)
        closeSocket()
        workerThread?.interrupt()
        workerThread = null
    }

    @SuppressLint("MissingPermission")
    private fun connectAndListenLoop() {
        val btManager = context.getSystemService(Context.BLUETOOTH_SERVICE) as? AndroidBluetoothManager
        val adapter: BluetoothAdapter? = btManager?.adapter ?: @Suppress("DEPRECATION") BluetoothAdapter.getDefaultAdapter()

        if (adapter == null) {
            emitState(-1, false, "Bluetooth desteklenmiyor")
            isRunning.set(false)
            return
        }

        while (isRunning.get()) {
            try {
                if (!adapter.isEnabled) {
                    emitState(-1, false, "Bluetooth kapalı")
                    Thread.sleep(2500)
                    continue
                }

                val device = adapter.bondedDevices?.find { it.name == targetDeviceName }
                if (device == null) {
                    emitState(-1, false, "ESP32 eşleşmesi bekleniyor")
                    Thread.sleep(3000)
                    continue
                }

                emitState(-1, false, "ESP32 bağlanıyor...")
                val rfcommSocket = device.createRfcommSocketToServiceRecord(sppUuid)
                socket = rfcommSocket
                rfcommSocket.connect()

                emitState(-1, true, "ESP32 bağlı")

                val reader = BufferedReader(InputStreamReader(rfcommSocket.inputStream))
                while (isRunning.get()) {
                    val line = reader.readLine() ?: break
                    if (line.startsWith("DIST:")) {
                        line.substringAfter("DIST:").trim().toIntOrNull()?.let { dist ->
                            emitState(dist, true, "ESP32 bağlı")
                        }
                    }
                }
            } catch (_: InterruptedException) {
                break
            } catch (_: SecurityException) {
                emitState(-1, false, "Bluetooth izni bekleniyor")
                closeSocket()
                try {
                    Thread.sleep(2500)
                } catch (_: InterruptedException) {
                    break
                }
            } catch (_: Exception) {
                emitState(-1, false, "Bağlantı koptu, yeniden deneniyor")
                closeSocket()
                try {
                    Thread.sleep(2000)
                } catch (_: InterruptedException) {
                    break
                }
            }
        }
        closeSocket()
    }

    private fun closeSocket() {
        try {
            socket?.close()
        } catch (_: Exception) {
        }
        socket = null
    }

    private fun emitState(distanceCm: Int, connected: Boolean, status: String) {
        mainHandler.post {
            eventSink?.success(
                mapOf(
                    "distanceCm" to distanceCm,
                    "connected" to connected,
                    "status" to status
                )
            )
        }
    }
}

