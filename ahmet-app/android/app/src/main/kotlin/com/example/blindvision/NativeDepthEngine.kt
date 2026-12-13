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

    // Son derinlik haritası (iş parçacığı-güvenli atomik referans) ve ham istatistikler
    @Volatile
    private var publishedNormMap: FloatArray? = null
    @Volatile
    private var lastSummary: Map<String, Any> = emptyMap()

    // ImageNet normalizasyon sabitleri (MiDaS standardı)
    private val meanR = 123.675f
    private val meanG = 116.28f
    private val meanB = 103.53f
    private val invStdR = 1.0f / 58.395f
    private val invStdG = 1.0f / 57.12f
    private val invStdB = 1.0f / 57.375f

    // MiDaS v2.1 Small ham ters-derinlik kalibrasyon eşikleri + 3-kare EMA histerezis
    private val minRawCloseDepth = 700.0f
    private val minRawDynamicRange = 240.0f

    private var hasSmoothState = false
    private var smoothLeft = 0.0f
    private var smoothCenter = 0.0f
    private var smoothRight = 0.0f
    private var prevCloseLeft = false
    private var prevCloseCenter = false
    private var prevCloseRight = false
    // 3-kare ardışık geometrik merdiven onayı (normal oda parke/fayans/jaluzisinde %51 sahte alarmı keser)
    private var consecutiveStairFrames = 0
    private var lastStairRawScore = 0.0f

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
        // MiDaS (136 düğüm) OpenCL GPU'da önbellekli ~0.5 sn açılır ve 63 MB FP32 CPU'ya göre
        // ~6x hızlı çalışır; GPU desteklemeyen cihazlarda otomatik 4-çekirdek XNNPACK CPU'ya geçer.
        var candidateDelegate: GpuDelegate? = null
        try {
            val compatList = CompatibilityList()
            if (compatList.isDelegateSupportedOnThisDevice) {
                val bestOpts = compatList.bestOptionsForThisDevice.apply {
                    setPrecisionLossAllowed(true)
                    try {
                        setSerializationParams(
                            context.codeCacheDir.absolutePath,
                            "blindvision_midas_v21_small_256_v2"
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
            setUseXNNPACK(true)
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
        val normMap = FloatArray(inputSize * inputSize)
        for (i in rawMap.indices) {
            normMap[i] = ((rawMap[i] - rawMin) / rawRange).coerceIn(0f, 1f)
        }
        publishedNormMap = normMap

        // Gezinilebilir orta dikey bant (y: %22 .. %84 -> tavanı ve ayak ucunu hariç tut)
        val yStart = (inputSize * 0.22f).toInt()
        val yEnd = (inputSize * 0.84f).toInt()
        val xThird1 = inputSize / 3
        val xThird2 = (inputSize * 2) / 3

        val sceneMedian = sampleZonePercentile(0, inputSize, yStart, yEnd, 0.50f, normMap)
        val leftNorm = sampleZonePercentile(0, xThird1, yStart, yEnd, 0.88f, normMap)
        val centerNorm = sampleZonePercentile(xThird1, xThird2, yStart, yEnd, 0.88f, normMap)
        val rightNorm = sampleZonePercentile(xThird2, inputSize, yStart, yEnd, 0.88f, normMap)

        val leftRaw = sampleZonePercentile(0, xThird1, yStart, yEnd, 0.88f, rawMap)
        val centerRaw = sampleZonePercentile(xThird1, xThird2, yStart, yEnd, 0.88f, rawMap)
        val rightRaw = sampleZonePercentile(xThird2, inputSize, yStart, yEnd, 0.88f, rawMap)

        // 3-kare EMA yumuşatma (dururken 0.77 <-> 0.81 sıçramasıyla sahte "Dikkat!" üretmeyi engeller)
        if (!hasSmoothState) {
            smoothLeft = leftNorm
            smoothCenter = centerNorm
            smoothRight = rightNorm
            hasSmoothState = true
        } else {
            smoothLeft = smoothLeft * 0.55f + leftNorm * 0.45f
            smoothCenter = smoothCenter * 0.55f + centerNorm * 0.45f
            smoothRight = smoothRight * 0.55f + rightNorm * 0.45f
        }

        val hasStrongRange = rawRange >= minRawDynamicRange
        val leftEnter = if (prevCloseLeft) 0.58f else 0.67f
        val centerEnter = if (prevCloseCenter) 0.58f else 0.67f
        val rightEnter = if (prevCloseRight) 0.58f else 0.67f

        val hasCloseLeft = hasStrongRange &&
            leftRaw >= minRawCloseDepth &&
            smoothLeft >= leftEnter &&
            (smoothLeft - sceneMedian) >= 0.17f
        val hasCloseCenter = hasStrongRange &&
            centerRaw >= minRawCloseDepth &&
            smoothCenter >= centerEnter &&
            (smoothCenter - sceneMedian) >= 0.17f
        val hasCloseRight = hasStrongRange &&
            rightRaw >= minRawCloseDepth &&
            smoothRight >= rightEnter &&
            (smoothRight - sceneMedian) >= 0.17f

        prevCloseLeft = hasCloseLeft
        prevCloseCenter = hasCloseCenter
        prevCloseRight = hasCloseRight

        // Serbest Yol / Açık Koridor analizi ("Önün kapalı, sağ taraf açık")
        val openDirection = when {
            !hasCloseCenter && smoothCenter <= 0.56f -> "center"
            !hasCloseLeft && !hasCloseRight -> {
                when {
                    smoothLeft + 0.06f < smoothRight -> "left"
                    smoothRight + 0.06f < smoothLeft -> "right"
                    else -> if (smoothLeft <= smoothRight) "left" else "right"
                }
            }
            !hasCloseLeft && hasCloseRight -> "left"
            !hasCloseRight && hasCloseLeft -> "right"
            else -> "none"
        }

        // Parlaklık (karanlık ortam -> fener onayı) & doku standart sapması (lens kapalı/örtülü mü?)
        val (avgLuma, lumaStd) = computeLumaStats(lumaGrid)

        val unknownObstacles = mutableListOf<Map<String, Any>>()
        if (hasCloseLeft) {
            buildUnknownBox(0, xThird1, yStart, yEnd, smoothLeft, normMap)?.let { unknownObstacles.add(it) }
        }
        if (hasCloseCenter) {
            buildUnknownBox(xThird1, xThird2, yStart, yEnd, smoothCenter, normMap)?.let { unknownObstacles.add(it) }
        }
        if (hasCloseRight) {
            buildUnknownBox(xThird2, inputSize, yStart, yEnd, smoothRight, normMap)?.let { unknownObstacles.add(it) }
        }

        val stairConfidence = computeStairConfidence(lumaGrid, normMap)
        val crosswalkConfidence = computeCrosswalkConfidence(lumaGrid, avgLuma)

        lastSummary = mapOf(
            "leftProximity" to smoothLeft.toDouble(),
            "centerProximity" to smoothCenter.toDouble(),
            "rightProximity" to smoothRight.toDouble(),
            "hasCloseLeft" to hasCloseLeft,
            "hasCloseCenter" to hasCloseCenter,
            "hasCloseRight" to hasCloseRight,
            "openDirection" to openDirection,
            "avgLuma" to avgLuma.toDouble(),
            "lumaStd" to lumaStd.toDouble(),
            "stairConfidence" to stairConfidence.toDouble(),
            "crosswalkConfidence" to crosswalkConfidence.toDouble(),
            "unknownObstacles" to unknownObstacles
        )
        return lastSummary
    }

    /**
     * Bir YOLO kutusunun merkez %60'lık iç bölgesindeki 75. yüzdelik yakınlığı
     * ([0.0 uzak .. 1.0 çok yakın]) döndürür.
     */
    fun sampleBoxProximity(left: Float, top: Float, right: Float, bottom: Float): Float? {
        val normMap = publishedNormMap ?: return null
        val w = right - left
        val h = bottom - top
        if (w <= 0f || h <= 0f) return null

        val x0 = ((left + w * 0.20f) * inputSize).toInt().coerceIn(0, inputSize - 1)
        val x1 = ((right - w * 0.20f) * inputSize).toInt().coerceIn(x0 + 1, inputSize)
        val y0 = ((top + h * 0.20f) * inputSize).toInt().coerceIn(0, inputSize - 1)
        val y1 = ((bottom - h * 0.20f) * inputSize).toInt().coerceIn(y0 + 1, inputSize)

        return sampleZonePercentile(x0, x1, y0, y1, 0.75f, normMap)
    }

    private fun buildUnknownBox(
        x0: Int,
        x1: Int,
        y0: Int,
        y1: Int,
        zoneProx: Float,
        normMap: FloatArray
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
                if (normMap[rowOff + x] >= threshold) {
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
     * Alt-orta bölgede (y: %46..%92, x: %22..%78) merdiven basamaklarının
     * üç fiziksel imzasını arar (normal parke/fayans/jaluzi/raf sahte alarmlarını önler):
     * 1. En az 5 adet güçlü, yatay baskın basamak kenar tepesi (avgH > 18 && avgH > 2.15 * avgV)
     * 2. Basamak aralıklarının geometrik düzenliliği (gerçek merdivende aralıklar yakın/kademelidir)
     * 3. Belirgin tekdüze derinlik eğimi + 3 ardışık kare sürekliliği
     */
    private fun computeStairConfidence(luma: IntArray, normDepth: FloatArray): Float {
        val xStart = (inputSize * 0.22f).toInt()
        val xEnd = (inputSize * 0.78f).toInt()
        val yStart = (inputSize * 0.46f).toInt()
        val yEnd = (inputSize * 0.92f).toInt()

        val peakYs = IntArray(24)
        var stepPeaks = 0
        var lastPeakY = -12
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

            if (avgH > 18f && avgH > avgV * 2.15f) {
                horizDominantRows++
                if (y - lastPeakY >= 7) {
                    if (stepPeaks < peakYs.size) {
                        peakYs[stepPeaks] = y
                    }
                    stepPeaks++
                    lastPeakY = y
                }
            }
        }

        // Basamak aralık düzenliliği: rastgele masa + süpürgelik + raf çizgileri düzensiz aralıklıdır
        var regularSpacing = false
        val usablePeaks = min(stepPeaks, peakYs.size)
        if (usablePeaks >= 5) {
            var sumGap = 0f
            val gaps = FloatArray(usablePeaks - 1)
            for (i in 0 until usablePeaks - 1) {
                gaps[i] = (peakYs[i + 1] - peakYs[i]).toFloat()
                sumGap += gaps[i]
            }
            val meanGap = sumGap / gaps.size
            var sumDev = 0f
            for (g in gaps) {
                sumDev += abs(g - meanGap)
            }
            val madRatio = (sumDev / gaps.size) / max(1f, meanGap)
            regularSpacing = meanGap in 7f..24f && madRatio <= 0.35f
        }

        // Derinlik gradyanı: alt basamaklar kameraya yakın, üst/uzak basamaklar belirgin uzak olmalı
        val topDepth = sampleZonePercentile(xStart, xEnd, yStart, yStart + 24, 0.50f, normDepth)
        val midDepth = sampleZonePercentile(xStart, xEnd, (yStart + yEnd) / 2 - 12, (yStart + yEnd) / 2 + 12, 0.50f, normDepth)
        val botDepth = sampleZonePercentile(xStart, xEnd, yEnd - 24, yEnd, 0.50f, normDepth)
        val depthSlope = botDepth - topDepth
        val monotonicDepth = botDepth >= midDepth + 0.02f && midDepth >= topDepth + 0.02f

        if (stepPeaks < 5 || !regularSpacing || depthSlope < 0.22f || !monotonicDepth) {
            consecutiveStairFrames = 0
            lastStairRawScore = 0.0f
            return 0.0f
        }

        val peakScore = ((stepPeaks - 3).toFloat() / 4.0f).coerceIn(0f, 1f)
        val rowRatio = (horizDominantRows.toFloat() / 16.0f).coerceIn(0f, 1f)
        val slopeScore = (depthSlope / 0.50f).coerceIn(0f, 1f)
        val rawScore = (0.35f * peakScore + 0.25f * rowRatio + 0.40f * slopeScore).coerceIn(0f, 1f)

        consecutiveStairFrames++
        lastStairRawScore = if (consecutiveStairFrames == 1) {
            rawScore
        } else {
            lastStairRawScore * 0.5f + rawScore * 0.5f
        }
        // En az 3 ardışık karede düzenli basamak görülmeden dışarıya güven skoru verme
        return if (consecutiveStairFrames >= 3) lastStairRawScore else 0.0f
    }

    /**
     * Ortalama parlaklık (avgLuma) ve standart sapma (lumaStd) hesaplar:
     * - Karanlık ortam (avgLuma < 42) -> sesli onaylı fener önerisi
     * - Kamera merceği kapalı (avgLuma < 12 && lumaStd < 5) -> tek net uyarı
     */
    private fun computeLumaStats(luma: IntArray): Pair<Float, Float> {
        var sum = 0.0
        var sumSq = 0.0
        var count = 0
        for (i in luma.indices step 16) {
            val v = luma[i].toDouble()
            sum += v
            sumSq += v * v
            count++
        }
        if (count == 0) return Pair(128f, 32f)
        val mean = sum / count
        val variance = max(0.0, (sumSq / count) - mean * mean)
        return Pair(mean.toFloat(), kotlin.math.sqrt(variance).toFloat())
    }

    /**
     * Dış mekan alt zemin bölgesinde (y: %58..%92) yüksek kontrastlı paralel
     * beyaz-koyu yaya geçidi (zebra) şerit geçişlerini arar.
     */
    private fun computeCrosswalkConfidence(luma: IntArray, avgLuma: Float): Float {
        // Yalnızca açık/dış mekan aydınlığında çalıştır (karanlık iç mekanda yanlış alarmı önle)
        if (avgLuma < 75f) return 0f
        val xStart = (inputSize * 0.14f).toInt()
        val xEnd = (inputSize * 0.86f).toInt()
        val yStart = (inputSize * 0.60f).toInt()
        val yEnd = (inputSize * 0.90f).toInt()

        var zebraRows = 0
        var checkedRows = 0
        for (y in yStart until yEnd step 4) {
            checkedRows++
            val rowOff = y * inputSize
            var rowMin = 255
            var rowMax = 0
            for (x in xStart until xEnd step 2) {
                val v = luma[rowOff + x]
                if (v < rowMin) rowMin = v
                if (v > rowMax) rowMax = v
            }
            if (rowMax - rowMin < 85 || rowMax < 165) continue

            val highThr = rowMin + ((rowMax - rowMin) * 0.68f).toInt()
            val lowThr = rowMin + ((rowMax - rowMin) * 0.35f).toInt()
            var state = 0 // 1=bright, -1=dark
            var transitions = 0
            var brightRuns = 0
            for (x in xStart until xEnd step 2) {
                val v = luma[rowOff + x]
                if (v >= highThr && state != 1) {
                    if (state == -1) transitions++
                    state = 1
                    brightRuns++
                } else if (v <= lowThr && state != -1) {
                    if (state == 1) transitions++
                    state = -1
                }
            }
            if (transitions >= 5 && brightRuns in 3..9) {
                zebraRows++
            }
        }
        if (checkedRows == 0 || zebraRows < 4) return 0f
        return (zebraRows.toFloat() / (checkedRows * 0.55f)).coerceIn(0f, 1f)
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
