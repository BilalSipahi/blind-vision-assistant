package com.example.blindvision

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import io.flutter.FlutterInjector
import org.json.JSONObject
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
 * Hızlandırılmış Android Native YOLOv8n-OIV7 (601 sınıf, otomatik giriş boyutu 416/640)
 * LiteRT + GPU Delegate motoru.
 *
 * - Giriş boyutunu (`416` veya `640`) model tensöründen otomatik okur.
 * - Önceden hesaplanmış koordinat tabloları + tam sayı (fixed-point) YUV->RGB dönüşümü
 *   ile ön işlemeyi <10 ms'ye düşürerek 2 FPS darboğazını çözer.
 * - Oran koruyucu Letterbox (114/255 gri dolgu) + ters-letterbox haritalama uygular.
 */
class NativeYoloEngine(
    context: Context,
    modelAssetPath: String = "assets/models/yolo11s_bv30_416.tflite",
    labelAssetPath: String = "assets/models/labels_bv30.txt",
    metaAssetPath: String? = "assets/models/bv30_meta.json",
    private val confThreshold: Float = 0.28f,
    private val iouThreshold: Float = 0.45f,
    private val classAgnosticNms: Boolean = false,
    private val retainRgbCache: Boolean = false
) {
    private val letterboxGrayNorm = 114.0f / 255.0f
    private val letterboxGrayRgb = (114 shl 16) or (114 shl 8) or 114
    private val inv255 = 1.0f / 255.0f

    private val interpreter: Interpreter
    private val labels: List<String>
    private val perClassThresholds: FloatArray
    private var gpuDelegate: GpuDelegate? = null
    var usingGpu: Boolean = false
        private set

    private var inputSize = 416
    private var numElements = 3549
    private var numChannels = 605
    private var isTransposed = false
    private var isNCHW = false

    private var lastPadX = 0f
    private var lastPadY = 0f
    private var lastScaledW = 416f
    private var lastScaledH = 416f

    private val inputBuffer: ByteBuffer
    private val intValues: IntArray

    private var outputNotTransposed: Array<Array<FloatArray>>? = null
    private var outputTransposed: Array<Array<FloatArray>>? = null
    private lateinit var bestConfBuf: FloatArray
    private lateinit var bestClsBuf: IntArray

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

        val modelBuffer = loadMappedModel(context, resolvedModel)
        interpreter = createInterpreterWithFallback(context, modelBuffer)
        labels = loadLabels(context, resolvedLabels)
        perClassThresholds = loadPerClassThresholds(context, loader, metaAssetPath, labels)

        val inputShape = interpreter.getInputTensor(0).shape()
        if (inputShape.size == 4) {
            isNCHW = (inputShape[1] == 3)
            inputSize = if (isNCHW) inputShape[2] else inputShape[1]
        }

        inputBuffer = ByteBuffer.allocateDirect(4 * inputSize * inputSize * 3).apply {
            order(ByteOrder.nativeOrder())
        }
        intValues = IntArray(inputSize * inputSize)

        val outputShape = interpreter.getOutputTensor(0).shape()
        if (outputShape.size == 3) {
            val expectedChannels = labels.size + 4
            if (outputShape[1] == expectedChannels || outputShape[1] < outputShape[2]) {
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
        bestConfBuf = FloatArray(numElements)
        bestClsBuf = IntArray(numElements)
    }

    private fun createInterpreterWithFallback(
        context: Context,
        modelBuffer: MappedByteBuffer
    ): Interpreter {
        // MediaTek / Mali OpenCL GPU delegate 385 düğümlü OIV7 modelinde 4+ dakika
        // shader derlemesine takılabildiği için doğrudan 4-çekirdek XNNPACK ARM64 NEON
        // kullanıyoruz: <0.2 saniyede anında açılır ve takılmadan akıcı FPS verir.
        usingGpu = false
        gpuDelegate = null
        val cpuOptions = Interpreter.Options().apply {
            setNumThreads(4)
            setUseXNNPACK(true)
        }
        return Interpreter(modelBuffer, cpuOptions)
    }

    fun detectYuv420(
        yBytes: ByteArray,
        uBytes: ByteArray,
        vBytes: ByteArray,
        width: Int,
        height: Int,
        yRowStride: Int,
        uvRowStride: Int,
        uvPixelStride: Int,
        rotationDegrees: Int,
        depthEngine: NativeDepthEngine? = null
    ): List<Map<String, Any>> {
        fillInputBufferFromYuvLetterboxFast(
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
        val rawResults = runInference(depthEngine)
        // Trafik ışığı tespit edildiyse kutu içinden doğrudan kırmızı/sarı/yeşil renk tespiti (<0.2 ms)
        val rotNorm = ((rotationDegrees % 360) + 360) % 360
        val rotW = if (rotNorm == 90 || rotNorm == 270) height else width
        val rotH = if (rotNorm == 90 || rotNorm == 270) width else height

        return rawResults.map { item ->
            val label = item["label"] as? String ?: ""
            if (label.equals("Traffic light", ignoreCase = true) ||
                label.equals("trafik_isigi", ignoreCase = true)
            ) {
                val left = (item["left"] as? Double)?.toFloat() ?: 0f
                val top = (item["top"] as? Double)?.toFloat() ?: 0f
                val right = (item["right"] as? Double)?.toFloat() ?: 0f
                val bottom = (item["bottom"] as? Double)?.toFloat() ?: 0f
                val lightColor = classifyTrafficLightColor(
                    left, top, right, bottom,
                    width, height, rotNorm, rotW, rotH,
                    yBytes, uBytes, vBytes, yRowStride, uvRowStride, uvPixelStride
                )
                if (lightColor != null) {
                    val mutable = HashMap(item)
                    mutable["trafficLightColor"] = lightColor
                    mutable
                } else {
                    item
                }
            } else {
                item
            }
        }
    }

    private fun classifyTrafficLightColor(
        left: Float,
        top: Float,
        right: Float,
        bottom: Float,
        srcW: Int,
        srcH: Int,
        rotNorm: Int,
        rotW: Int,
        rotH: Int,
        yBytes: ByteArray,
        uBytes: ByteArray,
        vBytes: ByteArray,
        yRowStride: Int,
        uvRowStride: Int,
        uvPixelStride: Int
    ): String? {
        val bw = right - left
        val bh = bottom - top
        if (bw <= 0.01f || bh <= 0.02f) return null

        var redScore = 0
        var yellowScore = 0
        var greenScore = 0

        val stepsX = 8
        val stepsY = 15
        for (iy in 1 until stepsY) {
            val fy = top + bh * (iy.toFloat() / stepsY)
            val ry = (fy * rotH).toInt().coerceIn(0, rotH - 1)
            for (ix in 1 until stepsX) {
                val fx = left + bw * (ix.toFloat() / stepsX)
                val rx = (fx * rotW).toInt().coerceIn(0, rotW - 1)
                val rgb = sampleRgbFast(
                    rx, ry, srcW, srcH, rotNorm,
                    yBytes, uBytes, vBytes, yRowStride, uvRowStride, uvPixelStride
                )
                val r = (rgb shr 16) and 0xFF
                val g = (rgb shr 8) and 0xFF
                val b = rgb and 0xFF
                val maxC = max(r, max(g, b))
                val minC = min(r, min(g, b))
                val delta = maxC - minC
                // Yalnızca parlak ve doygun ışık piksellerini say
                if (maxC < 150 || delta < 60) continue

                if (r > g + 45 && r > b + 45) {
                    redScore += if (iy <= stepsY / 2) 2 else 1
                } else if (g > r + 25 && g > b + 20) {
                    greenScore += if (iy >= stepsY / 2) 2 else 1
                } else if (r > 170 && g > 140 && b < 110) {
                    yellowScore++
                }
            }
        }

        val best = max(redScore, max(yellowScore, greenScore))
        if (best < 4) return null
        return when (best) {
            redScore -> "red"
            greenScore -> "green"
            else -> "yellow"
        }
    }

    fun detectJpeg(jpegBytes: ByteArray): List<Map<String, Any>> {
        val raw = BitmapFactory.decodeByteArray(jpegBytes, 0, jpegBytes.size) ?: return emptyList()
        fillInputBufferFromBitmapLetterbox(raw)
        raw.recycle()
        return runInference(null)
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
        updateLetterboxParams(bitmap.width, bitmap.height)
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
            System.arraycopy(scaledPixels, y * scaledW, intValues, (y + padY) * inputSize + padX, scaledW)
        }
        writeIntValuesToInputBuffer()
    }

    /**
     * Önceden hesaplanmış kaynak piksel tabloları + tam sayı YUV->RGB dönüşümü
     * ile yüksek hızlı letterbox ön işleme (< 10 ms).
     */
    private fun fillInputBufferFromYuvLetterboxFast(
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

        val rxTable = IntArray(inputSize) { dx ->
            if (dx in padX until endX) ((dx - padX) * invScale).toInt().coerceIn(0, rotW - 1) else -1
        }
        val ryTable = IntArray(inputSize) { dy ->
            if (dy in padY until endY) ((dy - padY) * invScale).toInt().coerceIn(0, rotH - 1) else -1
        }

        if (isNCHW) {
            var idx = 0
            for (dy in 0 until inputSize) {
                val ry = ryTable[dy]
                for (dx in 0 until inputSize) {
                    val rx = rxTable[dx]
                    intValues[idx++] = if (ry >= 0 && rx >= 0) {
                        sampleRgbFast(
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
            var cacheIdx = 0
            for (dy in 0 until inputSize) {
                val ry = ryTable[dy]
                if (ry < 0) {
                    for (dx in 0 until inputSize) {
                        inputBuffer.putFloat(letterboxGrayNorm)
                        inputBuffer.putFloat(letterboxGrayNorm)
                        inputBuffer.putFloat(letterboxGrayNorm)
                        if (retainRgbCache) intValues[cacheIdx++] = letterboxGrayRgb
                    }
                    continue
                }
                for (dx in 0 until inputSize) {
                    val rx = rxTable[dx]
                    if (rx < 0) {
                        inputBuffer.putFloat(letterboxGrayNorm)
                        inputBuffer.putFloat(letterboxGrayNorm)
                        inputBuffer.putFloat(letterboxGrayNorm)
                        if (retainRgbCache) intValues[cacheIdx++] = letterboxGrayRgb
                    } else {
                        val rgb = sampleRgbFast(
                            rx, ry, srcW, srcH, rotNorm,
                            yBytes, uBytes, vBytes, yRowStride, uvRowStride, uvPixelStride
                        )
                        if (retainRgbCache) intValues[cacheIdx++] = rgb
                        inputBuffer.putFloat(((rgb shr 16) and 0xFF) * inv255)
                        inputBuffer.putFloat(((rgb shr 8) and 0xFF) * inv255)
                        inputBuffer.putFloat((rgb and 0xFF) * inv255)
                    }
                }
            }
        }
    }

    /**
     * Son işlenen dikey letterbox karesi (`intValues`) içinden normalize [left,top,right,bottom]
     * kutusunu kırpıp kare 114-gri dolgu + bilinear ölçekleme ile `outSize x outSize` RGB dizisi döner.
     * Stage-2 Non-YOLO doğrulayıcı (`NativeCurrencyVerifier`) için sıfır ek YUV dönüşümü sağlar.
     */
    fun cropFromLastLetterbox(
        leftNorm: Float,
        topNorm: Float,
        rightNorm: Float,
        bottomNorm: Float,
        padRatio: Float = 0.08f,
        outSize: Int = 224
    ): IntArray? {
        val x0f = lastPadX + leftNorm.coerceIn(0f, 1f) * lastScaledW
        val y0f = lastPadY + topNorm.coerceIn(0f, 1f) * lastScaledH
        val x1f = lastPadX + rightNorm.coerceIn(0f, 1f) * lastScaledW
        val y1f = lastPadY + bottomNorm.coerceIn(0f, 1f) * lastScaledH
        val bw = x1f - x0f
        val bh = y1f - y0f
        if (bw < 6f || bh < 6f) return null

        val minX = lastPadX.toInt().coerceIn(0, inputSize - 1)
        val minY = lastPadY.toInt().coerceIn(0, inputSize - 1)
        val maxX = (lastPadX + lastScaledW).roundToInt().coerceIn(minX + 1, inputSize)
        val maxY = (lastPadY + lastScaledH).roundToInt().coerceIn(minY + 1, inputSize)

        val cx0 = (x0f - bw * padRatio).toInt().coerceIn(minX, maxX - 1)
        val cy0 = (y0f - bh * padRatio).toInt().coerceIn(minY, maxY - 1)
        val cx1 = (x1f + bw * padRatio).roundToInt().coerceIn(cx0 + 1, maxX)
        val cy1 = (y1f + bh * padRatio).roundToInt().coerceIn(cy0 + 1, maxY)

        val cw = cx1 - cx0
        val ch = cy1 - cy0
        if (cw < 6 || ch < 6) return null

        val side = max(cw, ch).toFloat()
        val ox = (side - cw) * 0.5f
        val oy = (side - ch) * 0.5f
        val out = IntArray(outSize * outSize)
        val scale = side / outSize.toFloat()

        var dstIdx = 0
        for (dy in 0 until outSize) {
            val fy = (dy + 0.5f) * scale - oy
            if (fy < 0f || fy >= ch) {
                for (dx in 0 until outSize) out[dstIdx++] = letterboxGrayRgb
                continue
            }
            val sy0 = (cy0 + fy.toInt()).coerceIn(cy0, cy1 - 1)
            val sy1 = (sy0 + 1).coerceAtMost(cy1 - 1)
            val wy = fy - fy.toInt()
            val row0 = sy0 * inputSize
            val row1 = sy1 * inputSize
            for (dx in 0 until outSize) {
                val fx = (dx + 0.5f) * scale - ox
                if (fx < 0f || fx >= cw) {
                    out[dstIdx++] = letterboxGrayRgb
                    continue
                }
                val sx0 = (cx0 + fx.toInt()).coerceIn(cx0, cx1 - 1)
                val sx1 = (sx0 + 1).coerceAtMost(cx1 - 1)
                val wx = fx - fx.toInt()

                val p00 = intValues[row0 + sx0]
                val p10 = intValues[row0 + sx1]
                val p01 = intValues[row1 + sx0]
                val p11 = intValues[row1 + sx1]

                val w00 = (1f - wx) * (1f - wy)
                val w10 = wx * (1f - wy)
                val w01 = (1f - wx) * wy
                val w11 = wx * wy

                val r = (((p00 shr 16) and 0xFF) * w00 + ((p10 shr 16) and 0xFF) * w10 +
                        ((p01 shr 16) and 0xFF) * w01 + ((p11 shr 16) and 0xFF) * w11).toInt().coerceIn(0, 255)
                val g = (((p00 shr 8) and 0xFF) * w00 + ((p10 shr 8) and 0xFF) * w10 +
                        ((p01 shr 8) and 0xFF) * w01 + ((p11 shr 8) and 0xFF) * w11).toInt().coerceIn(0, 255)
                val b = ((p00 and 0xFF) * w00 + (p10 and 0xFF) * w10 +
                        (p01 and 0xFF) * w01 + (p11 and 0xFF) * w11).toInt().coerceIn(0, 255)
                out[dstIdx++] = (r shl 16) or (g shl 8) or b
            }
        }
        return out
    }

    private fun writeIntValuesToInputBuffer() {
        inputBuffer.rewind()
        val total = inputSize * inputSize
        if (!isNCHW) {
            for (i in 0 until total) {
                val pixel = intValues[i]
                inputBuffer.putFloat(((pixel shr 16) and 0xFF) * inv255)
                inputBuffer.putFloat(((pixel shr 8) and 0xFF) * inv255)
                inputBuffer.putFloat((pixel and 0xFF) * inv255)
            }
        } else {
            for (shift in intArrayOf(16, 8, 0)) {
                for (i in 0 until total) {
                    inputBuffer.putFloat(((intValues[i] shr shift) and 0xFF) * inv255)
                }
            }
        }
    }

    private fun sampleRgbFast(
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
            90 -> { sx = ry; sy = srcH - 1 - rx }
            180 -> { sx = srcW - 1 - rx; sy = srcH - 1 - ry }
            270 -> { sx = srcW - 1 - ry; sy = rx }
            else -> { sx = rx; sy = ry }
        }
        val cx = sx.coerceIn(0, srcW - 1)
        val cy = sy.coerceIn(0, srcH - 1)

        val y = yBytes[cy * yRowStride + cx].toInt() and 0xFF
        val uvIndex = (cy shr 1) * uvRowStride + (cx shr 1) * uvPixelStride
        val u = if (uvIndex in uBytes.indices) (uBytes[uvIndex].toInt() and 0xFF) - 128 else 0
        val v = if (uvIndex in vBytes.indices) (vBytes[uvIndex].toInt() and 0xFF) - 128 else 0

        val r = (y + ((351 * v) shr 8)).coerceIn(0, 255)
        val g = (y - ((86 * u + 179 * v) shr 8)).coerceIn(0, 255)
        val b = (y + ((443 * u) shr 8)).coerceIn(0, 255)
        return (r shl 16) or (g shl 8) or b
    }

    private fun runInference(depthEngine: NativeDepthEngine?): List<Map<String, Any>> {
        val candidates = mutableListOf<Candidate>()

        if (!isTransposed) {
            val output = outputNotTransposed!!
            interpreter.run(inputBuffer, output)
            val rows = output[0]

            // Satır-öncelikli (Row-Major) L1-önbellek dostu tarama + sınıf bazlı kalibre eşik
            val bestConf = bestConfBuf
            val bestCls = bestClsBuf
            bestConf.fill(0.0f)
            bestCls.fill(-1)

            val maxClassCount = min(numChannels - 4, labels.size)
            for (clsIdx in 0 until maxClassCount) {
                val clsRow = rows[clsIdx + 4]
                val clsThr = perClassThresholds[clsIdx]
                for (i in 0 until numElements) {
                    val score = clsRow[i]
                    if (score >= clsThr && score > bestConf[i]) {
                        bestConf[i] = score
                        bestCls[i] = clsIdx
                    }
                }
            }

            val cxRow = rows[0]
            val cyRow = rows[1]
            val wRow = rows[2]
            val hRow = rows[3]
            for (i in 0 until numElements) {
                val clsIdx = bestCls[i]
                if (clsIdx >= 0) {
                    addCandidate(
                        candidates,
                        labels[clsIdx],
                        bestConf[i],
                        cxRow[i],
                        cyRow[i],
                        wRow[i],
                        hRow[i]
                    )
                }
            }
        } else {
            val output = outputTransposed!!
            interpreter.run(inputBuffer, output)
            val rows = output[0]

            for (i in 0 until numElements) {
                val row = rows[i]
                var maxConf = 0.0f
                var maxClassIdx = -1
                val maxClassCount = min(numChannels - 4, labels.size)
                for (clsIdx in 0 until maxClassCount) {
                    val score = row[clsIdx + 4]
                    if (score >= perClassThresholds[clsIdx] && score > maxConf) {
                        maxConf = score
                        maxClassIdx = clsIdx
                    }
                }
                if (maxClassIdx in labels.indices) {
                    addCandidate(
                        candidates,
                        labels[maxClassIdx],
                        maxConf,
                        row[0],
                        row[1],
                        row[2],
                        row[3]
                    )
                }
            }
        }

        val kept = applyNms(candidates).take(15)
        return kept.map { box ->
            val depthProx = depthEngine?.sampleBoxProximity(box.left, box.top, box.right, box.bottom)
            val map = hashMapOf<String, Any>(
                "label" to box.label,
                "confidence" to box.conf.toDouble(),
                "left" to box.left.toDouble(),
                "top" to box.top.toDouble(),
                "right" to box.right.toDouble(),
                "bottom" to box.bottom.toDouble()
            )
            if (depthProx != null) {
                map["depthProximity"] = depthProx.toDouble()
            }
            map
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
        val isNormalized = cx <= 2.0f && cy <= 2.0f && w <= 2.0f && h <= 2.0f
        val pxCx = if (isNormalized) cx * inputSize else cx
        val pxCy = if (isNormalized) cy * inputSize else cy
        val pxW = if (isNormalized) w * inputSize else w
        val pxH = if (isNormalized) h * inputSize else h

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
                if ((classAgnosticNms || candidate.label == kept.label) && iou(candidate, kept) > iouThreshold) {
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

    /**
     * `bv30_meta.json` içindeki kalibre edilmiş sınıf bazlı güven eşiklerini
     * (`per_class_thresholds`) yükler; dosya yoksa görme engelli güvenliğine uygun
     * muhafazakar varsayılan eşikleri uygular.
     */
    private fun loadPerClassThresholds(
        context: Context,
        loader: io.flutter.embedding.engine.loader.FlutterLoader,
        metaAssetPath: String?,
        labelList: List<String>
    ): FloatArray {
        val jsonMap = HashMap<String, Float>()
        if (!metaAssetPath.isNullOrBlank()) {
            try {
                val resolved = loader.getLookupKeyForAsset(metaAssetPath)
                val raw = context.assets.open(resolved).bufferedReader().use { it.readText() }
                val root = JSONObject(raw)
                val thrObj = root.optJSONObject("per_class_thresholds")
                if (thrObj != null) {
                    val keys = thrObj.keys()
                    while (keys.hasNext()) {
                        val k = keys.next()
                        val v = thrObj.optDouble(k, -1.0)
                        if (v in 0.15..0.90) {
                            jsonMap[k.lowercase()] = v.toFloat()
                        }
                    }
                }
            } catch (_: Throwable) {
                // Eski meta dosyasında per_class_thresholds yoksa varsayılanlarla devam et
            }
        }
        return FloatArray(labelList.size) { idx ->
            val key = labelList[idx].lowercase()
            jsonMap[key] ?: when (key) {
                "merdiven", "stairs" -> max(confThreshold, 0.46f)
                "yaya_kirmizi", "yaya_yesil" -> max(confThreshold, 0.40f)
                "kutu", "pencere", "korkuluk" -> max(confThreshold, 0.34f)
                else -> confThreshold
            }
        }
    }

    fun close() {
        try { interpreter.close() } catch (_: Exception) {}
        try { gpuDelegate?.close() } catch (_: Exception) {}
        gpuDelegate = null
    }
}
