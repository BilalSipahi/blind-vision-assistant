package com.example.blindvision

import android.content.Context
import io.flutter.FlutterInjector
import org.tensorflow.lite.Interpreter
import org.tensorflow.lite.gpu.CompatibilityList
import org.tensorflow.lite.gpu.GpuDelegate
import java.io.FileInputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.MappedByteBuffer
import java.nio.channels.FileChannel
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/**
 * Cihaz içi Monoküler Derinlik Ağı (Intel ISL MiDaS v2.1 Small — 256x256) +
 * Geometrik Yatay Basamak (Merdiven) Analizörü.
 *
 * Görme engelli güvenliği için sınıf-bağımsız (class-agnostic) çalışır:
 * - YOLO'nun tanıyamadığı her yakın katı nesneyi (yan masa, duvar, raf, direk,
 *   tırabzan) Sol / Orta / Sağ bölgelerde yakalar.
 * - Her YOLO kutusu için gerçek derinlik yakınlığı (`depthProximity`) sağlar.
 * - Yatay paralel basamak kenarları + derinlik eğimiyle merdiven iniş/çıkışlarını
 *   ek güvenlik katmanı olarak yakalar.
 */
class NativeDepthEngine(
    context: Context,
    modelAssetPath: String = "assets/models/midas_v21_small_256.tflite"
) {
    private val inputSize = 256
    private val interpreter: Interpreter
    private var gpuDelegate: GpuDelegate? = null
    private var isNCHW = false
    var usingGpu: Boolean = false
        private set

    private val inputBuffer: ByteBuffer =
        ByteBuffer.allocateDirect(4 * inputSize * inputSize * 3).apply {
            order(ByteOrder.nativeOrder())
        }
    private val output4D = Array(1) { Array(inputSize) { Array(inputSize) { FloatArray(1) } } }
    private val output3D = Array(1) { Array(inputSize) { FloatArray(inputSize) } }
    private var outputRank = 4

    // Son derinlik haritası (normalize [0..1], yüksek = daha yakın) ve ham istatistikler
    private val lastNormMap = FloatArray(inputSize * inputSize)
    private var hasDepthMap = false
    private var lastSummary: Map<String, Any> = emptyMap()

    // ImageNet normalizasyon sabitleri (MiDaS standardı)
    private val meanR = 123.675f
    private val meanG = 116.28f
    private val meanB = 103.53f
    private val invStdR = 1.0f / 58.395f
    private val invStdG = 1.0f / 57.12f
    private val invStdB = 1.0f / 57.375f

    // MiDaS v2.1 Small ham ters-derinlik kalibrasyon eşikleri
    // (Gerçek oda/masa/merdiven görüntüleri üzerinde deneysel olarak kalibre edilmiştir)
    private val minRawCloseDepth = 680.0f
    private val minRawDynamicRange = 240.0f

    init {
        val loader = FlutterInjector.instance().flutterLoader()
        val resolvedModel = loader.getLookupKeyForAsset(modelAssetPath)

        val modelBuffer = loadMappedModel(context, resolvedModel)
        interpreter = createInterpreterWithFallback(context, modelBuffer)

        val inShape = interpreter.getInputTensor(0).shape()
        isNCHW = (inShape.size == 4 && inShape[1] == 3)
        outputRank = interpreter.getOutputTensor(0).shape().size
    }

    private fun createInterpreterWithFallback(
        context: Context,
        modelBuffer: MappedByteBuffer
    ): Interpreter {
        var candidateDelegate: GpuDelegate? = null
        try {
            val compatList = CompatibilityList()
            if (compatList.isDelegateSupportedOnThisDevice) {
                val bestOpts = compatList.bestOptionsForThisDevice.apply {
                    setPrecisionLossAllowed(true)
                    try {
                        setSerializationParams(
                            context.codeCacheDir.absolutePath,
                            "blindvision_midas_v21_small_256_v1"
                        )
                    } catch (_: Throwable) {}
                }
                candidateDelegate = GpuDelegate(bestOpts)
                val gpuOptions = Interpreter.Options().apply {
                    addDelegate(candidateDelegate)
                }
                val interp = Interpreter(modelBuffer, gpuOptions)
                gpuDelegate = candidateDelegate
                usingGpu = true
                return interp
            }
        } catch (_: Throwable) {
            try { candidateDelegate?.close() } catch (_: Throwable) {}
            gpuDelegate = null
            usingGpu = false
        }
        val cpuOptions = Interpreter.Options().apply {
            setNumThreads(4)
        }
        return Interpreter(modelBuffer, cpuOptions)
    }

    fun getLastSummary(): Map<String, Any> = lastSummary

    /**
     * YUV420 kamera düzlemlerinden 256x256 derinlik haritası + Sol/Orta/Sağ
     * bilinmeyen engel bölgeleri + merdiven basamak güvenini hesaplar.
     */
    fun analyzeYuv420(
        yBytes: ByteArray,
        uBytes: ByteArray,
        vBytes: ByteArray,
        width: Int,
        height: Int,
        yRowStride: Int,
        uvRowStride: Int,
        uvPixelStride: Int,
        rotationDegrees: Int
    ): Map<String, Any> {
        val rotNorm = ((rotationDegrees % 360) + 360) % 360
        val rotW = if (rotNorm == 90 || rotNorm == 270) height else width
        val rotH = if (rotNorm == 90 || rotNorm == 270) width else height

        // 256x256 parlaklık (Y) ızgarasını da eşzamanlı sakla -> merdiven basamak kenar taraması için
        val lumaGrid = IntArray(inputSize * inputSize)
        fillInputBufferAndLuma(
            yBytes, uBytes, vBytes, width, height, yRowStride, uvRowStride, uvPixelStride,
            rotNorm, rotW, rotH, lumaGrid
        )

        // MiDaS çıkarımı
        val rawMap = FloatArray(inputSize * inputSize)
        if (outputRank == 4) {
            interpreter.run(inputBuffer, output4D)
            var idx = 0
            for (y in 0 until inputSize) {
                val row = output4D[0][y]
                for (x in 0 until inputSize) {
                    rawMap[idx++] = row[x][0]
                }
            }
        } else {
            interpreter.run(inputBuffer, output3D)
            var idx = 0
            for (y in 0 until inputSize) {
                val row = output3D[0][y]
                for (x in 0 until inputSize) {
                    rawMap[idx++] = row[x]
                }
            }
        }

        // Normalize [0..1] + sahne dinamiği istatistikleri
        var rawMin = Float.MAX_VALUE
        var rawMax = -Float.MAX_VALUE
        for (v in rawMap) {
            if (v < rawMin) rawMin = v
            if (v > rawMax) rawMax = v
        }
        val rawRange = max(1e-5f, rawMax - rawMin)
        for (i in rawMap.indices) {
            lastNormMap[i] = ((rawMap[i] - rawMin) / rawRange).coerceIn(0f, 1f)
        }
        hasDepthMap = true

        // Gezinilebilir orta dikey bant (y: %22 .. %84 -> tavanı ve ayak ucunu hariç tut)
        val yStart = (inputSize * 0.22f).toInt()
        val yEnd = (inputSize * 0.84f).toInt()
        val xThird1 = inputSize / 3
        val xThird2 = (inputSize * 2) / 3

        val sceneMedian = sampleZonePercentile(0, inputSize, yStart, yEnd, 0.50f, lastNormMap)
        val leftNorm = sampleZonePercentile(0, xThird1, yStart, yEnd, 0.88f, lastNormMap)
        val centerNorm = sampleZonePercentile(xThird1, xThird2, yStart, yEnd, 0.88f, lastNormMap)
        val rightNorm = sampleZonePercentile(xThird2, inputSize, yStart, yEnd, 0.88f, lastNormMap)

        val leftRaw = sampleZonePercentile(0, xThird1, yStart, yEnd, 0.88f, rawMap)
        val centerRaw = sampleZonePercentile(xThird1, xThird2, yStart, yEnd, 0.88f, rawMap)
        val rightRaw = sampleZonePercentile(xThird2, inputSize, yStart, yEnd, 0.88f, rawMap)

        val hasStrongRange = rawRange >= minRawDynamicRange
        val hasCloseLeft = hasStrongRange &&
            leftRaw >= minRawCloseDepth &&
            leftNorm >= 0.64f &&
            (leftNorm - sceneMedian) >= 0.18f
        val hasCloseCenter = hasStrongRange &&
            centerRaw >= minRawCloseDepth &&
            centerNorm >= 0.64f &&
            (centerNorm - sceneMedian) >= 0.18f
        val hasCloseRight = hasStrongRange &&
            rightRaw >= minRawCloseDepth &&
            rightNorm >= 0.64f &&
            (rightNorm - sceneMedian) >= 0.18f

        val unknownObstacles = mutableListOf<Map<String, Any>>()
        if (hasCloseLeft) {
            buildUnknownBox(0, xThird1, yStart, yEnd, leftNorm)?.let { unknownObstacles.add(it) }
        }
        if (hasCloseCenter) {
            buildUnknownBox(xThird1, xThird2, yStart, yEnd, centerNorm)?.let { unknownObstacles.add(it) }
        }
        if (hasCloseRight) {
            buildUnknownBox(xThird2, inputSize, yStart, yEnd, rightNorm)?.let { unknownObstacles.add(it) }
        }

        val stairConfidence = computeStairConfidence(lumaGrid, lastNormMap)

        lastSummary = mapOf(
            "leftProximity" to leftNorm.toDouble(),
            "centerProximity" to centerNorm.toDouble(),
            "rightProximity" to rightNorm.toDouble(),
            "hasCloseLeft" to hasCloseLeft,
            "hasCloseCenter" to hasCloseCenter,
            "hasCloseRight" to hasCloseRight,
            "stairConfidence" to stairConfidence.toDouble(),
            "unknownObstacles" to unknownObstacles
        )
        return lastSummary
    }

    /**
     * Bir YOLO kutusunun merkez %60'lık iç bölgesindeki 75. yüzdelik yakınlığı
     * ([0.0 uzak .. 1.0 çok yakın]) döndürür.
     */
    fun sampleBoxProximity(left: Float, top: Float, right: Float, bottom: Float): Float? {
        if (!hasDepthMap) return null
        val w = right - left
        val h = bottom - top
        if (w <= 0f || h <= 0f) return null

        val x0 = ((left + w * 0.20f) * inputSize).toInt().coerceIn(0, inputSize - 1)
        val x1 = ((right - w * 0.20f) * inputSize).toInt().coerceIn(x0 + 1, inputSize)
        val y0 = ((top + h * 0.20f) * inputSize).toInt().coerceIn(0, inputSize - 1)
        val y1 = ((bottom - h * 0.20f) * inputSize).toInt().coerceIn(y0 + 1, inputSize)

        return sampleZonePercentile(x0, x1, y0, y1, 0.75f, lastNormMap)
    }

    private fun buildUnknownBox(
        x0: Int,
        x1: Int,
        y0: Int,
        y1: Int,
        zoneProx: Float
    ): Map<String, Any>? {
        val threshold = max(0.65f, zoneProx - 0.12f)
        var minX = x1
        var maxX = x0
        var minY = y1
        var maxY = y0
        var count = 0

        for (y in y0 until y1 step 2) {
            val rowOff = y * inputSize
            for (x in x0 until x1 step 2) {
                if (lastNormMap[rowOff + x] >= threshold) {
                    if (x < minX) minX = x
                    if (x > maxX) maxX = x
                    if (y < minY) minY = y
                    if (y > maxY) maxY = y
                    count++
                }
            }
        }
        if (count < 12 || maxX <= minX || maxY <= minY) return null

        return mapOf(
            "left" to (minX.toFloat() / inputSize).toDouble(),
            "top" to (minY.toFloat() / inputSize).toDouble(),
            "right" to (maxX.toFloat() / inputSize).toDouble(),
            "bottom" to (maxY.toFloat() / inputSize).toDouble(),
            "proximity" to zoneProx.toDouble()
        )
    }

    /**
     * Alt-orta bölgede (y: %42..%92, x: %20..%80) merdiven basamaklarının
     * iki fiziksel imzasını arar:
     * 1. En az 4 adet paralel, güçlü yatay kenar bandı (dikey kenarlardan baskın)
     * 2. Alt kenardan yukarı doğru düzenli azalan derinlik eğimi (monotonik derinlik gradyanı)
     */
    private fun computeStairConfidence(luma: IntArray, normDepth: FloatArray): Float {
        val xStart = (inputSize * 0.22f).toInt()
        val xEnd = (inputSize * 0.78f).toInt()
        val yStart = (inputSize * 0.44f).toInt()
        val yEnd = (inputSize * 0.92f).toInt()

        var stepPeaks = 0
        var lastPeakY = -10
        var horizDominantRows = 0

        for (y in yStart until yEnd step 2) {
            var sumH = 0
            var sumV = 0
            var samples = 0
            val rowAbove = (y - 2).coerceAtLeast(0) * inputSize
            val rowBelow = (y + 2).coerceAtMost(inputSize - 1) * inputSize
            val rowCurr = y * inputSize

            for (x in xStart until xEnd step 2) {
                val gh = abs(luma[rowBelow + x] - luma[rowAbove + x])
                val gv = abs(luma[rowCurr + (x + 2).coerceAtMost(inputSize - 1)] -
                    luma[rowCurr + (x - 2).coerceAtLeast(0)])
                sumH += gh
                sumV += gv
                samples++
            }
            if (samples == 0) continue
            val avgH = sumH.toFloat() / samples
            val avgV = sumV.toFloat() / samples

            if (avgH > 14f && avgH > avgV * 1.65f) {
                horizDominantRows++
                if (y - lastPeakY >= 6) {
                    stepPeaks++
                    lastPeakY = y
                }
            }
        }

        // Derinlik gradyanı: alt basamaklar kameraya yakın, üst/uzak basamaklar daha uzak olmalı
        val topDepth = sampleZonePercentile(xStart, xEnd, yStart, yStart + 24, 0.50f, normDepth)
        val midDepth = sampleZonePercentile(xStart, xEnd, (yStart + yEnd) / 2 - 12, (yStart + yEnd) / 2 + 12, 0.50f, normDepth)
        val botDepth = sampleZonePercentile(xStart, xEnd, yEnd - 24, yEnd, 0.50f, normDepth)
        val depthSlope = botDepth - topDepth
        val monotonicDepth = botDepth >= midDepth - 0.04f && midDepth >= topDepth - 0.04f

        if (stepPeaks < 4 || depthSlope < 0.14f || !monotonicDepth) {
            return 0.0f
        }

        val peakScore = ((stepPeaks - 2).toFloat() / 4.0f).coerceIn(0f, 1f)
        val rowRatio = (horizDominantRows.toFloat() / 12.0f).coerceIn(0f, 1f)
        val slopeScore = (depthSlope / 0.45f).coerceIn(0f, 1f)
        return (0.35f * peakScore + 0.25f * rowRatio + 0.40f * slopeScore).coerceIn(0f, 1f)
    }

    private fun sampleZonePercentile(
        x0: Int,
        x1: Int,
        y0: Int,
        y1: Int,
        percentile: Float,
        map: FloatArray
    ): Float {
        val samples = FloatArray(((y1 - y0 + 2) / 3) * ((x1 - x0 + 2) / 3) + 16)
        var n = 0
        for (y in y0 until y1 step 3) {
            val rowOff = y * inputSize
            for (x in x0 until x1 step 3) {
                if (n < samples.size) {
                    samples[n++] = map[rowOff + x]
                }
            }
        }
        if (n == 0) return 0f
        samples.sort(0, n)
        val idx = ((n - 1) * percentile).toInt().coerceIn(0, n - 1)
        return samples[idx]
    }

    private fun fillInputBufferAndLuma(
        yBytes: ByteArray,
        uBytes: ByteArray,
        vBytes: ByteArray,
        srcW: Int,
        srcH: Int,
        yRowStride: Int,
        uvRowStride: Int,
        uvPixelStride: Int,
        rotNorm: Int,
        rotW: Int,
        rotH: Int,
        lumaOut: IntArray
    ) {
        val rxTable = IntArray(inputSize) { dx -> ((dx * rotW) / inputSize).coerceIn(0, rotW - 1) }
        val ryTable = IntArray(inputSize) { dy -> ((dy * rotH) / inputSize).coerceIn(0, rotH - 1) }

        inputBuffer.rewind()
        var lumaIdx = 0

        if (!isNCHW) {
            for (dy in 0 until inputSize) {
                val ry = ryTable[dy]
                for (dx in 0 until inputSize) {
                    val rx = rxTable[dx]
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

                    val yVal = yBytes[cy * yRowStride + cx].toInt() and 0xFF
                    lumaOut[lumaIdx++] = yVal

                    val uvIndex = (cy shr 1) * uvRowStride + (cx shr 1) * uvPixelStride
                    val u = if (uvIndex in uBytes.indices) (uBytes[uvIndex].toInt() and 0xFF) - 128 else 0
                    val v = if (uvIndex in vBytes.indices) (vBytes[uvIndex].toInt() and 0xFF) - 128 else 0

                    val r = (yVal + ((351 * v) shr 8)).coerceIn(0, 255)
                    val g = (yVal - ((86 * u + 179 * v) shr 8)).coerceIn(0, 255)
                    val b = (yVal + ((443 * u) shr 8)).coerceIn(0, 255)

                    inputBuffer.putFloat((r - meanR) * invStdR)
                    inputBuffer.putFloat((g - meanG) * invStdG)
                    inputBuffer.putFloat((b - meanB) * invStdB)
                }
            }
        } else {
            val plane = inputSize * inputSize
            val rArr = FloatArray(plane)
            val gArr = FloatArray(plane)
            val bArr = FloatArray(plane)
            for (dy in 0 until inputSize) {
                val ry = ryTable[dy]
                for (dx in 0 until inputSize) {
                    val rx = rxTable[dx]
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
                    val yVal = yBytes[cy * yRowStride + cx].toInt() and 0xFF
                    lumaOut[lumaIdx] = yVal
                    val uvIndex = (cy shr 1) * uvRowStride + (cx shr 1) * uvPixelStride
                    val u = if (uvIndex in uBytes.indices) (uBytes[uvIndex].toInt() and 0xFF) - 128 else 0
                    val v = if (uvIndex in vBytes.indices) (vBytes[uvIndex].toInt() and 0xFF) - 128 else 0
                    rArr[lumaIdx] = ((yVal + ((351 * v) shr 8)).coerceIn(0, 255) - meanR) * invStdR
                    gArr[lumaIdx] = ((yVal - ((86 * u + 179 * v) shr 8)).coerceIn(0, 255) - meanG) * invStdG
                    bArr[lumaIdx] = ((yVal + ((443 * u) shr 8)).coerceIn(0, 255) - meanB) * invStdB
                    lumaIdx++
                }
            }
            for (v in rArr) inputBuffer.putFloat(v)
            for (v in gArr) inputBuffer.putFloat(v)
            for (v in bArr) inputBuffer.putFloat(v)
        }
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

    fun close() {
        try { interpreter.close() } catch (_: Exception) {}
        try { gpuDelegate?.close() } catch (_: Exception) {}
        gpuDelegate = null
    }
}
