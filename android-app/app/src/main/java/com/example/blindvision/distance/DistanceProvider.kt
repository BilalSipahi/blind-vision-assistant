package com.example.blindvision.distance

import com.example.blindvision.detector.Detection
import java.io.Closeable
import kotlin.math.roundToInt

enum class DistanceSource {
    CAMERA_HEURISTIC,
    ULTRASONIC_JSN_SR04T,
    FUSED
}

data class DistanceEstimate(
    val distanceMeters: Float,
    val source: DistanceSource,
    val isReliable: Boolean = true
) {
    val distanceCm: Int get() = (distanceMeters * 100f).roundToInt()
}

/**
 * Abstraction for obstacle distance estimation.
 *
 * - Term 1 (31 Dec prototype): [CameraHeuristicDistanceProvider] estimates distance from
 *   bounding-box geometry.
 * - Term 2: Plug in a hardware-backed implementation (e.g. `JsnSr04tDistanceProvider`)
 *   reading the `JSN-SR04T` waterproof ultrasonic sensor without changing detector/caller code.
 */
interface DistanceProvider : Closeable {
    val source: DistanceSource

    fun isSensorConnected(): Boolean

    fun estimateDistance(
        detection: Detection,
        frameWidth: Int = 640,
        frameHeight: Int = 640
    ): DistanceEstimate?

    override fun close() {}
}
