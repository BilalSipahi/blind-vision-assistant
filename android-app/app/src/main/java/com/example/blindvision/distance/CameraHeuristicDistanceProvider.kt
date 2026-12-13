package com.example.blindvision.distance

import com.example.blindvision.detector.Detection
import com.example.blindvision.detector.DetectorFilterConfig
import kotlin.math.sqrt

/**
 * Default Term-1 [DistanceProvider] using monocular camera bounding-box heuristics.
 *
 * Uses approximate real-world vertical heights when a class is known and safely falls back
 * to normalized bounding-box area ratios for any unknown class loaded from `labels.txt`.
 */
class CameraHeuristicDistanceProvider(
    private val verticalFocalRatio: Float = DEFAULT_VERTICAL_FOCAL_RATIO,
    private val minDistanceMeters: Float = DEFAULT_MIN_DISTANCE_METERS,
    private val maxDistanceMeters: Float = DEFAULT_MAX_DISTANCE_METERS,
    customClassHeightsMeters: Map<String, Float> = emptyMap()
) : DistanceProvider {

    private val classHeightsMeters: Map<String, Float> = buildMap {
        putAll(DEFAULT_CLASS_HEIGHTS_METERS)
        customClassHeightsMeters.forEach { (label, height) ->
            put(DetectorFilterConfig.normalizeClassName(label), height)
        }
    }

    override val source: DistanceSource = DistanceSource.CAMERA_HEURISTIC

    override fun isSensorConnected(): Boolean = true

    override fun estimateDistance(
        detection: Detection,
        frameWidth: Int,
        frameHeight: Int
    ): DistanceEstimate? {
        val box = detection.boundingBox
        val boxHeight = box.height
        val areaRatio = box.areaRatio
        if (boxHeight <= 0.001f || areaRatio <= 0.0001f) return null

        val normalizedLabel = DetectorFilterConfig.normalizeClassName(detection.label)
        val knownHeightMeters = classHeightsMeters[normalizedLabel]

        val rawMeters = if (knownHeightMeters != null) {
            (knownHeightMeters * verticalFocalRatio) / boxHeight
        } else {
            estimateFallbackMetersFromArea(areaRatio)
        }

        val clampedMeters = rawMeters.coerceIn(minDistanceMeters, maxDistanceMeters)
        return DistanceEstimate(
            distanceMeters = clampedMeters,
            source = DistanceSource.CAMERA_HEURISTIC,
            isReliable = knownHeightMeters != null
        )
    }

    private fun estimateFallbackMetersFromArea(areaRatio: Float): Float {
        // Inverse-square-root area approximation calibrated for handheld smartphone FOV
        val approxMeters = 0.72f / sqrt(areaRatio.coerceAtLeast(0.002f))
        return approxMeters.coerceIn(minDistanceMeters, maxDistanceMeters)
    }

    companion object {
        // Typical smartphone vertical FOV (~60-65 deg) -> f_y / image_height ≈ 0.85
        const val DEFAULT_VERTICAL_FOCAL_RATIO = 0.85f
        const val DEFAULT_MIN_DISTANCE_METERS = 0.3f
        const val DEFAULT_MAX_DISTANCE_METERS = 10.0f

        val DEFAULT_CLASS_HEIGHTS_METERS: Map<String, Float> = mapOf(
            "orang" to 1.70f,
            "mobil" to 1.50f,
            "motor" to 1.15f,
            "gerobak" to 1.35f,
            "pintu" to 2.00f,
            "pohon" to 2.50f,
            "tiang" to 2.40f,
            "pagar" to 1.20f,
            "palang gerbang" to 1.10f,
            "penghalang jalan" to 0.90f,
            "hambatan" to 0.90f,
            "kursi" to 0.85f,
            "kotak sampah" to 0.90f,
            "pot" to 0.65f,
            "tangga" to 1.20f,
            "lubang" to 0.45f,
            "selokan" to 0.50f,
            "genangan air" to 0.45f,
            "jalan rusak" to 0.50f,
            "zebra cross" to 0.60f,
            "belokan kanan" to 1.50f,
            "belokan kiri" to 1.50f
        )
    }
}
