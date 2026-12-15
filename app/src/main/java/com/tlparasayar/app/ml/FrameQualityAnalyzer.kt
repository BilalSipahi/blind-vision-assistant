package com.tlparasayar.app.ml

import androidx.camera.core.ImageProxy
import com.tlparasayar.app.domain.model.QualityWarning
import com.tlparasayar.app.domain.model.TrackedBanknote

/**
 * Evaluates frame lighting quality from the YUV Y-plane and checks
 * whether active banknote bounding boxes overlap excessively.
 */
class FrameQualityAnalyzer {

    fun analyze(
        imageProxy: ImageProxy,
        trackedBanknotes: List<TrackedBanknote>
    ): QualityWarning {
        val avgLuminance = computeAverageLuminance(imageProxy)
        val hasLowLight = avgLuminance < LOW_LIGHT_THRESHOLD
        val hasOverlap = detectOverlap(trackedBanknotes)

        return QualityWarning(
            hasOverlap = hasOverlap,
            hasLowLight = hasLowLight,
            averageLuminance = avgLuminance
        )
    }

    private fun computeAverageLuminance(imageProxy: ImageProxy): Double {
        val yPlane = imageProxy.planes.firstOrNull() ?: return 255.0
        val buffer = yPlane.buffer.duplicate()
        buffer.rewind()

        val width = imageProxy.width
        val height = imageProxy.height
        val rowStride = yPlane.rowStride
        val pixelStride = yPlane.pixelStride
        val capacity = buffer.remaining()

        var sum = 0L
        var count = 0L

        var y = 0
        while (y < height) {
            val rowOffset = y * rowStride
            var x = 0
            while (x < width) {
                val idx = rowOffset + x * pixelStride
                if (idx < capacity) {
                    sum += (buffer.get(idx).toInt() and 0xFF)
                    count++
                }
                x += SAMPLE_STEP
            }
            y += SAMPLE_STEP
        }

        return if (count > 0) sum.toDouble() / count.toDouble() else 255.0
    }

    private fun detectOverlap(banknotes: List<TrackedBanknote>): Boolean {
        if (banknotes.size < 2) return false
        for (i in 0 until banknotes.size - 1) {
            for (j in i + 1 until banknotes.size) {
                if (banknotes[i].boundingBox.iou(banknotes[j].boundingBox) > OVERLAP_IOU_THRESHOLD) {
                    return true
                }
            }
        }
        return false
    }

    companion object {
        private const val LOW_LIGHT_THRESHOLD = 55.0
        private const val OVERLAP_IOU_THRESHOLD = 0.30f
        private const val SAMPLE_STEP = 8
    }
}
