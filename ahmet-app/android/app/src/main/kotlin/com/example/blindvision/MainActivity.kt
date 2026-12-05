package com.example.blindvision

import android.os.Handler
import android.os.Looper
import android.view.KeyEvent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val hardwareKeyChannel = "com.blindvision/hardware_keys"
    private val yoloChannelName = "com.blindvision/yolo"

    private var keyChannel: MethodChannel? = null
    private var volumeTriggerEnabled: Boolean = true

    private val yoloExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var yoloEngine: NativeYoloEngine? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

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
        yoloExecutor.execute {
            yoloEngine?.close()
            yoloEngine = null
        }
        yoloExecutor.shutdown()
        super.onDestroy()
    }
}
