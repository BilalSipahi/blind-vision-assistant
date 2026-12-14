package com.example.blindvision

import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.KeyEvent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : FlutterActivity() {
    private val hardwareKeyChannel = "com.blindvision/hardware_keys"
    private val yoloChannelName = "com.blindvision/yolo"
    private val sensorControlChannelName = "com.blindvision/sensor_control"
    private val sensorStreamChannelName = "com.blindvision/sensor_stream"
    private val deviceSensorsStreamChannelName = "com.blindvision/device_sensors"
    private val deviceSensorsControlChannelName = "com.blindvision/device_sensors_control"

    private var keyChannel: MethodChannel? = null
    private var volumeTriggerEnabled: Boolean = true

    private val aiExecutor = Executors.newSingleThreadExecutor()
    private val depthExecutor = Executors.newSingleThreadExecutor()
    private val depthRunning = AtomicBoolean(false)
    private val mainHandler = Handler(Looper.getMainLooper())
    private var yoloEngine: NativeYoloEngine? = null
    @Volatile
    private var depthEngine: NativeDepthEngine? = null
    private var coinEngine: NativeYoloEngine? = null
    private var banknoteEngine: NativeYoloEngine? = null
    private var frameCounter: Int = 0

    private var sensorEventSink: EventChannel.EventSink? = null
    private var bluetoothSppBridge: NativeBluetoothSppBridge? = null
    private var usbSerialBridge: NativeUsbSerialBridge? = null

    private var deviceSensorsEventSink: EventChannel.EventSink? = null
    private var deviceSensorsBridge: NativeDeviceSensorsBridge? = null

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

        // 2. Çift Yapay Zeka Kanalı: YOLOv8n-OIV7 (416x416, 601 sınıf) + MiDaS v2.1 Small (256x256 Derinlik)
        MethodChannel(messenger, yoloChannelName).setMethodCallHandler { call, result ->
            when (call.method) {
                "initialize" -> {
                    val modelPath = call.argument<String>("modelPath")
                        ?: "assets/models/yolo11s_bv30_416.tflite"
                    val labelPath = call.argument<String>("labelPath")
                        ?: "assets/models/labels_bv30.txt"
                    val metaPath = call.argument<String>("metaPath")
                        ?: "assets/models/bv30_meta.json"
                    val depthModelPath = call.argument<String>("depthModelPath")
                        ?: "assets/models/midas_v21_small_256.tflite"

                    aiExecutor.execute {
                        try {
                            val initStart = System.nanoTime()
                            yoloEngine?.close()
                            yoloEngine = NativeYoloEngine(
                                context = applicationContext,
                                modelAssetPath = modelPath,
                                labelAssetPath = labelPath,
                                metaAssetPath = metaPath
                            )
                            val yoloInitMs = (System.nanoTime() - initStart) / 1_000_000L
                            Log.i(
                                "BlindVisionAI",
                                "YOLO Init OK in ${yoloInitMs}ms (XNNPACK CPU) — MiDaS paralel başlatılıyor..."
                            )
                            frameCounter = 0
                            // YOLO anında hazır olur; kullanıcıyı hiç bekletmeden tespit başlar!
                            mainHandler.post { result.success(true) }

                            // MiDaS ayrı paralel iş parçacığında önbellekli GPU/CPU olarak başlar
                            depthExecutor.execute {
                                try {
                                    val dStart = System.nanoTime()
                                    depthEngine?.close()
                                    val loaded = NativeDepthEngine(
                                        context = applicationContext,
                                        modelAssetPath = depthModelPath
                                    )
                                    depthEngine = loaded
                                    val dMs = (System.nanoTime() - dStart) / 1_000_000L
                                    Log.i(
                                        "BlindVisionAI",
                                        "MiDaS Init OK in ${dMs}ms (gpu=${loaded.usingGpu})"
                                    )
                                } catch (e: Throwable) {
                                    Log.w("BlindVisionAI", "MiDaS yüklenemedi: ${e.message}")
                                    depthEngine = null
                                }
                            }
                        } catch (e: Exception) {
                            mainHandler.post {
                                result.error(
                                    "YOLO_INIT_ERROR",
                                    e.localizedMessage ?: "LiteRT model yüklenemedi",
                                    null
                                )
                            }
                        }
                    }
                }

                "detectFrameWithDepth" -> {
                    val yolo = yoloEngine
                    if (yolo == null) {
                        result.success(
                            mapOf(
                                "detections" to emptyList<Map<String, Any>>(),
                                "depth" to emptyMap<String, Any>()
                            )
                        )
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
                        result.success(
                            mapOf(
                                "detections" to emptyList<Map<String, Any>>(),
                                "depth" to emptyMap<String, Any>()
                            )
                        )
                        return@setMethodCallHandler
                    }

                    aiExecutor.execute {
                        try {
                            val t0 = System.nanoTime()
                            val depth = depthEngine
                            val currentFrame = frameCounter++

                            // MiDaS ayrı paralel iş parçacığında asenkron güncellenir -> YOLO'yu HİÇ bloklamaz!
                            if (depth != null && currentFrame % 2 == 0 && depthRunning.compareAndSet(false, true)) {
                                val yCopy = yBytes.copyOf()
                                val uCopy = uBytes.copyOf()
                                val vCopy = vBytes.copyOf()
                                depthExecutor.execute {
                                    try {
                                        depth.analyzeYuv420(
                                            yBytes = yCopy,
                                            uBytes = uCopy,
                                            vBytes = vCopy,
                                            width = width,
                                            height = height,
                                            yRowStride = yRowStride,
                                            uvRowStride = uvRowStride,
                                            uvPixelStride = uvPixelStride,
                                            rotationDegrees = rotation
                                        )
                                    } catch (_: Throwable) {
                                    } finally {
                                        depthRunning.set(false)
                                    }
                                }
                            }

                            val detections = yolo.detectYuv420(
                                yBytes = yBytes,
                                uBytes = uBytes,
                                vBytes = vBytes,
                                width = width,
                                height = height,
                                yRowStride = yRowStride,
                                uvRowStride = uvRowStride,
                                uvPixelStride = uvPixelStride,
                                rotationDegrees = rotation,
                                depthEngine = depth
                            )
                            val depthSummary = depth?.getLastSummary() ?: emptyMap()
                            val t1 = System.nanoTime()

                            if (currentFrame % 15 == 0) {
                                val yoloMs = (t1 - t0) / 1_000_000L
                                val topLabels = detections.take(3).joinToString(",") {
                                    "${it["label"]}:${String.format("%.2f", it["confidence"])}"
                                }
                                Log.i(
                                    "BlindVisionAI",
                                    "Frame #$currentFrame | yolo=${yoloMs}ms | depthReady=${depth != null} | det=${detections.size} [$topLabels]"
                                )
                            }

                            val payload = mapOf(
                                "detections" to detections,
                                "depth" to depthSummary
                            )
                            mainHandler.post { result.success(payload) }
                        } catch (e: Exception) {
                            mainHandler.post {
                                result.error("AI_INFER_ERROR", e.localizedMessage, null)
                            }
                        }
                    }
                }

                "detectJpeg" -> {
                    val yolo = yoloEngine
                    val jpegBytes = call.argument<ByteArray>("bytes")
                    if (yolo == null || jpegBytes == null) {
                        result.success(emptyList<Map<String, Any>>())
                        return@setMethodCallHandler
                    }
                    aiExecutor.execute {
                        try {
                            val detections = yolo.detectJpeg(jpegBytes)
                            mainHandler.post { result.success(detections) }
                        } catch (e: Exception) {
                            mainHandler.post {
                                result.error("YOLO_JPEG_ERROR", e.localizedMessage, null)
                            }
                        }
                    }
                }

                "detectCurrencyFrame" -> {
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

                    aiExecutor.execute {
                        try {
                            ensureCurrencyEnginesLoaded()
                            val combined = mutableListOf<Map<String, Any>>()
                            coinEngine?.detectYuv420(
                                yBytes = yBytes,
                                uBytes = uBytes,
                                vBytes = vBytes,
                                width = width,
                                height = height,
                                yRowStride = yRowStride,
                                uvRowStride = uvRowStride,
                                uvPixelStride = uvPixelStride,
                                rotationDegrees = rotation,
                                depthEngine = null
                            )?.forEach { item ->
                                val tagged = HashMap(item)
                                tagged["label"] = "coin_${item["label"]}"
                                combined.add(tagged)
                            }
                            banknoteEngine?.detectYuv420(
                                yBytes = yBytes,
                                uBytes = uBytes,
                                vBytes = vBytes,
                                width = width,
                                height = height,
                                yRowStride = yRowStride,
                                uvRowStride = uvRowStride,
                                uvPixelStride = uvPixelStride,
                                rotationDegrees = rotation,
                                depthEngine = null
                            )?.forEach { item ->
                                val tagged = HashMap(item)
                                tagged["label"] = "banknote_${item["label"]}"
                                combined.add(tagged)
                            }
                            mainHandler.post { result.success(combined) }
                        } catch (e: Exception) {
                            mainHandler.post {
                                result.error("CURRENCY_INFER_ERROR", e.localizedMessage, null)
                            }
                        }
                    }
                }

                "detectCurrencyJpeg" -> {
                    val jpegBytes = call.argument<ByteArray>("bytes")
                    if (jpegBytes == null) {
                        result.success(emptyList<Map<String, Any>>())
                        return@setMethodCallHandler
                    }
                    aiExecutor.execute {
                        try {
                            ensureCurrencyEnginesLoaded()
                            val combined = mutableListOf<Map<String, Any>>()
                            coinEngine?.detectJpeg(jpegBytes)?.forEach { item ->
                                val tagged = HashMap(item)
                                tagged["label"] = "coin_${item["label"]}"
                                combined.add(tagged)
                            }
                            banknoteEngine?.detectJpeg(jpegBytes)?.forEach { item ->
                                val tagged = HashMap(item)
                                tagged["label"] = "banknote_${item["label"]}"
                                combined.add(tagged)
                            }
                            mainHandler.post { result.success(combined) }
                        } catch (e: Exception) {
                            mainHandler.post {
                                result.error("CURRENCY_JPEG_ERROR", e.localizedMessage, null)
                            }
                        }
                    }
                }

                "dispose" -> {
                    aiExecutor.execute {
                        yoloEngine?.close()
                        yoloEngine = null
                        coinEngine?.close()
                        coinEngine = null
                        banknoteEngine?.close()
                        banknoteEngine = null
                        mainHandler.post { result.success(null) }
                    }
                    depthExecutor.execute {
                        depthEngine?.close()
                        depthEngine = null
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

        // 4. Dahili Telefon İvmeölçeri (Düşme Algılama -> Bulucu Sinyal)
        deviceSensorsBridge = NativeDeviceSensorsBridge(
            context = applicationContext,
            onEvent = { type, extra ->
                val payload = HashMap<String, Any>(extra)
                payload["type"] = type
                mainHandler.post {
                    deviceSensorsEventSink?.success(payload)
                }
            }
        )

        EventChannel(messenger, deviceSensorsStreamChannelName).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    deviceSensorsEventSink = events
                    deviceSensorsBridge?.start()
                }

                override fun onCancel(arguments: Any?) {
                    deviceSensorsEventSink = null
                    deviceSensorsBridge?.stop()
                }
            }
        )

        MethodChannel(messenger, deviceSensorsControlChannelName).setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> result.success(deviceSensorsBridge?.start() ?: false)
                "stop" -> {
                    deviceSensorsBridge?.stop()
                    result.success(true)
                }
                "acknowledgePickup" -> {
                    deviceSensorsBridge?.acknowledgePickup()
                    result.success(true)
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
        if (volumeTriggerEnabled) {
            if (keyCode == KeyEvent.KEYCODE_VOLUME_DOWN ||
                keyCode == KeyEvent.KEYCODE_HEADSETHOOK
            ) {
                if (event?.repeatCount == 0) {
                    keyChannel?.invokeMethod("onHardwareTrigger", "push_to_talk")
                }
                return true
            }
            if (keyCode == KeyEvent.KEYCODE_VOLUME_UP) {
                if (event?.repeatCount == 0) {
                    keyChannel?.invokeMethod("onHardwareTrigger", "describe_scene")
                }
                return true
            }
        }
        return super.onKeyDown(keyCode, event)
    }

    /**
     * TL Para Tanıma moduna girildiğinde madeni para (`tr_coins_yolov8_640.tflite`) ve
     * banknot (`tr_banknotes_yolov8.tflite`) motorlarını tembel (lazy) yükler.
     * Yürüyüş modunda sıfır bellek ve sıfır FPS maliyeti sağlar.
     */
    private fun ensureCurrencyEnginesLoaded() {
        if (coinEngine == null) {
            try {
                val t0 = System.nanoTime()
                coinEngine = NativeYoloEngine(
                    context = applicationContext,
                    modelAssetPath = "assets/models/tr_coins_yolov8_640.tflite",
                    labelAssetPath = "assets/models/labels_tr_coins.txt",
                    metaAssetPath = null,
                    confThreshold = 0.34f,
                    iouThreshold = 0.45f,
                    classAgnosticNms = true
                )
                Log.i("BlindVisionAI", "TR Coins YOLO Init OK in ${(System.nanoTime() - t0) / 1_000_000L}ms")
            } catch (e: Throwable) {
                Log.w("BlindVisionAI", "TR Coins modeli yüklenemedi: ${e.message}")
            }
        }
        if (banknoteEngine == null) {
            try {
                val t0 = System.nanoTime()
                banknoteEngine = NativeYoloEngine(
                    context = applicationContext,
                    modelAssetPath = "assets/models/tr_banknotes_yolov8.tflite",
                    labelAssetPath = "assets/models/labels_tr_banknotes.txt",
                    metaAssetPath = null,
                    confThreshold = 0.40f,
                    iouThreshold = 0.45f,
                    classAgnosticNms = true
                )
                Log.i("BlindVisionAI", "TR Banknotes YOLO Init OK in ${(System.nanoTime() - t0) / 1_000_000L}ms")
            } catch (e: Throwable) {
                Log.w("BlindVisionAI", "TR Banknotes modeli yüklenemedi: ${e.message}")
            }
        }
    }

    override fun onDestroy() {
        bluetoothSppBridge?.stop()
        usbSerialBridge?.stop()
        deviceSensorsBridge?.stop()
        aiExecutor.execute {
            yoloEngine?.close()
            yoloEngine = null
            coinEngine?.close()
            coinEngine = null
            banknoteEngine?.close()
            banknoteEngine = null
        }
        depthExecutor.execute {
            depthEngine?.close()
            depthEngine = null
        }
        aiExecutor.shutdown()
        depthExecutor.shutdown()
        super.onDestroy()
    }
}
