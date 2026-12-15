package com.tlparasayar.app.domain.model

import kotlin.math.max
import kotlin.math.min

/**
 * Normalized [0f..1f] axis-aligned bounding box in upright image coordinates.
 */
data class BoundingBox(
    val left: Float,
    val top: Float,
    val right: Float,
    val bottom: Float
) {
    val width: Float get() = max(0f, right - left)
    val height: Float get() = max(0f, bottom - top)
    val area: Float get() = width * height
    val centerX: Float get() = (left + right) / 2f
    val centerY: Float get() = (top + bottom) / 2f

    fun containsPoint(x: Float, y: Float): Boolean {
        return x in left..right && y in top..bottom
    }

    fun iou(other: BoundingBox): Float {
        val interLeft = max(left, other.left)
        val interTop = max(top, other.top)
        val interRight = min(right, other.right)
        val interBottom = min(bottom, other.bottom)

        val interW = max(0f, interRight - interLeft)
        val interH = max(0f, interBottom - interTop)
        val interArea = interW * interH
        if (interArea <= 0f) return 0f

        val unionArea = area + other.area - interArea
        return if (unionArea > 0f) interArea / unionArea else 0f
    }
}

/**
 * Single frame detection output from YOLO model after confidence filtering and agnostic NMS.
 */
data class RawDetection(
    val classIndex: Int,
    val label: String,
    val amount: Double,
    val confidence: Float,
    val boundingBox: BoundingBox,
    val isCoin: Boolean = false
)

/**
 * Temporally tracked banknote or coin with multi-frame voting state.
 */
data class TrackedBanknote(
    val trackId: Int,
    val classIndex: Int,
    val label: String,
    val amount: Double,
    val confidence: Float,
    val boundingBox: BoundingBox,
    val isConfirmed: Boolean,
    val votesInWindow: Int,
    val windowSize: Int,
    val isCoin: Boolean = false
)

/**
 * Aggregated count per banknote or coin denomination (e.g. 1x200 TL, 2x5 TL Madeni).
 */
data class DenominationCount(
    val amount: Double,
    val label: String,
    val count: Int,
    val isCoin: Boolean = false
)

/**
 * Frame-level quality diagnostics for overlap and ambient lighting.
 */
data class QualityWarning(
    val hasOverlap: Boolean = false,
    val hasLowLight: Boolean = false,
    val averageLuminance: Double = 255.0
)

/**
 * Recorded counting batch for Excel export and session history.
 */
data class CountBatchEntry(
    val index: Int,
    val timestampMillis: Long,
    val isAutoCaptured: Boolean,
    val countsByAmount: Map<Double, Int>,
    val banknoteCounts: Map<Double, Int> = emptyMap(),
    val coinCounts: Map<Double, Int> = emptyMap(),
    val batchTotal: Double,
    val cumulativeTotal: Double
)

/**
 * Immutable UI state consumed by Compose screens.
 */
data class MoneyUiState(
    val isInitializing: Boolean = true,
    val isDemoMode: Boolean = false,
    val isCoinOcrMode: Boolean = false,
    val coinEngineLabel: String = "",
    val sourceWidth: Int = 0,
    val sourceHeight: Int = 0,
    val trackedBanknotes: List<TrackedBanknote> = emptyList(),
    val instantTotal: Double = 0.0,
    val registerTotal: Double = 0.0,
    val denominationCounts: List<DenominationCount> = emptyList(),
    val qualityWarning: QualityWarning = QualityWarning(),
    val isFlashEnabled: Boolean = false,
    val isTtsEnabled: Boolean = true,
    val isAutoHoldEnabled: Boolean = true,
    val holdProgress: Float = 0f,
    val isWaitingForBatchChange: Boolean = false,
    val batchHistory: List<CountBatchEntry> = emptyList(),
    val inferenceTimeMs: Long = 0L
)
