package com.example.blindvision.decision

import com.example.blindvision.detector.Detection
import com.example.blindvision.detector.DetectorFilterConfig
import com.example.blindvision.distance.DistanceEstimate
import com.example.blindvision.distance.DistanceProvider

enum class DirectionZone(val labelTr: String) {
    LEFT("Solda"),
    CENTER("Tam önünde"),
    RIGHT("Sağda")
}

data class NavigationDecision(
    val detection: Detection,
    val direction: DirectionZone,
    val priorityScore: Float,
    val isCritical: Boolean,
    val distanceEstimate: DistanceEstimate? = null
) {
    val rawLabel: String get() = detection.label
    val normalizedLabel: String get() = DetectorFilterConfig.normalizeClassName(detection.label)
}

/**
 * Evaluates raw [Detection] objects from [com.example.blindvision.detector.ObjectDetectorHelper],
 * assigns directional zones (`Solda`, `Tam önünde`, `Sağda`), scores proximity and hazard
 * criticality, and selects the single highest-priority obstacle per frame.
 */
class NavigationDecisionEngine(
    private val distanceProvider: DistanceProvider? = null,
    customClassWeights: Map<String, Float> = emptyMap(),
    private val criticalScoreThreshold: Float = DEFAULT_CRITICAL_SCORE_THRESHOLD
) {

    private val classCriticalityWeights: Map<String, Float> = buildMap {
        putAll(DEFAULT_CLASS_CRITICALITY_WEIGHTS)
        customClassWeights.forEach { (label, weight) ->
            put(DetectorFilterConfig.normalizeClassName(label), weight)
        }
    }

    fun calculateDirection(centerX: Float): DirectionZone = when {
        centerX < LEFT_BOUNDARY -> DirectionZone.LEFT
        centerX > RIGHT_BOUNDARY -> DirectionZone.RIGHT
        else -> DirectionZone.CENTER
    }

    /**
     * Evaluates all detections in the current frame and returns ONLY the single highest-priority
     * [NavigationDecision], or `null` if there are no detections.
     */
    fun evaluate(
        detections: List<Detection>,
        frameWidth: Int = 640,
        frameHeight: Int = 640
    ): NavigationDecision? {
        return rankDetections(detections, frameWidth, frameHeight).firstOrNull()
    }

    /**
     * Ranks all detections in descending priority order (used by [evaluate] and scene summaries).
     */
    fun rankDetections(
        detections: List<Detection>,
        frameWidth: Int = 640,
        frameHeight: Int = 640
    ): List<NavigationDecision> {
        if (detections.isEmpty()) return emptyList()

        return detections
            .map { detection -> scoreDetection(detection, frameWidth, frameHeight) }
            .sortedByDescending { it.priorityScore }
    }

    private fun scoreDetection(
        detection: Detection,
        frameWidth: Int,
        frameHeight: Int
    ): NavigationDecision {
        val box = detection.boundingBox
        val direction = calculateDirection(box.centerX)
        val normalizedLabel = DetectorFilterConfig.normalizeClassName(detection.label)

        // Proximity score: lower bottom edge (closer to user's feet) + larger box area
        val bottomProximity = box.bottom.coerceIn(0f, 1f)
        val areaProximity = (box.areaRatio / 0.35f).coerceIn(0f, 1f)
        val proximityScore = (bottomProximity * 0.65f) + (areaProximity * 0.35f)

        // Direction weight: "Tam önünde" receives strongest priority
        val directionMultiplier = when (direction) {
            DirectionZone.CENTER -> CENTER_DIRECTION_MULTIPLIER
            DirectionZone.LEFT, DirectionZone.RIGHT -> SIDE_DIRECTION_MULTIPLIER
        }

        // Critical class weight (hazards & primary navigation cues prioritized)
        val classWeight = classCriticalityWeights[normalizedLabel] ?: DEFAULT_UNKNOWN_CLASS_WEIGHT

        // Optional DistanceProvider boost (Term 1 heuristic or Term 2 JSN-SR04T ultrasonic)
        val distanceEstimate = distanceProvider?.estimateDistance(detection, frameWidth, frameHeight)
        val distanceBoost = if (distanceEstimate != null) {
            when {
                distanceEstimate.distanceMeters <= 1.0f -> 0.45f
                distanceEstimate.distanceMeters <= 2.0f -> 0.25f
                distanceEstimate.distanceMeters <= 3.0f -> 0.10f
                else -> 0f
            }
        } else {
            0f
        }

        // Slight confidence tie-breaker so stronger detections win among similar hazards
        val confidenceFactor = 0.85f + (detection.confidence.coerceIn(0f, 1f) * 0.15f)
        val priorityScore = ((proximityScore + distanceBoost) * directionMultiplier * classWeight) * confidenceFactor

        val isCriticalClass = classWeight >= HIGH_CRITICALITY_CLASS_THRESHOLD
        val isCritical = priorityScore >= criticalScoreThreshold ||
            (direction == DirectionZone.CENTER && isCriticalClass && bottomProximity >= 0.55f)

        return NavigationDecision(
            detection = detection,
            direction = direction,
            priorityScore = priorityScore,
            isCritical = isCritical,
            distanceEstimate = distanceEstimate
        )
    }

    companion object {
        const val LEFT_BOUNDARY = 0.33f
        const val RIGHT_BOUNDARY = 0.66f

        private const val CENTER_DIRECTION_MULTIPLIER = 1.60f
        private const val SIDE_DIRECTION_MULTIPLIER = 1.00f
        private const val DEFAULT_UNKNOWN_CLASS_WEIGHT = 1.00f
        private const val HIGH_CRITICALITY_CLASS_THRESHOLD = 1.35f
        const val DEFAULT_CRITICAL_SCORE_THRESHOLD = 1.45f

        /**
         * Criticality weights aligned with `app/src/main/assets/labels.txt` plus common
         * blind-navigation classes for forward compatibility.
         */
        val DEFAULT_CLASS_CRITICALITY_WEIGHTS: Map<String, Float> = mapOf(
            // Immediate physical hazards & vehicles
            "lubang" to 1.65f,
            "selokan" to 1.60f,
            "tangga" to 1.60f,
            "mobil" to 1.55f,
            "motor" to 1.55f,
            "palang gerbang" to 1.50f,
            "penghalang jalan" to 1.45f,
            "jalan rusak" to 1.40f,
            "zebra cross" to 1.45f,
            "yaya_gecidi" to 1.45f,
            // Secondary critical obstacles
            "tiang" to 1.35f,
            "orang" to 1.35f,
            "hambatan" to 1.30f,
            "gerobak" to 1.30f,
            "genangan air" to 1.25f,
            "pagar" to 1.20f,
            "pohon" to 1.20f,
            "pintu" to 1.15f,
            // Lower-urgency obstacles & turn cues
            "kursi" to 1.10f,
            "kotak sampah" to 1.05f,
            "pot" to 1.00f,
            "belokan kanan" to 1.10f,
            "belokan kiri" to 1.10f,
            // Forward-compatible extra labels
            "traffic light" to 1.50f,
            "tactile paving" to 1.40f
        )
    }
}
