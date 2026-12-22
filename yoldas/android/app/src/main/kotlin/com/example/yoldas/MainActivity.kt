package com.example.yoldas

import android.content.Context
import android.os.Build
import android.os.Bundle
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Görme engelli kullanıcı ekranın karardığını fark etmez.
        // Ekran kapanınca uygulama arka plana geçer ve kamera kapanır, bu yüzden ekranı açık tutuyoruz.
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "yoldas/titresim")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "titret" -> {
                        val sure = (call.argument<Int>("sure") ?: 200).toLong()
                        result.success(titret(sure))
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun titresimMotoru(): Vibrator? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            (getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager)?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
        }

    /// Telefonun "dokunma geri bildirimi" ayarından bağımsız, gerçek titreşim.
    /// Titreşim motoru yoksa false döner, Dart tarafı yedek yönteme geçer.
    private fun titret(sure: Long): Boolean {
        val motor = titresimMotoru() ?: return false
        if (!motor.hasVibrator()) return false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            motor.vibrate(VibrationEffect.createOneShot(sure, VibrationEffect.DEFAULT_AMPLITUDE))
        } else {
            @Suppress("DEPRECATION")
            motor.vibrate(sure)
        }
        return true
    }
}
