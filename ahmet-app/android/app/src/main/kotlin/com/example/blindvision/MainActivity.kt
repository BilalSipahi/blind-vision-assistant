package com.example.blindvision

import android.view.KeyEvent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val hardwareKeyChannel = "com.blindvision/hardware_keys"
    private var keyChannel: MethodChannel? = null
    private var volumeTriggerEnabled: Boolean = true

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        keyChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            hardwareKeyChannel
        ).also { channel ->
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
}
