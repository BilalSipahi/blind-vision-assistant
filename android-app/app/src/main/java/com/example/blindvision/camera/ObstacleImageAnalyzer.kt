package com.example.blindvision.camera

import android.graphics.Bitmap
import android.graphics.Matrix
import android.os.SystemClock
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import com.example.blindvision.decision.NavigationDecision
import com.example.blindvision.decision.NavigationDecisionEngine
import com.example.blindvision.detector.Detection
import com.example.blindvision.detector.ObjectDetectorHelper

/**
 * Snapshot produced for every analyzed CameraX frame.
 */
data class FrameAnalysisResult(
    val detections: List<Detection>,
    val rankedDecisions: List<NavigationDecision>,
    val topDecision: NavigationDecision?,
    val sourceWidth: Int,
    val sourceHeight: Int,
    val inferenceTimeMs: Long,
    val fps: Float
)

/**
 * CameraX [ImageAnalysis.Analyzer] designed to be paired with
 * [ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST].
 *
 * Rotates each frame according to [ImageProxy.getImageInfo] (`rotationDegrees`),
 * runs [ObjectDetectorHelper] + [NavigationDecisionEngine], tracks real-time FPS and
 * inference latency (ms), and guarantees [ImageProxy.close] in `finally`.
 */
class ObstacleImageAnalyzer(
    private val detector: ObjectDetectorHelper,
    private val decisionEngine: NavigationDecisionEngine,
    private val onResult: (FrameAnalysisResult) -> Unit,
    private val onError: (Throwable) -> Unit = {},
    private val crosswalkDetector: ObjectDetectorHelper? = null
) : ImageAnalysis.Analyzer {

    private var lastFrameTimestampNs: Long = 0L
    private var smoothedFps: Float = 0f
    private var frameCounter: Int = 0
    private var cachedCrosswalkDetections: List<Detection> = emptyList()

    override fun analyze(imageProxy: ImageProxy) {
        var rawBitmap: Bitmap? = null
        var rotatedBitmap: Bitmap? = null

        try {
            val nowNs = SystemClock.elapsedRealtimeNanos()
            val instantFps = if (lastFrameTimestampNs > 0L) {
                val deltaSec = (nowNs - lastFrameTimestampNs) / 1_000_000_000f
                if (deltaSec > 0f) 1f / deltaSec else 0f
            } else {
                0f
            }
            lastFrameTimestampNs = nowNs
            smoothedFps = if (smoothedFps == 0f) {
                instantFps
            } else {
                (smoothedFps * 0.75f) + (instantFps * 0.25f)
            }

            rawBitmap = imageProxy.toBitmap()
            val rotationDegrees = imageProxy.imageInfo.rotationDegrees
            rotatedBitmap = if (rotationDegrees != 0) {
                val matrix = Matrix().apply { postRotate(rotationDegrees.toFloat()) }
                Bitmap.createBitmap(
                    rawBitmap,
                    0,
                    0,
                    rawBitmap.width,
                    rawBitmap.height,
                    matrix,
                    true
                )
            } else {
                rawBitmap
            }

            val inferenceStartNs = SystemClock.elapsedRealtimeNanos()
            val primaryDetections = detector.detect(rotatedBitmap)
            if (crosswalkDetector != null) {
                if (frameCounter % 2 == 0) {
                    cachedCrosswalkDetections = crosswalkDetector.detect(rotatedBitmap)
                }
                frameCounter += 1
            } else {
                cachedCrosswalkDetections = emptyList()
            }
            val detections = if (cachedCrosswalkDetections.isEmpty()) {
                primaryDetections
            } else {
                primaryDetections + cachedCrosswalkDetections
            }
            val inferenceMs = (SystemClock.elapsedRealtimeNanos() - inferenceStartNs) / 1_000_000L

            val rankedDecisions = decisionEngine.rankDetections(
                detections = detections,
                frameWidth = rotatedBitmap.width,
                frameHeight = rotatedBitmap.height
            )

            onResult(
                FrameAnalysisResult(
                    detections = detections,
                    rankedDecisions = rankedDecisions,
                    topDecision = rankedDecisions.firstOrNull(),
                    sourceWidth = rotatedBitmap.width,
                    sourceHeight = rotatedBitmap.height,
                    inferenceTimeMs = inferenceMs,
                    fps = smoothedFps
                )
            )
        } catch (t: Throwable) {
            onError(t)
        } finally {
            if (rotatedBitmap != null && rotatedBitmap !== rawBitmap) {
                rotatedBitmap.recycle()
            }
            rawBitmap?.recycle()
            imageProxy.close()
        }
    }
}
