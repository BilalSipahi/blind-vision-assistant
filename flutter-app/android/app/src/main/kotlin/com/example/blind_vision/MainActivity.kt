package com.example.blind_vision

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val BT_EVENT_CHANNEL = "com.example.blind_vision/bluetooth_distance"
        private const val BT_METHOD_CHANNEL = "com.example.blind_vision/bluetooth_control"
    }

    private var bluetoothBridge: BluetoothSppBridge? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val bridge = BluetoothSppBridge(applicationContext)
        bluetoothBridge = bridge

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, BT_EVENT_CHANNEL)
            .setStreamHandler(bridge)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, BT_METHOD_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        val deviceName = call.argument<String>("deviceName") ?: "BlindVision_ESP32"
                        bridge.start(deviceName)
                        result.success(true)
                    }
                    "stop" -> {
                        bridge.stop()
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        bluetoothBridge?.stop()
        bluetoothBridge = null
        super.onDestroy()
    }
}
