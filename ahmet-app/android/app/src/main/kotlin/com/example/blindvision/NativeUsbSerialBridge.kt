package com.example.blindvision

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbDeviceConnection
import android.hardware.usb.UsbEndpoint
import android.hardware.usb.UsbInterface
import android.hardware.usb.UsbManager
import android.os.Build
import java.util.concurrent.atomic.AtomicBoolean

/**
 * ESP32 USB-OTG Kablolu Serial dinleyicisi (harici üçüncü parti kütüphanesiz).
 * CP2102 (0x10C4), CH340 (0x1A86), FTDI (0x0403) ve ESP32-S3 CDC-ACM (0x303A)
 * kartlarını 115200 baud hızında okuyup satır satır (`DIST:<cm>`) aktarır.
 * Bluetooth SPP bağlantısından tamamen bağımsız çalışır.
 */
class NativeUsbSerialBridge(
    private val context: Context,
    private val onLine: (String) -> Unit,
    private val onStatus: (connected: Boolean, message: String) -> Unit
) {
    companion object {
        private const val ACTION_USB_PERMISSION = "com.example.blindvision.USB_PERMISSION"
        private val SUPPORTED_VIDS = setOf(0x10C4, 0x1A86, 0x0403, 0x303A)
    }

    private val usbManager = context.getSystemService(Context.USB_SERVICE) as? UsbManager
    private val running = AtomicBoolean(false)
    private var workerThread: Thread? = null
    @Volatile private var connection: UsbDeviceConnection? = null
    @Volatile private var claimedInterface: UsbInterface? = null
    private var receiverRegistered = false

    private val permissionReceiver = object : BroadcastReceiver() {
        override fun onReceive(ctx: Context?, intent: Intent?) {
            if (intent?.action != ACTION_USB_PERMISSION) return
            val granted = intent.getBooleanExtra(UsbManager.EXTRA_PERMISSION_GRANTED, false)
            if (granted && running.get()) {
                val device = findEsp32Device()
                if (device != null) {
                    openAndRead(device)
                }
            } else if (!granted) {
                onStatus(false, "USB kablo erişim izni reddedildi.")
            }
        }
    }

    fun listConnectedUsbDevices(): List<String> {
        val manager = usbManager ?: return emptyList()
        return manager.deviceList.values.map { dev ->
            val name = dev.productName ?: dev.deviceName
            "$name (VID:${dev.vendorId.toString(16)})"
        }
    }

    fun start() {
        if (running.getAndSet(true)) return
        registerPermissionReceiver()

        val manager = usbManager
        if (manager == null) {
            onStatus(false, "Bu cihazda USB OTG Host desteği yok.")
            running.set(false)
            return
        }

        val device = findEsp32Device()
        if (device == null) {
            onStatus(false, "USB kablo ile bağlı ESP32 bulunamadı.")
            running.set(false)
            return
        }

        if (manager.hasPermission(device)) {
            openAndRead(device)
        } else {
            onStatus(false, "USB kablo izni isteniyor...")
            val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                PendingIntent.FLAG_MUTABLE
            } else {
                0
            }
            val pi = PendingIntent.getBroadcast(
                context,
                0,
                Intent(ACTION_USB_PERMISSION),
                flags
            )
            manager.requestPermission(device, pi)
        }
    }

    fun stop() {
        running.set(false)
        closeUsbQuietly()
        workerThread?.interrupt()
        workerThread = null
        unregisterPermissionReceiver()
        onStatus(false, "USB kablolu sensör bağlantısı kapalı.")
    }

    private fun findEsp32Device(): UsbDevice? {
        val devices = usbManager?.deviceList?.values ?: return null
        return devices.firstOrNull { it.vendorId in SUPPORTED_VIDS }
            ?: devices.firstOrNull()
    }

    private fun openAndRead(device: UsbDevice) {
        val manager = usbManager ?: return
        workerThread = Thread {
            try {
                val conn = manager.openDevice(device)
                if (conn == null) {
                    onStatus(false, "USB cihazı açılamadı.")
                    running.set(false)
                    return@Thread
                }
                connection = conn

                val pair = findBulkInEndpoint(device)
                if (pair == null) {
                    onStatus(false, "USB cihazında seri veri kanalı bulunamadı.")
                    closeUsbQuietly()
                    running.set(false)
                    return@Thread
                }

                val (usbInterface, inEndpoint) = pair
                claimedInterface = usbInterface
                conn.claimInterface(usbInterface, true)
                configureBaud115200(conn, device.vendorId, usbInterface.id)

                val label = device.productName ?: "ESP32 USB"
                onStatus(true, "USB Kablo bağlı: $label")

                val buffer = ByteArray(256)
                val lineBuilder = StringBuilder()

                while (running.get()) {
                    val readCount = conn.bulkTransfer(inEndpoint, buffer, buffer.size, 250)
                    if (readCount > 0) {
                        for (i in 0 until readCount) {
                            val ch = (buffer[i].toInt() and 0xFF).toChar()
                            if (ch == '\n' || ch == '\r') {
                                if (lineBuilder.isNotEmpty()) {
                                    onLine(lineBuilder.toString().trim())
                                    lineBuilder.setLength(0)
                                }
                            } else if (lineBuilder.length < 128) {
                                lineBuilder.append(ch)
                            }
                        }
                    }
                }
            } catch (_: InterruptedException) {
                // Normal kapanış
            } catch (e: Exception) {
                onStatus(false, "USB okuma hatası: ${e.localizedMessage ?: "bağlantı kesildi"}")
            } finally {
                closeUsbQuietly()
                running.set(false)
            }
        }.apply {
            name = "BlindVision-USB-Serial"
            isDaemon = true
            start()
        }
    }

    private fun findBulkInEndpoint(device: UsbDevice): Pair<UsbInterface, UsbEndpoint>? {
        for (i in 0 until device.interfaceCount) {
            val intf = device.getInterface(i)
            for (e in 0 until intf.endpointCount) {
                val ep = intf.getEndpoint(e)
                if (ep.type == UsbConstants.USB_ENDPOINT_XFER_BULK &&
                    ep.direction == UsbConstants.USB_DIR_IN
                ) {
                    return Pair(intf, ep)
                }
            }
        }
        return null
    }

    /** CP2102 / CDC-ACM / CH340 için temel 115200-8N1 başlangıç yapılandırması. */
    private fun configureBaud115200(
        conn: UsbDeviceConnection,
        vendorId: Int,
        interfaceId: Int
    ) {
        try {
            when (vendorId) {
                0x10C4 -> {
                    // CP210x: UART enable + 115200 baud
                    conn.controlTransfer(0x41, 0x00, 0x0001, interfaceId, null, 0, 500)
                    val baudBytes = byteArrayOf(0x00, 0xC2.toByte(), 0x01, 0x00) // 115200 LE
                    conn.controlTransfer(0x41, 0x1E, 0, interfaceId, baudBytes, 4, 500)
                }
                0x1A86 -> {
                    // CH340: temel init + 115200 baud
                    conn.controlTransfer(0x40, 0xA1, 0, 0, null, 0, 500)
                    conn.controlTransfer(0x40, 0x9A, 0x1312, 0xCC03, null, 0, 500)
                    conn.controlTransfer(0x40, 0x9A, 0x0F2C, 0x0008, null, 0, 500)
                }
                else -> {
                    // Standart CDC-ACM SET_LINE_CODING (115200, 1 stop, no parity, 8 data)
                    val lineCoding = byteArrayOf(
                        0x00, 0xC2.toByte(), 0x01, 0x00, // 115200
                        0x00, 0x00, 0x08
                    )
                    conn.controlTransfer(0x21, 0x20, 0, interfaceId, lineCoding, 7, 500)
                    conn.controlTransfer(0x21, 0x22, 0x0003, interfaceId, null, 0, 500)
                }
            }
        } catch (_: Exception) {}
    }

    private fun closeUsbQuietly() {
        try {
            claimedInterface?.let { connection?.releaseInterface(it) }
        } catch (_: Exception) {}
        try {
            connection?.close()
        } catch (_: Exception) {}
        claimedInterface = null
        connection = null
    }

    private fun registerPermissionReceiver() {
        if (receiverRegistered) return
        val filter = IntentFilter(ACTION_USB_PERMISSION)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            context.registerReceiver(permissionReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("DEPRECATION")
            context.registerReceiver(permissionReceiver, filter)
        }
        receiverRegistered = true
    }

    private fun unregisterPermissionReceiver() {
        if (!receiverRegistered) return
        try {
            context.unregisterReceiver(permissionReceiver)
        } catch (_: Exception) {}
        receiverRegistered = false
    }
}
