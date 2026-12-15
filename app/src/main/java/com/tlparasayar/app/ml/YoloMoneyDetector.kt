package com.tlparasayar.app.ml

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Matrix
import android.os.SystemClock
import com.tlparasayar.app.domain.DenominationMapper
import com.tlparasayar.app.domain.model.BoundingBox
import com.tlparasayar.app.domain.model.RawDetection
import org.tensorflow.lite.Interpreter
import org.tensorflow.lite.gpu.CompatibilityList
import org.tensorflow.lite.gpu.GpuDelegate
import java.io.FileInputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.MappedByteBuffer
import java.nio.channels.FileChannel
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

/**
 * Real-time YOLOv8/YOLO11 LiteRT-Torch banknote detector.
 *
 * Input tensor: (1, 3, 640, 640) FLOAT32 NCHW (Channels-First, RGB normalized to 0f..1f).
 * Output tensor: (1, 10, 8400) FLOAT32 where channels 0..3 are (cx, cy, w, h) and 4..9 are class scores.
 *
 * Falls back safely to Demo Mode if assets/best_float16.tflite is missing or fails to initialize.
 */
class YoloMoneyDetector(
    private val context: Context,
    private val denominationMapper: DenominationMapper
) : AutoCloseable {

    private var interpreter: Interpreter? = null
    private var gpuDelegate: GpuDelegate? = null

    var isDemoMode: Boolean = false
        private set

    // Pre-allocated buffers to avoid per-frame GC allocations
    private val pixelBuffer = IntArray(INPUT_SIZE * INPUT_SIZE)
    private val nchwFloatArray = FloatArray(3 * INPUT_SIZE * INPUT_SIZE)
    private val inputBuffer: ByteBuffer = ByteBuffer
        .allocateDirect(1 * 3 * INPUT_SIZE * INPUT_SIZE * FLOAT_BYTE_SIZE)
        .order(ByteOrder.nativeOrder())

    private val outputBuffer: Array<Array<FloatArray>> = Array(1) {
        Array(OUTPUT_CHANNELS) { FloatArray(NUM_BOXES) }
    }

    private var demoFrameCounter = 0L

    init {
        initializeInterpreter()
    }

    private fun initializeInterpreter() {
        val modelBuffer = loadModelFileIfPresent()
        if (modelBuffer == null) {
            isDemoMode = true
            return
        }

        try {
            val options = Interpreter.Options()
            val compatList = CompatibilityList()
            if (compatList.isDelegateSupportedOnThisDevice) {
                val delegate = GpuDelegate()
                gpuDelegate = delegate
                options.addDelegate(delegate)
            } else {
                options.setNumThreads(4)
                options.setUseXNNPACK(true)
            }
            interpreter = Interpreter(modelBuffer, options)
            isDemoMode = false
        } catch (_: Throwable) {
            // Retry on CPU if GPU delegate fails on specific device drivers
            gpuDelegate?.close()
            gpuDelegate = null
            try {
                val cpuOptions = Interpreter.Options().apply {
                    setNumThreads(4)
                    setUseXNNPACK(true)
                }
                interpreter = Interpreter(modelBuffer, cpuOptions)
                isDemoMode = false
            } catch (_: Throwable) {
                interpreter?.close()
                interpreter = null
                isDemoMode = true
            }
        }
    }

    private fun loadModelFileIfPresent(): MappedByteBuffer? {
        return try {
            val assetList = context.assets.list("") ?: emptyArray()
            if (!assetList.contains(MODEL_ASSET_PATH)) {
                return null
            }
            context.assets.openFd(MODEL_ASSET_PATH).use { afd ->
                FileInputStream(afd.fileDescriptor).use { fis ->
                    val channel = fis.channel
                    channel.map(
                        FileChannel.MapMode.READ_ONLY,
                        afd.startOffset,
                        afd.declaredLength
                    )
                }
            }
        } catch (_: Throwable) {
            null
        }
    }

    fun detect(bitmap: Bitmap, rotationDegrees: Int): Pair<List<RawDetection>, Long> {
        val startMs = SystemClock.elapsedRealtime()

        if (isDemoMode || interpreter == null) {
            val simulated = generateDemoDetections()
            val elapsed = SystemClock.elapsedRealtime() - startMs
            return simulated to elapsed
        }

        val rotatedBitmap = rotateBitmapIfNeeded(bitmap, rotationDegrees)
        val scaledBitmap = if (rotatedBitmap.width == INPUT_SIZE && rotatedBitmap.height == INPUT_SIZE) {
            rotatedBitmap
        } else {
            Bitmap.createScaledBitmap(rotatedBitmap, INPUT_SIZE, INPUT_SIZE, true)
        }

        fillInputBufferNchw(scaledBitmap)

        val candidates = parseOutputTensor()
        val nmsDetections = applyAgnosticNms(candidates)
        val finalDetections = filterFalsePositiveBanknotes(rotatedBitmap, nmsDetections)

        if (scaledBitmap !== rotatedBitmap && scaledBitmap !== bitmap) {
            scaledBitmap.recycle()
        }
        if (rotatedBitmap !== bitmap) {
            rotatedBitmap.recycle()
        }

        val elapsedMs = SystemClock.elapsedRealtime() - startMs

        return finalDetections to elapsedMs
    }

    /**
     * Para-dışı nesne reddi (el/cilt, düz masa yansıması, aşırı ince/dev kutular).
     * Turuncu 50 TL (Cb~82) ve filigran krem şeridi (Cr~138) ile çakışmayan YCrCb sınırları kullanılır.
     */
    private fun filterFalsePositiveBanknotes(
        uprightBitmap: Bitmap,
        detections: List<RawDetection>
    ): List<RawDetection> {
        if (detections.isEmpty()) return detections
        val fw = uprightBitmap.width
        val fh = uprightBitmap.height
        if (fw < 32 || fh < 32) return detections

        val kept = ArrayList<RawDetection>(detections.size)
        for (det in detections) {
            val box = det.boundingBox
            val bwPx = box.width * fw
            val bhPx = box.height * fh
            if (bwPx < MIN_BANKNOTE_PX || bhPx < MIN_BANKNOTE_PX) continue
            if (box.area > MAX_BANKNOTE_AREA) continue
            val aspect = max(bwPx, bhPx) / max(min(bwPx, bhPx), 1f)
            if (aspect > MAX_BANKNOTE_ASPECT) continue

            val (texEnergy, skinRatio) = analyzeCropTextureAndSkin(uprightBitmap, box)
            // Düz/dokusuz masa, duvar veya tek renkli kart yansımalarını ele
            if (texEnergy < MIN_TEXTURE_ENERGY && det.confidence < 0.88f) continue
            // Pürüzsüz insan teni (el/bilek) kutularını ele (turuncu 50 TL'yi korur)
            if (det.confidence < 0.86f && texEnergy < 10.0f && skinRatio >= 0.42f) continue

            kept.add(det)
        }
        return kept
    }

    private fun analyzeCropTextureAndSkin(
        bitmap: Bitmap,
        box: BoundingBox
    ): Pair<Float, Float> {
        val fw = bitmap.width
        val fh = bitmap.height
        val x0 = (box.left * fw).toInt().coerceIn(0, fw - 1)
        val y0 = (box.top * fh).toInt().coerceIn(0, fh - 1)
        val x1 = (box.right * fw).toInt().coerceIn(x0 + 1, fw)
        val y1 = (box.bottom * fh).toInt().coerceIn(y0 + 1, fh)
        val cw = x1 - x0
        val ch = y1 - y0
        if (cw < 8 || ch < 8) return 0f to 0f

        val mx = (cw * 0.08f).toInt().coerceAtLeast(1)
        val my = (ch * 0.08f).toInt().coerceAtLeast(1)
        val ix0 = (x0 + mx).coerceAtMost(x1 - 2)
        val iy0 = (y0 + my).coerceAtMost(y1 - 2)
        val iw = (x1 - mx - ix0).coerceAtLeast(2)
        val ih = (y1 - my - iy0).coerceAtLeast(2)

        val gridW = 48
        val gridH = 36
        val gray = FloatArray(gridW * gridH)
        var skinCount = 0
        val total = gridW * gridH

        for (gy in 0 until gridH) {
            val sy = iy0 + (gy * ih) / gridH
            for (gx in 0 until gridW) {
                val sx = ix0 + (gx * iw) / gridW
                val px = bitmap.getPixel(sx, sy)
                val r = (px shr 16) and 0xFF
                val g = (px shr 8) and 0xFF
                val b = px and 0xFF

                val yVal = 0.299f * r + 0.587f * g + 0.114f * b
                val cr = 128f + 0.713f * (r - yVal)
                val cb = 128f + 0.564f * (b - yVal)
                gray[gy * gridW + gx] = yVal
                if (yVal > 60f && cr in 141f..168f && cb in 92f..126f) {
                    skinCount++
                }
            }
        }

        // Sobel gradyan büyüklüğü ortalaması (baskı dokusu)
        var gradSum = 0f
        var gradCnt = 0
        for (gy in 1 until gridH - 1) {
            for (gx in 1 until gridW - 1) {
                val idx = gy * gridW + gx
                val sobelX = (
                    -gray[idx - gridW - 1] + gray[idx - gridW + 1]
                        - 2f * gray[idx - 1] + 2f * gray[idx + 1]
                        - gray[idx + gridW - 1] + gray[idx + gridW + 1]
                    ) / 4f
                val sobelY = (
                    -gray[idx - gridW - 1] - 2f * gray[idx - gridW] - gray[idx - gridW + 1]
                        + gray[idx + gridW - 1] + 2f * gray[idx + gridW] + gray[idx + gridW + 1]
                    ) / 4f
                gradSum += hypot(sobelX.toDouble(), sobelY.toDouble()).toFloat()
                gradCnt++
            }
        }
        val texEnergy = if (gradCnt > 0) gradSum / gradCnt else 0f
        val skinRatio = skinCount.toFloat() / total.toFloat()
        return texEnergy to skinRatio
    }

    private fun rotateBitmapIfNeeded(source: Bitmap, rotationDegrees: Int): Bitmap {
        if (rotationDegrees == 0) return source
        val matrix = Matrix().apply { postRotate(rotationDegrees.toFloat()) }
        return Bitmap.createBitmap(source, 0, 0, source.width, source.height, matrix, true)
    }

    /**
     * Writes RGB pixels into inputBuffer in NCHW (1, 3, 640, 640) FLOAT32 layout:
     * all R/255f values, then all G/255f values, then all B/255f values.
     */
    private fun fillInputBufferNchw(bitmap: Bitmap) {
        bitmap.getPixels(pixelBuffer, 0, INPUT_SIZE, 0, 0, INPUT_SIZE, INPUT_SIZE)
        val planeSize = INPUT_SIZE * INPUT_SIZE
        val gOffset = planeSize
        val bOffset = planeSize * 2

        for (i in 0 until planeSize) {
            val pixel = pixelBuffer[i]
            nchwFloatArray[i] = ((pixel shr 16) and 0xFF) / 255f
            nchwFloatArray[gOffset + i] = ((pixel shr 8) and 0xFF) / 255f
            nchwFloatArray[bOffset + i] = (pixel and 0xFF) / 255f
        }

        inputBuffer.rewind()
        inputBuffer.asFloatBuffer().put(nchwFloatArray)
    }

    private fun parseOutputTensor(): List<RawDetection> {
        val detections = ArrayList<RawDetection>()
        val channels = outputBuffer[0]

        for (i in 0 until NUM_BOXES) {
            var bestClassIdx = -1
            var bestScore = 0f

            for (c in 0 until NUM_CLASSES) {
                val score = channels[4 + c][i]
                if (score > bestScore) {
                    bestScore = score
                    bestClassIdx = c
                }
            }

            if (bestClassIdx < 0 || bestScore < CONFIDENCE_THRESHOLD) {
                continue
            }

            var cx = channels[0][i]
            var cy = channels[1][i]
            var w = channels[2][i]
            var h = channels[3][i]

            // Normalize if coordinates are in pixel space (> 2f)
            if (cx > 2f || cy > 2f || w > 2f || h > 2f) {
                cx /= INPUT_SIZE.toFloat()
                cy /= INPUT_SIZE.toFloat()
                w /= INPUT_SIZE.toFloat()
                h /= INPUT_SIZE.toFloat()
            }

            val halfW = w / 2f
            val halfH = h / 2f
            val left = max(0f, min(1f, cx - halfW))
            val top = max(0f, min(1f, cy - halfH))
            val right = max(0f, min(1f, cx + halfW))
            val bottom = max(0f, min(1f, cy + halfH))

            if (right <= left || bottom <= top) {
                continue
            }

            val label = denominationMapper.labelForIndex(bestClassIdx)
            val amount = denominationMapper.amountForIndex(bestClassIdx)

            detections.add(
                RawDetection(
                    classIndex = bestClassIdx,
                    label = label,
                    amount = amount,
                    confidence = bestScore,
                    boundingBox = BoundingBox(left, top, right, bottom)
                )
            )
        }

        return detections
    }

    /**
     * Class-agnostic Non-Maximum Suppression (IoU > 0.45f) to prevent
     * the same banknote from being counted as multiple denominations simultaneously.
     */
    private fun applyAgnosticNms(detections: List<RawDetection>): List<RawDetection> {
        if (detections.size <= 1) return detections

        val sorted = detections.sortedByDescending { it.confidence }
        val kept = ArrayList<RawDetection>(sorted.size)

        for (candidate in sorted) {
            var suppressed = false
            for (accepted in kept) {
                if (candidate.boundingBox.iou(accepted.boundingBox) > NMS_IOU_THRESHOLD) {
                    suppressed = true
                    break
                }
            }
            if (!suppressed) {
                kept.add(candidate)
            }
        }

        return kept
    }

    private fun generateDemoDetections(): List<RawDetection> {
        demoFrameCounter++
        val idx200 = denominationMapper.labels.indexOfFirst {
            denominationMapper.amountForLabel(it) == 200.0
        }.coerceAtLeast(0)
        val idx50 = denominationMapper.labels.indexOfFirst {
            denominationMapper.amountForLabel(it) == 50.0
        }.coerceAtLeast(0)

        val jitter = ((demoFrameCounter % 6) - 3) * 0.002f
        return listOf(
            RawDetection(
                classIndex = idx200,
                label = denominationMapper.labelForIndex(idx200),
                amount = 200.0,
                confidence = 0.94f,
                boundingBox = BoundingBox(
                    left = 0.14f + jitter,
                    top = 0.24f,
                    right = 0.86f + jitter,
                    bottom = 0.46f
                )
            ),
            RawDetection(
                classIndex = idx50,
                label = denominationMapper.labelForIndex(idx50),
                amount = 50.0,
                confidence = 0.89f,
                boundingBox = BoundingBox(
                    left = 0.16f - jitter,
                    top = 0.52f,
                    right = 0.84f - jitter,
                    bottom = 0.72f
                )
            )
        )
    }

    override fun close() {
        interpreter?.close()
        interpreter = null
        gpuDelegate?.close()
        gpuDelegate = null
    }

    companion object {
        private const val MODEL_ASSET_PATH = "best_float16.tflite"
        private const val INPUT_SIZE = 640
        private const val FLOAT_BYTE_SIZE = 4
        private const val OUTPUT_CHANNELS = 10
        private const val NUM_CLASSES = 6
        private const val NUM_BOXES = 8400
        private const val CONFIDENCE_THRESHOLD = 0.75f
        private const val NMS_IOU_THRESHOLD = 0.45f
        private const val MIN_BANKNOTE_PX = 32f
        private const val MAX_BANKNOTE_AREA = 0.85f
        private const val MAX_BANKNOTE_ASPECT = 3.4f
        private const val MIN_TEXTURE_ENERGY = 4.5f
    }
}
