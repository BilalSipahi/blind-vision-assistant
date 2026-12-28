package com.example.blindvision

import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.KeyEvent
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : FlutterActivity() {
    companion object {
        /** Uygulama ekranda mı? (ilaç alarmının ne söyleyeceğini belirler) */
        @Volatile
        var isVisible = false
            private set

        private const val LONG_PRESS_MS = 700L
    }

    override fun onStart() {
        super.onStart()
        isVisible = true
    }

    override fun onStop() {
        isVisible = false
        super.onStop()
    }

    private val hardwareKeyChannel = "com.blindvision/hardware_keys"
    private val yoloChannelName = "com.blindvision/yolo"
    private val sensorControlChannelName = "com.blindvision/sensor_control"
    private val sensorStreamChannelName = "com.blindvision/sensor_stream"
    private val deviceSensorsStreamChannelName = "com.blindvision/device_sensors"
    private val deviceSensorsControlChannelName = "com.blindvision/device_sensors_control"
    private val medicationChannelName = "com.blindvision/medication"
    private val foregroundServiceChannelName = "com.blindvision/foreground_service"
    private val speechChannelName = "com.blindvision/speech"
    private val beaconChannelName = "com.blindvision/beacon"
    private val speakerBeacon by lazy { PhoneSpeakerBeacon(applicationContext) }

    private var keyChannel: MethodChannel? = null
    private var volumeTriggerEnabled: Boolean = true

    /** Basılı tutulan tuşun uzun basma eylemi gönderildi mi? */
    private var longPressSent: Boolean = false

    private val aiExecutor = Executors.newSingleThreadExecutor()
    private val depthExecutor = Executors.newSingleThreadExecutor()
    private val depthRunning = AtomicBoolean(false)
    private val mainHandler = Handler(Looper.getMainLooper())
    private var yoloEngine: NativeYoloEngine? = null
    @Volatile
    private var depthEngine: NativeDepthEngine? = null
    private var currencyDetectorEngine: NativeYoloEngine? = null
    private var currencyVerifier: NativeCurrencyVerifier? = null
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

        // 1a. Konuşma tanıma telefonun içinde yapılabiliyor mu?
        MethodChannel(messenger, speechChannelName).setMethodCallHandler { call, result ->
            when (call.method) {
                "onDeviceStatus" -> try {
                    OnDeviceSpeech.status(this) { result.success(it) }
                } catch (e: Exception) {
                    Log.w("Speech", "Telefonda tanıma durumu öğrenilemedi", e)
                    result.success(OnDeviceSpeech.UNSUPPORTED)
                }
                else -> result.notImplemented()
            }
        }

        // 1a2. Düşen telefonun bulucu sesi: her zaman telefonun hoparlöründen
        MethodChannel(messenger, beaconChannelName).setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> try {
                    result.success(
                        speakerBeacon.start(call.argument<ByteArray>("wav")!!, call.argument<Int>("periodMs")!!)
                    )
                } catch (e: Exception) {
                    Log.w("Beacon", "Bulucu ses telefon hoparlöründen çalınamadı", e)
                    speakerBeacon.stop()
                    result.success(false)
                }
                "stop" -> {
                    speakerBeacon.stop()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        // 1b. Ekran kapalıyken rehberliği sürdüren kamera + mikrofon ön plan servisi
        val foregroundChannel = MethodChannel(messenger, foregroundServiceChannelName)
        GuidanceForegroundService.onStoppedByUser = {
            mainHandler.post { foregroundChannel.invokeMethod("onStoppedByUser", null) }
        }
        // Ön plan servisi yokken ekran kararırsa Android kamerayı kapatır ve görme
        // engelli kullanıcı bunu fark etmez: o durumda ekran açık tutulur. Servis
        // çalışıyorsa ekran kapanabilir (cepte yanlış dokunma ve pil için daha iyi).
        GuidanceForegroundService.onRunningChanged = { running ->
            mainHandler.post { applyKeepScreenOn(!running) }
        }
        applyKeepScreenOn(!GuidanceForegroundService.isRunning)
        foregroundChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> result.success(
                    GuidanceForegroundService.start(
                        applicationContext,
                        camera = call.argument<Boolean>("camera") ?: false,
                        microphone = call.argument<Boolean>("microphone") ?: false,
                    )
                )
                "stop" -> {
                    GuidanceForegroundService.stop(applicationContext)
                    result.success(null)
                }
                "isRunning" -> result.success(GuidanceForegroundService.isRunning)
                else -> result.notImplemented()
            }
        }

        // 1c. İlaç hatırlatıcı: kayıt ve alarm Android tarafında tutulur
        val medicationChannel = MethodChannel(messenger, medicationChannelName)
        MedicationAlarmService.onRingingChanged = { ringing ->
            mainHandler.post { medicationChannel.invokeMethod("onRinging", ringing) }
        }
        // Uygulama "zorla durdur" ile kapatıldıysa alarmlar silinmiştir; yeniden kur.
        MedicationAlarms.rescheduleAll(applicationContext)
        medicationChannel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "load" -> {
                        val ringing = MedicationAlarmService.ringingSlot
                        result.success(
                            mapOf(
                                "plan" to MedicationAlarms.planJson(applicationContext),
                                "ringingSlot" to ringing,
                            )
                        )
                    }
                    "save" -> {
                        val plan = call.argument<String>("plan") ?: error("plan gerekli")
                        check(MedicationAlarms.savePlan(applicationContext, plan)) { "Kayıt yazılamadı" }
                        MedicationAlarmService.stopIfNothingDue(applicationContext)
                        val audio = getSystemService(AUDIO_SERVICE) as android.media.AudioManager
                        val stream = android.media.AudioManager.STREAM_ALARM
                        val notifications =
                            getSystemService(NOTIFICATION_SERVICE) as android.app.NotificationManager
                        result.success(
                            mapOf(
                                "volumePercent" to audio.getStreamVolume(stream) * 100 /
                                    maxOf(1, audio.getStreamMaxVolume(stream)),
                                "exactAlarms" to MedicationAlarms.canUseExact(applicationContext),
                                "notifications" to notifications.areNotificationsEnabled(),
                            )
                        )
                    }
                    "silence" -> {
                        MedicationAlarmService.silence()
                        result.success(null)
                    }
                    "defer" -> {
                        MedicationAlarmService.ringingSlot?.let { key ->
                            MedicationAlarms.deferRing(
                                applicationContext, key, System.currentTimeMillis(), 60_000L
                            )
                        }
                        MedicationAlarmService.silence()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                Log.e("IlacAlarmi", "Kanal hatası: ${call.method}", e)
                result.error("MEDICATION_ERROR", e.message, null)
            }
        }

        // 2. Çift Yapay Zeka Kanalı: YOLOv8n-OIV7 (416x416, 601 sınıf) + MiDaS v2.1 Small (256x256 Derinlik)
        MethodChannel(messenger, yoloChannelName).setMethodCallHandler { call, result ->
            when (call.method) {
                "initialize" -> {
                    val modelPath = call.argument<String>("modelPath")
                        ?: "assets/models/yolo11s_bv40_416.tflite"
                    val labelPath = call.argument<String>("labelPath")
                        ?: "assets/models/labels_bv40.txt"
                    val metaPath = call.argument<String>("metaPath")
                        ?: "assets/models/bv40_meta.json"
                    val depthModelPath = call.argument<String>("depthModelPath")
                        ?: "assets/models/midas_v21_small_256.tflite"
                    // "none": derinlik istenmiyor, "keep": yüklüyse dokunma, "reload": baştan yükle
                    val depthMode = call.argument<String>("depth") ?: "reload"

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

                            if (depthMode == "none" || (depthMode == "keep" && depthEngine != null)) return@execute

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
                    if (yoloEngine == null) {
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
                            // Kare sırada beklerken mod değişip model kapanmış olabilir;
                            // yukarıda görülen değil, şu an yüklü olan model kullanılır.
                            val yolo = yoloEngine
                            if (yolo == null) {
                                mainHandler.post {
                                    result.success(
                                        mapOf(
                                            "detections" to emptyList<Map<String, Any>>(),
                                            "depth" to emptyMap<String, Any>()
                                        )
                                    )
                                }
                                return@execute
                            }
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
                    val jpegBytes = call.argument<ByteArray>("bytes")
                    if (yoloEngine == null || jpegBytes == null) {
                        result.success(emptyList<Map<String, Any>>())
                        return@setMethodCallHandler
                    }
                    aiExecutor.execute {
                        try {
                            val detections = yoloEngine?.detectJpeg(jpegBytes) ?: emptyList()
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
                            val det = currencyDetectorEngine
                            val raw = det?.detectYuv420(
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
                            ) ?: emptyList()
                            val verified = if (det != null && currencyVerifier != null) {
                                currencyVerifier!!.verifyDetections(det, raw)
                            } else {
                                raw
                            }
                            mainHandler.post { result.success(verified) }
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
                            val det = currencyDetectorEngine
                            val raw = det?.detectJpeg(jpegBytes) ?: emptyList()
                            val verified = if (det != null && currencyVerifier != null) {
                                currencyVerifier!!.verifyDetections(det, raw)
                            } else {
                                raw
                            }
                            mainHandler.post { result.success(verified) }
                        } catch (e: Exception) {
                            mainHandler.post {
                                result.error("CURRENCY_JPEG_ERROR", e.localizedMessage, null)
                            }
                        }
                    }
                }

                // Mod değişince: o modun kullanmadığı modeller bellekten atılır.
                "release" -> {
                    val vision = call.argument<Boolean>("vision") ?: false
                    val currency = call.argument<Boolean>("currency") ?: false
                    aiExecutor.execute {
                        if (vision) {
                            yoloEngine?.close()
                            yoloEngine = null
                            // Sıradaki kareler kapanan derinlik modelini görmesin diye
                            // önce bağlantı kesilir, sonra kendi sırasında kapatılır.
                            val oldDepth = depthEngine
                            depthEngine = null
                            depthExecutor.execute { oldDepth?.close() }
                        }
                        if (currency) {
                            currencyDetectorEngine?.close()
                            currencyDetectorEngine = null
                            currencyVerifier?.close()
                            currencyVerifier = null
                        }
                        mainHandler.post { result.success(null) }
                    }
                }

                "dispose" -> {
                    aiExecutor.execute {
                        yoloEngine?.close()
                        yoloEngine = null
                        currencyDetectorEngine?.close()
                        currencyDetectorEngine = null
                        currencyVerifier?.close()
                        currencyVerifier = null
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

    private fun applyKeepScreenOn(keepOn: Boolean) {
        if (keepOn) {
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
        Log.i("OnPlanServisi", if (keepOn) "Ekran açık tutuluyor" else "Ekran kapanabilir (servis çalışıyor)")
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if (volumeTriggerEnabled) {
            if (keyCode == KeyEvent.KEYCODE_VOLUME_DOWN ||
                keyCode == KeyEvent.KEYCODE_HEADSETHOOK
            ) {
                // Kısa basma bırakınca konuşmayı açar; basılı tutmak süren işi durdurur.
                if (event?.repeatCount == 0) {
                    longPressSent = false
                } else if (!longPressSent && event != null && event.eventTime - event.downTime >= LONG_PRESS_MS) {
                    longPressSent = true
                    keyChannel?.invokeMethod("onHardwareTrigger", "stop_active")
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

    override fun onKeyUp(keyCode: Int, event: KeyEvent?): Boolean {
        if (volumeTriggerEnabled &&
            (keyCode == KeyEvent.KEYCODE_VOLUME_DOWN || keyCode == KeyEvent.KEYCODE_HEADSETHOOK)
        ) {
            if (!longPressSent) keyChannel?.invokeMethod("onHardwareTrigger", "push_to_talk")
            return true
        }
        return super.onKeyUp(keyCode, event)
    }

    /**
     * TL Para Tanıma moduna girildiğinde 3 aşamalı hibrit para tanıma motorunu tembel (lazy) yükler:
     * 1) Stage-1 Birleşik 12-sınıflı `YOLO11s` (`tr_currency_yolo11s_640.tflite`)
     * 2) Stage-2 YOLO Dışı `MobileNetV3-Large` doğrulayıcı + `NOT_MONEY` kapısı (`tr_currency_verifier_224.tflite`)
     * 3) Stage-3 Fiziksel bimetalik halka polaritesi (`50 kr` vs `1 TL / 5 TL`).
     * Yürüyüş modunda sıfır bellek ve sıfır FPS maliyeti sağlar.
     */
    private fun ensureCurrencyEnginesLoaded() {
        if (currencyDetectorEngine == null) {
            try {
                val t0 = System.nanoTime()
                currencyDetectorEngine = NativeYoloEngine(
                    context = applicationContext,
                    modelAssetPath = "assets/models/tr_currency_yolo11s_640.tflite",
                    labelAssetPath = "assets/models/labels_tr_currency.txt",
                    metaAssetPath = null,
                    confThreshold = 0.28f,
                    iouThreshold = 0.48f,
                    classAgnosticNms = true,
                    retainRgbCache = true
                )
                Log.i("BlindVisionAI", "TR Currency Stage-1 YOLO11s Init OK in ${(System.nanoTime() - t0) / 1_000_000L}ms")
            } catch (e: Throwable) {
                Log.w("BlindVisionAI", "TR Currency Stage-1 yüklenemedi: ${e.message}")
            }
        }
        if (currencyVerifier == null) {
            try {
                val t0 = System.nanoTime()
                currencyVerifier = NativeCurrencyVerifier(
                    context = applicationContext,
                    modelAssetPath = "assets/models/tr_currency_verifier_224.tflite",
                    labelAssetPath = "assets/models/labels_tr_currency_verifier.txt"
                )
                Log.i("BlindVisionAI", "TR Currency Stage-2 MobileNetV3 Verifier Init OK in ${(System.nanoTime() - t0) / 1_000_000L}ms")
            } catch (e: Throwable) {
                Log.w("BlindVisionAI", "TR Currency Stage-2 doğrulayıcı yüklenemedi: ${e.message}")
            }
        }
    }

    override fun onDestroy() {
        GuidanceForegroundService.onStoppedByUser = null
        GuidanceForegroundService.onRunningChanged = null
        MedicationAlarmService.onRingingChanged = null
        // Etkinlik kapanıyorsa (geri tuşu) kamerayı tutan servis de kapansın.
        if (isFinishing) GuidanceForegroundService.stop(applicationContext)
        bluetoothSppBridge?.stop()
        usbSerialBridge?.stop()
        deviceSensorsBridge?.stop()
        speakerBeacon.stop()
        aiExecutor.execute {
            yoloEngine?.close()
            yoloEngine = null
            currencyDetectorEngine?.close()
            currencyDetectorEngine = null
            currencyVerifier?.close()
            currencyVerifier = null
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
