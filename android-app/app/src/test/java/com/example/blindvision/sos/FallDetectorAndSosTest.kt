package com.example.blindvision.sos

import com.example.blindvision.reminder.ReminderVoiceCommand
import com.example.blindvision.reminder.TurkishReminderVoiceParser
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class FallDetectorAndSosTest {

    private val g = FallDetectorAlgorithm.GRAVITY_MS2

    @Test
    fun detectsClassicThreeStageFall() {
        val detector = FallDetectorAlgorithm()
        var t = 1_000L

        // Normal walking baseline
        for (i in 0 until 5) {
            assertNull(detector.onAccelerometerSample(0f, g, 0f, t))
            t += 20L
        }

        // Stage 1: Free-fall dip (~0.2g)
        assertNull(detector.onAccelerometerSample(0f, 0.2f * g, 0f, t))
        assertEquals(FallDetectorAlgorithm.State.FREE_FALL, detector.state)
        t += 180L

        // Stage 2: Hard ground impact (~3.1g)
        assertNull(detector.onAccelerometerSample(0f, 0f, 3.1f * g, t))
        assertEquals(FallDetectorAlgorithm.State.IMPACT_VERIFYING_STILLNESS, detector.state)
        t += 100L

        // Stage 3: Post-impact stillness (~1.0g lying flat on Z axis) over 2.3s
        var detected: FallDetectionEvent? = null
        while (t <= 4_000L && detected == null) {
            detected = detector.onAccelerometerSample(0.05f * g, 0.02f * g, 0.99f * g, t)
            t += 50L
        }

        assertNotNull(detected)
        assertTrue(detected!!.hadFreeFall)
        assertTrue(detected.peakImpactG >= 3.0f)
    }

    @Test
    fun ignoresNormalWalkingAndRunningOscillations() {
        val detector = FallDetectorAlgorithm()
        var t = 1_000L
        val patternG = listOf(0.8f, 1.3f, 1.7f, 1.1f, 0.75f, 1.9f, 1.0f)
        for (cycle in 0 until 20) {
            for (v in patternG) {
                assertNull(detector.onAccelerometerSample(0f, v * g, 0f, t))
                t += 40L
            }
        }
    }

    @Test
    fun cancelsWhenUserImmediatelyPicksUpPhoneAfterImpact() {
        val detector = FallDetectorAlgorithm()
        var t = 1_000L

        // Free-fall + impact
        assertNull(detector.onAccelerometerSample(0f, 0.2f * g, 0f, t))
        t += 150L
        assertNull(detector.onAccelerometerSample(0f, 2.9f * g, 0f, t))
        t += 600L // past settle window

        // User immediately grabs & waves phone (sustained > 1.7g motion)
        for (i in 0 until 10) {
            assertNull(detector.onAccelerometerSample(1.8f * g, 0.5f * g, 0f, t))
            t += 40L
        }

        assertEquals(FallDetectorAlgorithm.State.MONITORING, detector.state)
    }

    @Test
    fun parsesTurkishSosTriggerAndCancelCommands() {
        assertEquals(ReminderVoiceCommand.TriggerSos, TurkishReminderVoiceParser.parse("Acil durum"))
        assertEquals(ReminderVoiceCommand.TriggerSos, TurkishReminderVoiceParser.parse("Yardım çağır"))
        assertEquals(ReminderVoiceCommand.TriggerSos, TurkishReminderVoiceParser.parse("Düştüm yardım edin"))
        assertEquals(ReminderVoiceCommand.CancelSos, TurkishReminderVoiceParser.parse("İyiyim sorun yok"))
        assertEquals(ReminderVoiceCommand.CancelSos, TurkishReminderVoiceParser.parse("Yanlış alarm"))
    }
}
