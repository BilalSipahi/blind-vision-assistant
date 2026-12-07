package com.example.blindvision

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import io.flutter.FlutterInjector
import org.tensorflow.lite.Interpreter
import org.tensorflow.lite.gpu.CompatibilityList
import org.tensorflow.lite.gpu.GpuDelegate
import java.io.FileInputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.MappedByteBuffer
import java.nio.channels.FileChannel
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Android Native YOLOv8n (LiteRT + GPU Delegate) motoru.
 *
 * Oran koruyucu (Letterbox) ön işleme uygular:
 * - Kamera görüntüsünü 640x640 tensöre ezmeden/yamultmadan yerleştirir (kenarlara
 *   standart YOLO gri dolgusu 114/255 ekler).
 * - Çıktı kutularını tekrar orijinal kamera çerçevesinin [0.0, 1.0] piksel
 *   koordinatlarına geri haritalar (sıfır kutu kayması).
 */
class NativeYoloEngine(
    context: Context,
    modelAssetPath: String = "assets/models/yolov8n.tflite",
    labelAssetPath: String = "assets/models/labels.txt",
    private val confThreshold: Float = 0.25f,
    private val iouThreshold: Float = 0.45f
) {
    private val inputSize = 640
    private val letterboxGrayNorm = 114.0f / 255.0f
    private val letterboxGrayRgb = (114 shl 16) or (114 shl 8) or 114

    private val interpreter: Interpreter
    private val labels: List<String>
    private var gpuDelegate: GpuDelegate? = null

    private var numElements = 8400
    private var numChannels = 84
    private var isTransposed = false
    private var isNCHW = false

    // Son kareye ait letterbox ters-dönüşüm parametreleri (tek thread yoloExecutor içinde kullanılır)
    private var lastPadX = 0f
    private var lastPadY = 0f
    private var lastScaledW = 640f
    private var lastScaledH = 640f

    private val inputBuffer: ByteBuffer =
        ByteBuffer.allocateDirect(4 * inputSize * inputSize * 3).apply {
            order(ByteOrder.nativeOrder())
        }
    private val intValues = IntArray(inputSize * inputSize)

    private var outputNotTransposed: Array<Array<FloatArray>>? = null
    private var outputTransposed: Array<Array<FloatArray>>? = null

    private data class Candidate(
        val label: String,
        val conf: Float,
        val left: Float,
        val top: Float,
        val right: Float,
        val bottom: Float
    )

    init {
        val loader = FlutterInjector.instance().flutterLoader()
        val resolvedModel = loader.getLookupKeyForAsset(modelAssetPath)
        val resolvedLabels = loader.getLookupKeyForAsset(labelAssetPath)

        val options = Interpreter.Options()
        try {
            val compatList = CompatibilityList()
            if (compatList.isDelegateSupportedOnThisDevice) {
                val delegate = GpuDelegate(compatList.bestOptionsForThisDevice)
                gpuDelegate = delegate
                options.addDelegate(delegate)
            } else {
                options.setNumThreads(4)
            }
        } catch (_: Exception) {
            options.setNumThreads(4)
        }

        val modelBuffer = loadMappedModel(context, resolvedModel)
        interpreter = Interpreter(modelBuffer, options)
        labels = loadLabels(context, resolvedLabels)

        val inputShape = interpreter.getInputTensor(0).shape()
        isNCHW = (inputShape.size == 4 && inputShape[1] == 3)

        val outputShape = interpreter.getOutputTensor(0).shape()
        if (outputShape.size == 3) {
            if (outputShape[1] == 84 || outputShape[1] < outputShape[2]) {
                numChannels = outputShape[1]
                numElements = outputShape[2]
                isTransposed = false
            } else {
                numElements = outputShape[1]
                numChannels = outputShape[2]
                isTransposed = true
            }
        }

        if (!isTransposed) {
            outputNotTransposed = Array(1) { Array(numChannels) { FloatArray(numElements) } }
        } else {
            outputTransposed = Array(1) { Array(numElements) { FloatArray(numChannels) } }
        }
    }

    /**
     * Android Camera2 YUV_420_888 düzlemlerinden oran koruyucu (letterbox) 640x640
     * RGB tensör doldurup çıkarım yapar.
     */
    fun detectYuv420(
        yBytes: ByteArray,
        uBytes: ByteArray,
        vBytes: ByteArray,
        width: Int,
        height: Int,
        yRowStride: Int,
        uvRowStride: Int,
        uvPixelStride: Int,
        rotationDegrees: Int
    ): List<Map<String, Any>> {
        fillInputBufferFromYuvLetterbox(
            yBytes = yBytes,
            uBytes = uBytes,
            vBytes = vBytes,
            srcW = width,
            srcH = height,
            yRowStride = yRowStride,
            uvRowStride = uvRowStride,
            uvPixelStride = uvPixelStride,
            rotation = rotationDegrees
        )
        return runInference()
    }

    /** Tek kare JPEG fotoğraf (Bas-Konuş anlık sorgusu vb.) üzerinde letterbox çıkarım yapar. */
    fun detectJpeg(jpegBytes: ByteArray): List<Map<String, Any>> {
        val raw = BitmapFactory.decodeByteArray(jpegBytes, 0, jpegBytes.size) ?: return emptyList()
        fillInputBufferFromBitmapLetterbox(raw)
        raw.recycle()
        return runInference()
    }

    private fun updateLetterboxParams(rotW: Int, rotH: Int): Float {
        val scale = min(inputSize.toFloat() / rotW.toFloat(), inputSize.toFloat() / rotH.toFloat())
        val scaledW = (rotW * scale).roundToInt().coerceIn(1, inputSize)
        val scaledH = (rotH * scale).roundToInt().coerceIn(1, inputSize)
        val padX = (inputSize - scaledW) / 2
        val padY = (inputSize - scaledH) / 2

        lastPadX = padX.toFloat()
        lastPadY = padY.toFloat()
        lastScaledW = scaledW.toFloat()
        lastScaledH = scaledH.toFloat()
        return scale
    }

    private fun fillInputBufferFromBitmapLetterbox(bitmap: Bitmap) {
        val srcW = bitmap.width
        val srcH = bitmap.height
        updateLetterboxParams(srcW, srcH)

        val scaledW = lastScaledW.toInt()
        val scaledH = lastScaledH.toInt()
        val padX = lastPadX.toInt()
        val padY = lastPadY.toInt()

        val scaled = Bitmap.createScaledBitmap(bitmap, scaledW, scaledH, true)
        val scaledPixels = IntArray(scaledW * scaledH)
        scaled.getPixels(scaledPixels, 0, scaledW, 0, 0, scaledW, scaledH)
        if (scaled != bitmap) scaled.recycle()

        intValues.fill(letterboxGrayRgb)
        for (y in 0 until scaledH) {
            val dstRow = (y + padY) * inputSize + padX
            val srcRow = y * scaledW
            System.arraycopy(scaledPixels, srcRow, intValues, dstRow, scaledW)
        }

        writeIntValuesToInputBuffer()
    }

    private fun fillInputBufferFromYuvLetterbox(
        yBytes: ByteArray,
        uBytes: ByteArray,
        vBytes: ByteArray,
        srcW: Int,
        srcH: Int,
        yRowStride: Int,
        uvRowStride: Int,
        uvPixelStride: Int,
        rotation: Int
    ) {
        val rotNorm = ((rotation % 360) + 360) % 360
        val rotW = if (rotNorm == 90 || rotNorm == 270) srcH else srcW
        val rotH = if (rotNorm == 90 || rotNorm == 270) srcW else srcH

        val scale = updateLetterboxParams(rotW, rotH)
        val invScale = 1.0f / scale
        val padX = lastPadX.toInt()
        val padY = lastPadY.toInt()
        val endX = padX + lastScaledW.toInt()
        val endY = padY + lastScaledH.toInt()

        if (isNCHW) {
            var idx = 0
            for (dy in 0 until inputSize) {
                val insideY = dy in padY until endY
                val ry = if (insideY) ((dy - padY) * invScale).toInt().coerceIn(0, rotH - 1) else 0
                for (dx in 0 until inputSize) {
                    intValues[idx++] = if (insideY && dx in padX until endX) {
                        val rx = ((dx - padX) * invScale).toInt().coerceIn(0, rotW - 1)
                        sampleRgbFromYuv(
                            rx, ry, srcW, srcH, rotNorm,
                            yBytes, uBytes, vBytes, yRowStride, uvRowStride, uvPixelStride
                        )
                    } else {
                        letterboxGrayRgb
                    }
                }
            }
            writeIntValuesToInputBuffer()
        } else {
            inputBuffer.rewind()
            for (dy in 0 until inputSize) {
                val insideY = dy in padY until endY
                val ry = if (insideY) ((dy - padY) * invScale).toInt().coerceIn(0, rotH - 1) else 0
                for (dx in 0 until inputSize) {
                    if (insideY && dx in padX until endX) {
                        val rx = ((dx - padX) * invScale).toInt().coerceIn(0, rotW - 1)
                        val rgb = sampleRgbFromYuv(
                            rx, ry, srcW, srcH, rotNorm,
                            yBytes, uBytes, vBytes, yRowStride, uvRowStride, uvPixelStride
                        )
                        inputBuffer.putFloat(((rgb shr 16) and 0xFF) / 255.0f)
                        inputBuffer.putFloat(((rgb shr 8) and 0xFF) / 255.0f)
                        inputBuffer.putFloat((rgb and 0xFF) / 255.0f)
                    } else {
                        inputBuffer.putFloat(letterboxGrayNorm)
                        inputBuffer.putFloat(letterboxGrayNorm)
                        inputBuffer.putFloat(letterboxGrayNorm)
                    }
                }
            }
        }
    }

    private fun writeIntValuesToInputBuffer() {
        inputBuffer.rewind()
        val total = inputSize * inputSize
        if (!isNCHW) {
            for (i in 0 until total) {
                val pixel = intValues[i]
                inputBuffer.putFloat(((pixel shr 16) and 0xFF) / 255.0f)
                inputBuffer.putFloat(((pixel shr 8) and 0xFF) / 255.0f)
                inputBuffer.putFloat((pixel and 0xFF) / 255.0f)
            }
        } else {
            for (shift in intArrayOf(16, 8, 0)) {
                for (i in 0 until total) {
                    inputBuffer.putFloat(((intValues[i] shr shift) and 0xFF) / 255.0f)
                }
            }
        }
    }

    private fun sampleRgbFromYuv(
        rx: Int,
        ry: Int,
        srcW: Int,
        srcH: Int,
        rotNorm: Int,
        yBytes: ByteArray,
        uBytes: ByteArray,
        vBytes: ByteArray,
        yRowStride: Int,
        uvRowStride: Int,
        uvPixelStride: Int
    ): Int {
        val sx: Int
        val sy: Int
        when (rotNorm) {
            90 -> {
                sx = ry
                sy = srcH - 1 - rx
            }
            180 -> {
                sx = srcW - 1 - rx
                sy = srcH - 1 - ry
            }
            270 -> {
                sx = srcW - 1 - ry
                sy = rx
            }
            else -> {
                sx = rx
                sy = ry
            }
        }

        val cx = sx.coerceIn(0, srcW - 1)
        val cy = sy.coerceIn(0, srcH - 1)

        val yIndex = cy * yRowStride + cx
        val uvIndex = (cy shr 1) * uvRowStride + (cx shr 1) * uvPixelStride

        val y = (yBytes[yIndex].toInt() and 0xFF)
        val u = if (uvIndex in uBytes.indices) (uBytes[uvIndex].toInt() and 0xFF) - 128 else 0
        val v = if (uvIndex in vBytes.indices) (vBytes[uvIndex].toInt() and 0xFF) - 128 else 0

        val r = (y + (1.370705f * v)).toInt().coerceIn(0, 255)
        val g = (y - (0.337633f * u) - (0.698001f * v)).toInt().coerceIn(0, 255)
        val b = (y + (1.732446f * u)).toInt().coerceIn(0, 255)

        return (r shl 16) or (g shl 8) or b
    }

    private fun runInference(): List<Map<String, Any>> {
        val candidates = mutableListOf<Candidate>()

        if (!isTransposed) {
            val output = outputNotTransposed!!
            interpreter.run(inputBuffer, output)

            for (i in 0 until numElements) {
                var maxConf = -1f
                var maxClassIdx = -1
                for (c in 4 until numChannels) {
                    val score = output[0][c][i]
                    if (score > maxConf) {
                        maxConf = score
                        maxClassIdx = c - 4
                    }
                }
                if (maxConf >= confThreshold && maxClassIdx in labels.indices) {
                    addCandidate(
                        candidates,
                        labels[maxClassIdx],
                        maxConf,
                        output[0][0][i],
                        output[0][1][i],
                        output[0][2][i],
                        output[0][3][i]
                    )
                }
            }
        } else {
            val output = outputTransposed!!
            interpreter.run(inputBuffer, output)

            for (i in 0 until numElements) {
                var maxConf = -1f
                var maxClassIdx = -1
                for (c in 4 until numChannels) {
                    val score = output[0][i][c]
                    if (score > maxConf) {
                        maxConf = score
                        maxClassIdx = c - 4
                    }
                }
                if (maxConf >= confThreshold && maxClassIdx in labels.indices) {
                    addCandidate(
                        candidates,
                        labels[maxClassIdx],
                        maxConf,
                        output[0][i][0],
                        output[0][i][1],
                        output[0][i][2],
                        output[0][i][3]
                    )
                }
            }
        }

        val kept = applyNms(candidates)
        return kept.map { box ->
            mapOf(
                "label" to box.label,
                "confidence" to box.conf.toDouble(),
                "left" to box.left.toDouble(),
                "top" to box.top.toDouble(),
                "right" to box.right.toDouble(),
                "bottom" to box.bottom.toDouble()
            )
        }
    }

    private fun addCandidate(
        list: MutableList<Candidate>,
        label: String,
        conf: Float,
        cx: Float,
        cy: Float,
        w: Float,
        h: Float
    ) {
        // 640x640 letterbox piksel uzayına çevir
        val pxCx = if (cx <= 1.0f && w <= 1.0f) cx * inputSize else cx
        val pxCy = if (cy <= 1.0f && h <= 1.0f) cy * inputSize else cy
        val pxW = if (w <= 1.0f) w * inputSize else w
        val pxH = if (h <= 1.0f) h * inputSize else h

        // Letterbox dolgusunu geri çıkarıp orijinal dikey kamera çerçevesinin [0, 1] aralığına haritala
        val left = ((pxCx - pxW / 2f - lastPadX) / lastScaledW).coerceIn(0f, 1f)
        val top = ((pxCy - pxH / 2f - lastPadY) / lastScaledH).coerceIn(0f, 1f)
        val right = ((pxCx + pxW / 2f - lastPadX) / lastScaledW).coerceIn(0f, 1f)
        val bottom = ((pxCy + pxH / 2f - lastPadY) / lastScaledH).coerceIn(0f, 1f)

        if (right > left && bottom > top) {
            list.add(Candidate(label, conf, left, top, right, bottom))
        }
    }

    private fun applyNms(boxes: List<Candidate>): List<Candidate> {
        val sorted = boxes.sortedByDescending { it.conf }
        val selected = mutableListOf<Candidate>()

        for (candidate in sorted) {
            var suppressed = false
            for (kept in selected) {
                if (candidate.label == kept.label && iou(candidate, kept) > iouThreshold) {
                    suppressed = true
                    break
                }
            }
            if (!suppressed) {
                selected.add(candidate)
            }
        }
        return selected
    }

    private fun iou(a: Candidate, b: Candidate): Float {
        val interLeft = max(a.left, b.left)
        val interTop = max(a.top, b.top)
        val interRight = min(a.right, b.right)
        val interBottom = min(a.bottom, b.bottom)
        val interArea = max(0f, interRight - interLeft) * max(0f, interBottom - interTop)
        if (interArea <= 0f) return 0f

        val areaA = (a.right - a.left) * (a.bottom - a.top)
        val areaB = (b.right - b.left) * (b.bottom - b.top)
        return interArea / (areaA + areaB - interArea + 1e-6f)
    }

    private fun loadMappedModel(context: Context, assetPath: String): MappedByteBuffer {
        val afd = context.assets.openFd(assetPath)
        FileInputStream(afd.fileDescriptor).use { fis ->
            return fis.channel.map(
                FileChannel.MapMode.READ_ONLY,
                afd.startOffset,
                afd.declaredLength
            )
        }
    }

    private fun loadLabels(context: Context, assetPath: String): List<String> {
        return context.assets.open(assetPath).bufferedReader().useLines { lines ->
            lines.map { it.trim() }.filter { it.isNotEmpty() }.toList()
        }
    }

    fun close() {
        try {
            interpreter.close()
        } catch (_: Exception) {}
        try {
            gpuDelegate?.close()
        } catch (_: Exception) {}
        gpuDelegate = null
    }
}
