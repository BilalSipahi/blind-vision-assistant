package com.example.blindvision.detector

import java.util.Locale
import kotlin.math.max
import kotlin.math.min

/**
 * Immutable filtering and NMS parameters for [YoloPostProcessor] and [ObjectDetectorHelper].
 */
data class DetectorFilterConfig(
    val confidenceThreshold: Float = DEFAULT_CONFIDENCE_THRESHOLD,
    val iouThreshold: Float = DEFAULT_IOU_THRESHOLD,
    val ignoredClasses: Set<String> = emptySet(),
    val classThresholds: Map<String, Float> = emptyMap(),
    val classAgnosticNms: Boolean = true
) {
    internal val normalizedIgnoredClasses: Set<String> =
        ignoredClasses.mapTo(HashSet()) { normalizeClassName(it) }

    internal val normalizedClassThresholds: Map<String, Float> =
        classThresholds.entries.associate { (k, v) -> normalizeClassName(k) to v }

    fun isIgnored(label: String): Boolean =
        normalizeClassName(label) in normalizedIgnoredClasses

    fun thresholdFor(label: String): Float =
        normalizedClassThresholds[normalizeClassName(label)] ?: confidenceThreshold

    companion object {
        const val DEFAULT_CONFIDENCE_THRESHOLD = 0.45f
        const val DEFAULT_IOU_THRESHOLD = 0.45f

        fun normalizeClassName(name: String): String =
            name.trim().lowercase(Locale.ROOT)
    }
}

/**
 * Decodes YOLOv8 TFLite output tensors (`[1, 4 + numClasses, numAnchors]` or transposed
 * `[1, numAnchors, 4 + numClasses]`), applies class ignore rules, per-class confidence
 * thresholds, and IoU-based Non-Maximum Suppression (NMS).
 */
class YoloPostProcessor(
    private val labels: List<String>,
    private val inputSize: Int = 640
) {
    init {
        require(labels.isNotEmpty()) { "Labels must not be empty." }
        require(inputSize > 0) { "Input size must be positive." }
    }

    /**
     * Parses a channel-first YOLO output tensor with shape `[1, 4 + numClasses, numAnchors]`.
     */
    fun decodeChannelFirst(
        output: Array<Array<FloatArray>>,
        numChannels: Int,
        numAnchors: Int,
        config: DetectorFilterConfig = DetectorFilterConfig()
    ): List<Detection> {
        require(numChannels > 4) { "Expected more than 4 output channels, got $numChannels." }

        val classChannelLimit = min(numChannels - 4, labels.size)
        val candidates = ArrayList<Detection>()
        val batch = output[0]

        for (anchorIdx in 0 until numAnchors) {
            var bestScore = -1f
            var bestClassIdx = -1

            for (classIdx in 0 until classChannelLimit) {
                val score = batch[4 + classIdx][anchorIdx]
                if (score > bestScore) {
                    bestScore = score
                    bestClassIdx = classIdx
                }
            }

            if (bestClassIdx < 0) continue

            val label = labels[bestClassIdx]
            if (config.isIgnored(label)) continue

            val threshold = config.thresholdFor(label)
            if (bestScore < threshold) continue

            val rect = buildNormalizedRect(
                cxRaw = batch[0][anchorIdx],
                cyRaw = batch[1][anchorIdx],
                wRaw = batch[2][anchorIdx],
                hRaw = batch[3][anchorIdx]
            ) ?: continue

            candidates.add(
                Detection(
                    label = label,
                    classIndex = bestClassIdx,
                    confidence = bestScore,
                    boundingBox = rect
                )
            )
        }

        return applyNms(candidates, config.iouThreshold, config.classAgnosticNms)
    }

    /**
     * Parses a transposed YOLO output tensor with shape `[1, numAnchors, 4 + numClasses]`.
     */
    fun decodeAnchorFirst(
        output: Array<Array<FloatArray>>,
        numAnchors: Int,
        numChannels: Int,
        config: DetectorFilterConfig = DetectorFilterConfig()
    ): List<Detection> {
        require(numChannels > 4) { "Expected more than 4 output channels, got $numChannels." }

        val classChannelLimit = min(numChannels - 4, labels.size)
        val candidates = ArrayList<Detection>()
        val batch = output[0]

        for (anchorIdx in 0 until numAnchors) {
            val row = batch[anchorIdx]
            var bestScore = -1f
            var bestClassIdx = -1

            for (classIdx in 0 until classChannelLimit) {
                val score = row[4 + classIdx]
                if (score > bestScore) {
                    bestScore = score
                    bestClassIdx = classIdx
                }
            }

            if (bestClassIdx < 0) continue

            val label = labels[bestClassIdx]
            if (config.isIgnored(label)) continue

            val threshold = config.thresholdFor(label)
            if (bestScore < threshold) continue

            val rect = buildNormalizedRect(
                cxRaw = row[0],
                cyRaw = row[1],
                wRaw = row[2],
                hRaw = row[3]
            ) ?: continue

            candidates.add(
                Detection(
                    label = label,
                    classIndex = bestClassIdx,
                    confidence = bestScore,
                    boundingBox = rect
                )
            )
        }

        return applyNms(candidates, config.iouThreshold, config.classAgnosticNms)
    }

    private fun buildNormalizedRect(
        cxRaw: Float,
        cyRaw: Float,
        wRaw: Float,
        hRaw: Float
    ): NormalizedRect? {
        val isPixelScale = cxRaw > 1.0f || cyRaw > 1.0f || wRaw > 1.0f || hRaw > 1.0f
        val scale = if (isPixelScale) inputSize.toFloat() else 1.0f

        val cx = cxRaw / scale
        val cy = cyRaw / scale
        val w = wRaw / scale
        val h = hRaw / scale

        if (w <= 0f || h <= 0f) return null

        val left = (cx - w * 0.5f).coerceIn(0f, 1f)
        val top = (cy - h * 0.5f).coerceIn(0f, 1f)
        val right = (cx + w * 0.5f).coerceIn(0f, 1f)
        val bottom = (cy + h * 0.5f).coerceIn(0f, 1f)

        if (right <= left || bottom <= top) return null
        return NormalizedRect(left = left, top = top, right = right, bottom = bottom)
    }

    companion object {
        fun applyNms(
            detections: List<Detection>,
            iouThreshold: Float = DetectorFilterConfig.DEFAULT_IOU_THRESHOLD,
            classAgnostic: Boolean = true
        ): List<Detection> {
            if (detections.size <= 1) return detections

            val sorted = detections.sortedByDescending { it.confidence }.toMutableList()
            val selected = ArrayList<Detection>(sorted.size)

            while (sorted.isNotEmpty()) {
                val current = sorted.removeAt(0)
                selected.add(current)

                val iterator = sorted.iterator()
                while (iterator.hasNext()) {
                    val candidate = iterator.next()
                    val shouldCompare = classAgnostic || candidate.classIndex == current.classIndex
                    if (shouldCompare && calculateIoU(current.boundingBox, candidate.boundingBox) > iouThreshold) {
                        iterator.remove()
                    }
                }
            }
            return selected
        }

        fun calculateIoU(a: NormalizedRect, b: NormalizedRect): Float {
            val interLeft = max(a.left, b.left)
            val interTop = max(a.top, b.top)
            val interRight = min(a.right, b.right)
            val interBottom = min(a.bottom, b.bottom)

            val interWidth = max(0f, interRight - interLeft)
            val interHeight = max(0f, interBottom - interTop)
            val interArea = interWidth * interHeight
            if (interArea <= 0f) return 0f

            val unionArea = a.areaRatio + b.areaRatio - interArea
            return if (unionArea <= 0f) 0f else interArea / unionArea
        }
    }
}
