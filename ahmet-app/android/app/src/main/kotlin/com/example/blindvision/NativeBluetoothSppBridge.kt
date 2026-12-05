package com.example.blindvision

import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothSocket
import android.content.Context
import java.io.BufferedReader
import java.io.InputStreamReader
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean

/**
 * ESP32 Klasik Bluetooth SPP (RFCOMM) dinleyicisi.
 * Ekip reposundaki `BlindVision_ESP32` ve `DIST:<cm>\n` protokolü ile %100 uyumludur.
 * USB Serial bağlantısından tamamen bağımsız açılıp kapatılabilir.
 */
class NativeBluetoothSppBridge(
    private val context: Context,
    private val onLine: (String) -> Unit,
    private val onStatus: (connected: Boolean, message: String) -> Unit
) {
    private val sppUuid: UUID = UUID.fromString("00001101-0000-1000-8000-00805F9B34FB")
    private val running = AtomicBoolean(false)
    private var workerThread: Thread? = null
    @Volatile private var socket: BluetoothSocket? = null

    private fun getAdapter(): BluetoothAdapter? {
        val manager = context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
        return manager?.adapter
    }

    @SuppressLint("MissingPermission")
    fun listPairedDeviceNames(): List<String> {
        return try {
            getAdapter()?.bondedDevices?.mapNotNull { it.name }?.sorted() ?: emptyList()
        } catch (_: Exception) {
            emptyList()
        }
    }

    @SuppressLint("MissingPermission")
    fun start(deviceName: String = "BlindVision_ESP32") {
        if (running.getAndSet(true)) return

        workerThread = Thread {
            val adapter = getAdapter()
            if (adapter == null || !adapter.isEnabled) {
                onStatus(false, "Bluetooth kapalı veya desteklenmiyor.")
                running.set(false)
                return@Thread
            }

            while (running.get()) {
                try {
                    val device = adapter.bondedDevices?.firstOrNull {
                        it.name.equals(deviceName, ignoreCase = true)
                    }
                    if (device == null) {
                        onStatus(false, "'$deviceName' eşleşmiş cihazlarda bekleniyor...")
                        Thread.sleep(3000)
                        continue
                    }

                    onStatus(false, "'$deviceName' bağlanıyor...")
                    val rfcomm = device.createRfcommSocketToServiceRecord(sppUuid)
                    socket = rfcomm
                    adapter.cancelDiscovery()
                    rfcomm.connect()

                    onStatus(true, "Bluetooth bağlı: $deviceName")
                    val reader = BufferedReader(InputStreamReader(rfcomm.inputStream))
                    while (running.get()) {
                        val line = reader.readLine() ?: break
                        if (line.isNotBlank()) {
                            onLine(line.trim())
                        }
                    }
                } catch (_: InterruptedException) {
                    break
                } catch (_: Exception) {
                    closeSocketQuietly()
                    if (running.get()) {
                        onStatus(false, "Bluetooth bağlantısı koptu, yeniden deneniyor...")
                        try {
                            Thread.sleep(2000)
                        } catch (_: InterruptedException) {
                            break
                        }
                    }
                }
            }
            closeSocketQuietly()
            onStatus(false, "Bluetooth sensör bağlantısı kapalı.")
        }.apply {
            name = "BlindVision-BT-SPP"
            isDaemon = true
            start()
        }
    }

    fun stop() {
        running.set(false)
        closeSocketQuietly()
        workerThread?.interrupt()
        workerThread = null
    }

    private fun closeSocketQuietly() {
        try {
            socket?.close()
        } catch (_: Exception) {}
        socket = null
    }
}
