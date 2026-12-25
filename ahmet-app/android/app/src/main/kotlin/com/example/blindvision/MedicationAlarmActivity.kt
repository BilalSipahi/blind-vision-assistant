package com.example.blindvision

import android.annotation.SuppressLint
import android.app.Activity
import android.graphics.Color
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.MotionEvent
import android.view.WindowManager
import android.widget.TextView

/**
 * Telefon kilitliyken açılan alarm ekranı. Ekranın tamamı tek düğmedir:
 * bir kez dokunma susturur, iki saniye basılı tutma "içtim" sayılır.
 *
 * Süre bilerek uzundur: cepteki kısa temas ilacı içilmiş göstermemeli.
 */
class MedicationAlarmActivity : Activity() {

    companion object {
        private const val HOLD_MS = 1_800L
        private const val TAP_MS = 600L

        @Volatile
        var isShown = false
            private set
    }

    private val handler = Handler(Looper.getMainLooper())
    private var pressedAt = 0L
    private val closer: () -> Unit = { runOnUiThread { finishAndRemoveTask() } }

    @SuppressLint("ClickableViewAccessibility")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        } else {
            @Suppress("DEPRECATION")
            window.addFlags(
                WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                    WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON,
            )
        }
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)

        val key = MedicationAlarmService.ringingSlot
        if (key == null) {
            finish()
            return
        }
        val label = MedicationAlarms.groups(this, key).firstOrNull()?.label.orEmpty()
        val names = MedicationAlarms.overdue(this, key, System.currentTimeMillis()).joinToString(", ")

        val view = TextView(this).apply {
            text = "$label ilacı\n\n$names\n\nDokun: sustur\nBasılı tut: içtim"
            textSize = 32f
            gravity = Gravity.CENTER
            setTextColor(Color.YELLOW)
            setBackgroundColor(Color.BLACK)
            setPadding(48, 48, 48, 48)
            // TalkBack bu ikisini kendi çift dokunma / basılı tutma hareketiyle çağırır.
            setOnClickListener { silence() }
            setOnLongClickListener {
                taken(key)
                true
            }
        }
        val hold = Runnable { taken(key) }
        view.setOnTouchListener { _, event ->
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    pressedAt = event.eventTime
                    handler.postDelayed(hold, HOLD_MS)
                }
                MotionEvent.ACTION_UP -> {
                    handler.removeCallbacks(hold)
                    if (event.eventTime - pressedAt < TAP_MS) silence()
                }
                MotionEvent.ACTION_CANCEL -> handler.removeCallbacks(hold)
            }
            true
        }
        setContentView(view)
        MedicationAlarmService.onFinished = closer
    }

    private fun silence() {
        MedicationAlarmService.silence()
        finishAndRemoveTask()
    }

    private fun taken(key: String) = MedicationAlarmService.taken(applicationContext, key)

    override fun onStart() {
        super.onStart()
        isShown = true
    }

    override fun onStop() {
        isShown = false
        super.onStop()
    }

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        if (MedicationAlarmService.onFinished === closer) MedicationAlarmService.onFinished = null
        super.onDestroy()
    }
}
