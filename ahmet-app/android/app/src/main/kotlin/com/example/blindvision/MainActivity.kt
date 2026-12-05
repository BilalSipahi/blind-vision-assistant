package com.example.blindvision

import android.os.Handler
import android.os.Looper
import android.view.KeyEvent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val hardwareKeyChannel = "com.blindvision/hardware_keys"
    private val yoloChannelName = "com.blindvision/yolo"
    private val sensorControlChannelName = "com.blindvision/sensor_control"
    private val sensorStreamChannelName = "com.blindvision/sensor_stream"

    private var keyChannel: MethodChannel? = null
    private var volumeTriggerEnabled: Boolean = true

    private val yoloExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var yoloEngine: NativeYoloEngine? = null

    private var sensorEventSink: EventChannel.EventSink? = null
    private var bluetoothSppBridge: NativeBluetoothSppBridge? = null
    private var usbSerialBridge: NativeUsbSerialBridge? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        // 1. Donanım Ses Kısma / Kulaklık Tuşu Kanalı
        keyChannel = MethodChannel(messenger, hardwareKeyChannel).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "setVolumeTriggerEnabled" -> {
                        volumeTriggerEnabled = call.argument<Boolean>("enabled") ?: true
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }

        // 2. Android Native YOLOv8n TFLite + GPU Delegate Kanalı (15 FPS)
        MethodChannel(messenger, yoloChannelName).setMethodCallHandler { call, result ->
            when (call.method) {
                "initialize" -> {
                    val modelPath = call.argument<String>("modelPath")
                        ?: "assets/models/yolov8n_float16.tflite"
                    val labelPath = call.argument<String>("labelPath")
                        ?: "assets/models/labels.txt"
                    yoloExecutor.execute {
                        try {
                            yoloEngine?.close()
                            yoloEngine = NativeYoloEngine(
                                context = applicationContext,
                                modelAssetPath = modelPath,
                                labelAssetPath = labelPath
                            )
                            mainHandler.post { result.success(true) }
                        } catch (e: Exception) {
                            mainHandler.post {
                                result.error(
                                    "YOLO_INIT_ERROR",
                                    e.localizedMessage ?: "TFLite model yüklenemedi",
                                    null
                                )
                            }
                        }
                    }
                }

                "detectYuv420" -> {
                    val engine = yoloEngine
                    if (engine == null) {
                        result.success(emptyList<Map<String, Any>>())
                        return@setMethodCallHandler
                    }
                    val yBytes = call.argument<ByteArray>("yBytes")
                    val uBytes = call.argument<ByteArray>("uBytes")
                    val vBytes = call.argument<ByteArray>("vBytes")
                    val width = call.argument<Int>("width") ?: 0
                    val height = call.argument<Int>("height") ?: 0
                    val yRowStride = call.argument<Int>("yRowStride") ?: width
                    val uvRowStride = call.argument<Int>("uvRowStride") ?: (width / 2)
                    val uvPixelStride = call.argument<Int>("uvPixelStride") ?: 1
                    val rotation = call.argument<Int>("rotation") ?: 90

                    if (yBytes == null || uBytes == null || vBytes == null || width <= 0 || height <= 0) {
                        result.success(emptyList<Map<String, Any>>())
                        return@setMethodCallHandler
                    }

                    yoloExecutor.execute {
                        try {
                            val detections = engine.detectYuv420(
                                yBytes = yBytes,
                                uBytes = uBytes,
                                vBytes = vBytes,
                                width = width,
                                height = height,
                                yRowStride = yRowStride,
                                uvRowStride = uvRowStride,
                                uvPixelStride = uvPixelStride,
                                rotationDegrees = rotation
                            )
                            mainHandler.post { result.success(detections) }
                        } catch (e: Exception) {
                            mainHandler.post {
                                result.error("YOLO_INFER_ERROR", e.localizedMessage, null)
                            }
                        }
                    }
                }

                "detectJpeg" -> {
                    val engine = yoloEngine
                    val jpegBytes = call.argument<ByteArray>("bytes")
                    if (engine == null || jpegBytes == null) {
                        result.success(emptyList<Map<String, Any>>())
                        return@setMethodCallHandler
                    }
                    yoloExecutor.execute {
                        try {
                            val detections = engine.detectJpeg(jpegBytes)
                            mainHandler.post { result.success(detections) }
                        } catch (e: Exception) {
                            mainHandler.post {
                                result.error("YOLO_JPEG_ERROR", e.localizedMessage, null)
                            }
                        }
                    }
                }

                "dispose" -> {
                    yoloExecutor.execute {
                        yoloEngine?.close()
                        yoloEngine = null
                        mainHandler.post { result.success(null) }
                    }
                }

                else -> result.notImplemented()
            }
        }

        // 3. ESP32 Sensör Akışı (Bluetooth SPP + USB-OTG Serial ayrı ayrı)
        bluetoothSppBridge = NativeBluetoothSppBridge(
            context = applicationContext,
            onLine = { line -> emitSensorEvent("line", "bluetooth", line = line) },
            onStatus = { connected, message ->
                emitSensorEvent("status", "bluetooth", connected = connected, message = message)
            }
        )

        usbSerialBridge = NativeUsbSerialBridge(
            context = applicationContext,
            onLine = { line -> emitSensorEvent("line", "usb", line = line) },
            onStatus = { connected, message ->
                emitSensorEvent("status", "usb", connected = connected, message = message)
            }
        )

        EventChannel(messenger, sensorStreamChannelName).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    sensorEventSink = events
                }

                override fun onCancel(arguments: Any?) {
                    sensorEventSink = null
                }
            }
        )

        MethodChannel(messenger, sensorControlChannelName).setMethodCallHandler { call, result ->
            when (call.method) {
                "startBluetooth" -> {
                    val name = call.argument<String>("deviceName") ?: "BlindVision_ESP32"
                    bluetoothSppBridge?.start(name)
                    result.success(true)
                }
                "stopBluetooth" -> {
                    bluetoothSppBridge?.stop()
                    result.success(true)
                }
                "listPairedBluetooth" -> {
                    result.success(bluetoothSppBridge?.listPairedDeviceNames() ?: emptyList<String>())
                }
                "startUsb" -> {
                    usbSerialBridge?.start()
                    result.success(true)
                }
                "stopUsb" -> {
                    usbSerialBridge?.stop()
                    result.success(true)
                }
                "listUsbDevices" -> {
                    result.success(usbSerialBridge?.listConnectedUsbDevices() ?: emptyList<String>())
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun emitSensorEvent(
        type: String,
        channel: String,
        line: String? = null,
        connected: Boolean? = null,
        message: String? = null
    ) {
        val payload = hashMapOf<String, Any>(
            "type" to type,
            "channel" to channel
        )
        if (line != null) payload["line"] = line
        if (connected != null) payload["connected"] = connected
        if (message != null) payload["message"] = message

        mainHandler.post {
            sensorEventSink?.success(payload)
        }
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if (volumeTriggerEnabled &&
            (keyCode == KeyEvent.KEYCODE_VOLUME_DOWN ||
                keyCode == KeyEvent.KEYCODE_HEADSETHOOK)
        ) {
            if (event?.repeatCount == 0) {
                keyChannel?.invokeMethod("onHardwareTrigger", "push_to_talk")
            }
            return true
        }
        return super.onKeyDown(keyCode, event)
    }

    override fun onDestroy() {
        bluetoothSppBridge?.stop()
        usbSerialBridge?.stop()
        yoloExecutor.execute {
            yoloEngine?.close()
            yoloEngine = null
        }
        yoloExecutor.shutdown()
        super.onDestroy()
    }
}
