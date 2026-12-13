package com.example.blindvision.detector

import android.graphics.RectF

/**
 * Pure-Kotlin normalized bounding box with coordinates in [0f..1f].
 */
data class NormalizedRect(
    val left: Float,
    val top: Float,
    val right: Float,
    val bottom: Float
) {
    val width: Float get() = (right - left).coerceAtLeast(0f)
    val height: Float get() = (bottom - top).coerceAtLeast(0f)
    val centerX: Float get() = (left + right) * 0.5f
    val centerY: Float get() = (top + bottom) * 0.5f
    val areaRatio: Float get() = width * height

    fun toRectF(): RectF = RectF(left, top, right, bottom)
}

/**
 * Single post-processed object detection produced by [ObjectDetectorHelper].
 */
data class Detection(
    val label: String,
    val classIndex: Int,
    val confidence: Float,
    val boundingBox: NormalizedRect
) {
    val normalizedCenterX: Float get() = boundingBox.centerX
    val normalizedCenterY: Float get() = boundingBox.centerY
    val boxAreaRatio: Float get() = boundingBox.areaRatio
}
