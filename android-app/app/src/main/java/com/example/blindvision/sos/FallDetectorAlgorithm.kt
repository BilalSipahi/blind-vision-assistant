package com.example.blindvision.sos

import kotlin.math.abs
import kotlin.math.sqrt

data class FallDetectionEvent(
    val peakImpactG: Float,
    val hadFreeFall: Boolean,
    val timestampMs: Long
)

/**
 * Pure JVM 3-stage accelerometer fall detector:
 *
 * 1. Free-fall dip (< 0.45g) followed within 1.0s by hard impact (> 2.5g),
 *    OR a very severe direct impact (> 3.3g) for low-height slips.
 * 2. Post-impact settle window (500ms) followed by stillness verification (1700ms)
 *    where total acceleration stays near 1g (0.70g..1.30g) with low motion variance.
 * 3. Cooldown (20s) to prevent duplicate triggers.
 */
class FallDetectorAlgorithm(
    private val freeFallThresholdG: Float = DEFAULT_FREE_FALL_G,
    private val impactAfterFreeFallG: Float = DEFAULT_IMPACT_AFTER_FREE_FALL_G,
    private val directImpactThresholdG: Float = DEFAULT_DIRECT_IMPACT_G,
    private val maxFreeFallToImpactMs: Long = 1_000L,
    private val settleWindowMs: Long = 500L,
    private val stillnessRequiredMs: Long = 1_700L,
    private val cooldownMs: Long = 20_000L
) {
    enum class State {
        MONITORING,
        FREE_FALL,
        IMPACT_VERIFYING_STILLNESS
    }

    var state: State = State.MONITORING
        private set

    private var freeFallStartedMs: Long = 0L
    private var impactTimestampMs: Long = 0L
    private var peakImpactG: Float = 0f
    private var hadFreeFall: Boolean = false
    private var stillnessSampleCount: Int = 0
    private var disturbedSampleCount: Int = 0
    private var lastFallEmittedMs: Long = Long.MIN_VALUE

    fun reset() {
        state = State.MONITORING
        freeFallStartedMs = 0L
        impactTimestampMs = 0L
        peakImpactG = 0f
        hadFreeFall = false
        stillnessSampleCount = 0
        disturbedSampleCount = 0
    }

    /**
     * Feed a raw accelerometer sample in m/s^2 (including gravity) at [timestampMs].
     * Returns a [FallDetectionEvent] once all 3 stages confirm a fall, otherwise `null`.
     */
    fun onAccelerometerSample(x: Float, y: Float, z: Float, timestampMs: Long): FallDetectionEvent? {
        val magnitude = sqrt((x * x) + (y * y) + (z * z))
        val g = magnitude / GRAVITY_MS2

        if (lastFallEmittedMs != Long.MIN_VALUE && (timestampMs - lastFallEmittedMs) < cooldownMs) {
            return null
        }

        when (state) {
            State.MONITORING -> {
                if (g < freeFallThresholdG) {
                    state = State.FREE_FALL
                    freeFallStartedMs = timestampMs
                    hadFreeFall = true
                } else if (g >= directImpactThresholdG) {
                    enterImpactState(g, withFreeFall = false, timestampMs = timestampMs)
                }
            }

            State.FREE_FALL -> {
                val elapsed = timestampMs - freeFallStartedMs
                if (g >= impactAfterFreeFallG) {
                    enterImpactState(g, withFreeFall = true, timestampMs = timestampMs)
                } else if (elapsed > maxFreeFallToImpactMs) {
                    reset()
                }
            }

            State.IMPACT_VERIFYING_STILLNESS -> {
                if (g > peakImpactG) {
                    peakImpactG = g
                }
                val elapsedSinceImpact = timestampMs - impactTimestampMs

                // Ignore initial bounce right after hitting the ground
                if (elapsedSinceImpact < settleWindowMs) {
                    return null
                }

                // Check whether the device is now resting still near 1g
                val deviationFromOneG = abs(g - 1.0f)
                if (deviationFromOneG <= 0.30f) {
                    stillnessSampleCount += 1
                } else {
                    disturbedSampleCount += 1
                    // Sustained movement (e.g., user kept walking/running or immediately picked up phone)
                    if (disturbedSampleCount >= 6 && g > 1.55f) {
                        reset()
                        return null
                    }
                }

                if (elapsedSinceImpact >= (settleWindowMs + stillnessRequiredMs)) {
                    val totalPostSettle = stillnessSampleCount + disturbedSampleCount
                    val stillRatio = if (totalPostSettle > 0) {
                        stillnessSampleCount.toFloat() / totalPostSettle.toFloat()
                    } else {
                        0f
                    }
                    val event = if (stillnessSampleCount >= 5 && stillRatio >= 0.70f) {
                        lastFallEmittedMs = timestampMs
                        FallDetectionEvent(
                            peakImpactG = peakImpactG,
                            hadFreeFall = hadFreeFall,
                            timestampMs = timestampMs
                        )
                    } else {
                        null
                    }
                    reset()
                    return event
                }
            }
        }

        return null
    }

    private fun enterImpactState(g: Float, withFreeFall: Boolean, timestampMs: Long) {
        state = State.IMPACT_VERIFYING_STILLNESS
        impactTimestampMs = timestampMs
        peakImpactG = g
        hadFreeFall = withFreeFall
        stillnessSampleCount = 0
        disturbedSampleCount = 0
    }

    companion object {
        const val GRAVITY_MS2 = 9.80665f
        const val DEFAULT_FREE_FALL_G = 0.45f
        const val DEFAULT_IMPACT_AFTER_FREE_FALL_G = 2.50f
        const val DEFAULT_DIRECT_IMPACT_G = 3.30f
    }
}
