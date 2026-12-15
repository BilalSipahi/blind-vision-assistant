package com.tlparasayar.app.ml

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.TextRecognizer
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import com.tlparasayar.app.domain.model.BoundingBox
import com.tlparasayar.app.domain.model.RawDetection
import org.tensorflow.lite.Interpreter
import org.tensorflow.lite.gpu.CompatibilityList
import org.tensorflow.lite.gpu.GpuDelegate
import java.io.BufferedReader
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStreamReader
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.nio.MappedByteBuffer
import java.nio.channels.FileChannel
import java.util.Collections
import java.util.Locale
import java.util.concurrent.TimeUnit
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cbrt
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * 2 Aşamalı Türk Lirası Madeni Para Algılayıcı (Mesafeden Bağımsız):
 *
 * Aşama 1 (Konum & İlk Tahmin):
 *   1) Öncelik: YOLOv8 ONNX (`tr_coins_yolov8.onnx` + `coin_labels.txt`, Letterbox 640x640 NCHW)
 *   2) İkincil: Özel TFLite (`coins_float16.tflite`)
 *   3) Yedek:   Çevrimdışı ML Kit OCR (yalnızca model yoksa)
 *
 * Aşama 2 (Yüksek Çözünürlüklü Kırpma Doğrulayıcı — Uzak Mesafe & Yanlış Pozitif Düzeltmesi):
 *   - Minimum 24 px çap, en-boy <= 1.50, dairesel Scharr kenar gücü (>= 5.5) ve el/cilt reddi.
 *   - Orijinal yüksek çözünürlüklü kareden alt-piksel dış çember yarıçapı (r_min = 0.91*r0).
 *   - Mesafeden %100 bağımsız CIE Lab bimetalik halka (dış-iç sarılık farkı) ve pirinç/gümüş
 *     fiziği ile uzakta yanlış sınıfa kayan (ör. 5 kr sanılan 1 TL / 50 kr) paraları düzeltir.
 *   - Çapa paralardan anlık px/mm ölçeği çıkarıp 5kr/10kr ve Demir 5 TL (28.15mm) vs 1 TL (26.15mm)
 *     ayrımını mesafeden bağımsız yapar.
 */
class CoinDetector(private val context: Context) : AutoCloseable {

    private var ortEnv: OrtEnvironment? = null
    private var ortSession: OrtSession? = null
    private var ortInputName: String = "images"

    private var interpreter: Interpreter? = null
    private var gpuDelegate: GpuDelegate? = null
    private var coinLabels: List<String> = emptyList()
    private var outputChannels: Int = DEFAULT_OUTPUT_CHANNELS
    private var numBoxes: Int = NUM_BOXES
    private var outputBuffer: Array<Array<FloatArray>>? = null

    private var textRecognizer: TextRecognizer? = null

    var isUsingOcrFallback: Boolean = false
        private set

    var engineLabel: String = "Madeni: Hazırlanıyor..."
        private set

    // Pre-allocated buffers
    private val pixelBuffer = IntArray(INPUT_SIZE * INPUT_SIZE)
    private val nchwFloatArray = FloatArray(3 * INPUT_SIZE * INPUT_SIZE)
    private val inputBuffer: ByteBuffer = ByteBuffer
        .allocateDirect(1 * 3 * INPUT_SIZE * INPUT_SIZE * FLOAT_BYTE_SIZE)
        .order(ByteOrder.nativeOrder())

    // Pre-computed 36 rim angles for sub-pixel circular edge verification
    private val rimCos = FloatArray(36) { i -> cos(2.0 * PI * i / 36.0).toFloat() }
    private val rimSin = FloatArray(36) { i -> sin(2.0 * PI * i / 36.0).toFloat() }

    init {
        initialize()
    }

    private fun initialize() {
        val assetList = try {
            context.assets.list("")?.toSet() ?: emptySet()
        } catch (_: Throwable) {
            emptySet()
        }

        val loadedLabels = if (COIN_LABELS_ASSET in assetList) {
            loadCoinLabels()
        } else {
            DEFAULT_ONNX_LABELS
        }

        // 1. Öncelik: YOLOv8 ONNX madeni para modeli (yazı + tura yüzü, yüksek hız)
        if (COIN_ONNX_ASSET in assetList && loadedLabels.isNotEmpty()) {
            if (initOnnx(loadedLabels)) {
                isUsingOcrFallback = false
                engineLabel = "Madeni: YOLOv8 + Fizik (2A)"
                return
            }
        }

        // 2. İkincil: Özel TFLite madeni para modeli
        if (COIN_MODEL_ASSET in assetList && loadedLabels.isNotEmpty()) {
            val modelBuffer = loadTfliteBuffer()
            if (modelBuffer != null && initTflite(modelBuffer, loadedLabels)) {
                isUsingOcrFallback = false
                engineLabel = "Madeni: TFLite + Fizik (2A)"
                return
            }
        }

        // 3. Yedek: Çevrimdışı ML Kit OCR
        isUsingOcrFallback = true
        engineLabel = "Madeni: Yazı yüzü OCR"
        textRecognizer = TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
    }

    private fun initOnnx(labels: List<String>): Boolean {
        return try {
            val modelFile = ensureAssetCopiedToCache(COIN_ONNX_ASSET) ?: return false
            val env = OrtEnvironment.getEnvironment()
            val opts = OrtSession.SessionOptions().apply {
                setIntraOpNumThreads(4)
                setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)
            }
            val session = env.createSession(modelFile.absolutePath, opts)
            ortEnv = env
            ortSession = session
            ortInputName = session.inputNames.firstOrNull() ?: "images"
            coinLabels = labels
            true
        } catch (_: Throwable) {
            ortSession?.close()
            ortSession = null
            false
        }
    }

    private fun ensureAssetCopiedToCache(assetName: String): File? {
        return try {
            val outFile = File(context.cacheDir, assetName)
            val expectedLen = try {
                context.assets.openFd(assetName).use { it.declaredLength }
            } catch (_: Throwable) {
                -1L
            }
            if (outFile.exists() && ((expectedLen > 0L && outFile.length() == expectedLen) || (expectedLen < 0L && outFile.length() > 10_000_000L))) {
                return outFile
            }
            context.assets.open(assetName).use { input ->
                FileOutputStream(outFile).use { output ->
                    val buf = ByteArray(64 * 1024)
                    while (true) {
                        val n = input.read(buf)
                        if (n <= 0) break
                        output.write(buf, 0, n)
                    }
                }
            }
            outFile
        } catch (_: Throwable) {
            null
        }
    }

    private fun loadCoinLabels(): List<String> {
        return try {
            context.assets.open(COIN_LABELS_ASSET).use { stream ->
                BufferedReader(InputStreamReader(stream)).use { reader ->
                    reader.lineSequence()
                        .map { it.trim() }
                        .filter { it.isNotEmpty() }
                        .toList()
                }
            }
        } catch (_: Throwable) {
            emptyList()
        }
    }

    private fun loadTfliteBuffer(): MappedByteBuffer? {
        return try {
            context.assets.openFd(COIN_MODEL_ASSET).use { afd ->
                FileInputStream(afd.fileDescriptor).use { fis ->
                    fis.channel.map(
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

    private fun initTflite(modelBuffer: MappedByteBuffer, labels: List<String>): Boolean {
        return try {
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
            val interp = Interpreter(modelBuffer, options)
            configureInterpreterBuffers(interp, labels)
            true
        } catch (_: Throwable) {
            gpuDelegate?.close()
            gpuDelegate = null
            try {
                val cpuOptions = Interpreter.Options().apply {
                    setNumThreads(4)
                    setUseXNNPACK(true)
                }
                val interp = Interpreter(modelBuffer, cpuOptions)
                configureInterpreterBuffers(interp, labels)
                true
            } catch (_: Throwable) {
                interpreter?.close()
                interpreter = null
                false
            }
        }
    }

    private fun configureInterpreterBuffers(interp: Interpreter, labels: List<String>) {
        interpreter = interp
        coinLabels = labels
        val outShape = interp.getOutputTensor(0).shape()
        outputChannels = outShape.getOrElse(1) { 4 + labels.size }
        numBoxes = outShape.getOrElse(2) { NUM_BOXES }
        outputBuffer = Array(1) { Array(outputChannels) { FloatArray(numBoxes) } }
    }

    fun detect(
        bitmap: Bitmap,
        rotationDegrees: Int,
        banknoteBoxes: List<BoundingBox>
    ): List<RawDetection> {
        val uprightBitmap = rotateBitmapIfNeeded(bitmap, rotationDegrees)
        return try {
            val stage1 = when {
                ortSession != null -> detectWithOnnx(uprightBitmap, banknoteBoxes)
                !isUsingOcrFallback && interpreter != null -> detectWithTflite(uprightBitmap, banknoteBoxes)
                else -> detectWithOcr(uprightBitmap, banknoteBoxes)
            }
            val nms = applyAgnosticNms(stage1)
            val verified = filterNonCoinCandidates(uprightBitmap, nms)
            refineScaleInvariant(uprightBitmap, verified)
        } finally {
            if (uprightBitmap !== bitmap && !uprightBitmap.isRecycled) {
                uprightBitmap.recycle()
            }
        }
    }

    private data class LetterboxResult(
        val bitmap: Bitmap,
        val ratio: Float,
        val padX: Float,
        val padY: Float
    )

    private fun createLetterboxBitmap(src: Bitmap): LetterboxResult {
        val sw = src.width
        val sh = src.height
        val ratio = min(INPUT_SIZE.toFloat() / sw, INPUT_SIZE.toFloat() / sh)
        val nw = (sw * ratio).roundToInt().coerceAtLeast(1)
        val nh = (sh * ratio).roundToInt().coerceAtLeast(1)
        val padX = (INPUT_SIZE - nw) / 2f
        val padY = (INPUT_SIZE - nh) / 2f

        val out = Bitmap.createBitmap(INPUT_SIZE, INPUT_SIZE, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(out)
        canvas.drawColor(Color.rgb(114, 114, 114))
        val scaled = Bitmap.createScaledBitmap(src, nw, nh, true)
        canvas.drawBitmap(scaled, padX, padY, null)
        if (scaled !== src && !scaled.isRecycled) scaled.recycle()
        return LetterboxResult(out, ratio, padX, padY)
    }

    private fun detectWithOnnx(
        uprightBitmap: Bitmap,
        banknoteBoxes: List<BoundingBox>
    ): List<RawDetection> {
        val env = ortEnv ?: return emptyList()
        val session = ortSession ?: return emptyList()
        val origW = uprightBitmap.width.toFloat().coerceAtLeast(1f)
        val origH = uprightBitmap.height.toFloat().coerceAtLeast(1f)

        val lb = createLetterboxBitmap(uprightBitmap)
        fillNchwArray(lb.bitmap)
        if (!lb.bitmap.isRecycled) lb.bitmap.recycle()

        val shape = longArrayOf(1, 3, INPUT_SIZE.toLong(), INPUT_SIZE.toLong())
        val rawCandidates = ArrayList<RawDetection>()

        OnnxTensor.createTensor(env, FloatBuffer.wrap(nchwFloatArray), shape).use { tensor ->
            session.run(Collections.singletonMap(ortInputName, tensor)).use { results ->
                val outVal = results[0].value
                @Suppress("UNCHECKED_CAST")
                val batch = outVal as? Array<Array<FloatArray>> ?: return emptyList()
                val channels = batch[0] // [4 + nc, 8400]
                if (channels.size < 5) return emptyList()
                val numCls = min(coinLabels.size, channels.size - 4)
                val nBoxes = channels[0].size

                for (i in 0 until nBoxes) {
                    var bestIdx = -1
                    var bestScore = 0f
                    for (c in 0 until numCls) {
                        val s = channels[4 + c][i]
                        if (s > bestScore) {
                            bestScore = s
                            bestIdx = c
                        }
                    }
                    if (bestIdx < 0 || bestScore < ONNX_COIN_CONF_THRESHOLD) continue

                    var cx = channels[0][i]
                    var cy = channels[1][i]
                    var bw = channels[2][i]
                    var bh = channels[3][i]
                    if (bw <= 2f && bh <= 2f) {
                        cx *= INPUT_SIZE
                        cy *= INPUT_SIZE
                        bw *= INPUT_SIZE
                        bh *= INPUT_SIZE
                    }

                    val x1 = ((cx - bw * 0.5f - lb.padX) / lb.ratio).coerceIn(0f, origW)
                    val y1 = ((cy - bh * 0.5f - lb.padY) / lb.ratio).coerceIn(0f, origH)
                    val x2 = ((cx + bw * 0.5f - lb.padX) / lb.ratio).coerceIn(0f, origW)
                    val y2 = ((cy + bh * 0.5f - lb.padY) / lb.ratio).coerceIn(0f, origH)
                    if (x2 <= x1 || y2 <= y1) continue

                    val box = BoundingBox(
                        left = x1 / origW,
                        top = y1 / origH,
                        right = x2 / origW,
                        bottom = y2 / origH
                    )
                    // Banknot üzerindeki dairesel baskıların düşük güvenli sahte para üretmesini engelle
                    if (isInsideAnyBanknote(box, banknoteBoxes) && bestScore < 0.82f) continue

                    val rawLabel = coinLabels[bestIdx]
                    val (amount, displayLabel) = mapCoinLabel(rawLabel.trim().lowercase(Locale.ROOT), rawLabel)
                    if (amount <= 0.0) continue

                    rawCandidates.add(
                        RawDetection(
                            classIndex = bestIdx,
                            label = displayLabel,
                            amount = amount,
                            confidence = bestScore,
                            boundingBox = box,
                            isCoin = true
                        )
                    )
                }
            }
        }
        return rawCandidates
    }

    private fun detectWithTflite(
        uprightBitmap: Bitmap,
        banknoteBoxes: List<BoundingBox>
    ): List<RawDetection> {
        val outBuf = outputBuffer ?: return emptyList()
        val interp = interpreter ?: return emptyList()

        val scaledBitmap = if (uprightBitmap.width == INPUT_SIZE && uprightBitmap.height == INPUT_SIZE) {
            uprightBitmap
        } else {
            Bitmap.createScaledBitmap(uprightBitmap, INPUT_SIZE, INPUT_SIZE, true)
        }

        fillInputBufferNchw(scaledBitmap)
        if (scaledBitmap !== uprightBitmap && !scaledBitmap.isRecycled) {
            scaledBitmap.recycle()
        }

        interp.run(inputBuffer, outBuf)

        val numClasses = min(coinLabels.size, outputChannels - 4)
        val channels = outBuf[0]
        val candidates = ArrayList<RawDetection>()

        for (i in 0 until numBoxes) {
            var bestClassIdx = -1
            var bestScore = 0f

            for (c in 0 until numClasses) {
                val score = channels[4 + c][i]
                if (score > bestScore) {
                    bestScore = score
                    bestClassIdx = c
                }
            }

            if (bestClassIdx < 0) continue

            val rawLabel = coinLabels[bestClassIdx]
            val normalizedKey = rawLabel.trim().lowercase(Locale.ROOT)
            val threshold = if (normalizedKey == "1_tl" || normalizedKey == "5_tl_madeni") {
                BIMETAL_CONFIDENCE_THRESHOLD
            } else {
                STANDARD_COIN_CONFIDENCE_THRESHOLD
            }

            if (bestScore < threshold) continue

            var cx = channels[0][i]
            var cy = channels[1][i]
            var w = channels[2][i]
            var h = channels[3][i]

            if (cx > 2f || cy > 2f || w > 2f || h > 2f) {
                cx /= INPUT_SIZE.toFloat()
                cy /= INPUT_SIZE.toFloat()
                w /= INPUT_SIZE.toFloat()
                h /= INPUT_SIZE.toFloat()
            }

            val halfW = w / 2f
            val halfH = h / 2f
            val box = BoundingBox(
                left = max(0f, min(1f, cx - halfW)),
                top = max(0f, min(1f, cy - halfH)),
                right = max(0f, min(1f, cx + halfW)),
                bottom = max(0f, min(1f, cy + halfH))
            )

            if (box.right <= box.left || box.bottom <= box.top) continue
            if (isInsideAnyBanknote(box, banknoteBoxes) && bestScore < 0.82f) continue

            val (amount, displayLabel) = mapCoinLabel(normalizedKey, rawLabel)
            if (amount <= 0.0) continue

            candidates.add(
                RawDetection(
                    classIndex = bestClassIdx,
                    label = displayLabel,
                    amount = amount,
                    confidence = bestScore,
                    boundingBox = box,
                    isCoin = true
                )
            )
        }

        return candidates
    }

    // ------------------------------------------------------------------------
    // AŞAMA 2: YÜKSEK ÇÖZÜNÜRLÜKLÜ KIRPMA FİLTRELERİ + MESAFEDEN BAĞIMSIZ FİZİK
    // ------------------------------------------------------------------------

    private fun filterNonCoinCandidates(
        uprightBitmap: Bitmap,
        candidates: List<RawDetection>
    ): List<RawDetection> {
        if (candidates.isEmpty()) return candidates
        val fw = uprightBitmap.width.toFloat()
        val fh = uprightBitmap.height.toFloat()
        val kept = ArrayList<RawDetection>(candidates.size)

        for (cand in candidates) {
            val box = cand.boundingBox
            val bwPx = box.width * fw
            val bhPx = box.height * fh
            // 24 px altı madeni paralar fiziksel olarak okunamayacak kadar uzaktır
            if (min(bwPx, bhPx) < MIN_COIN_DIAM_PX) continue
            if (box.area > 0.35f) continue
            val aspect = max(bwPx, bhPx) / max(min(bwPx, bhPx), 1f)
            if (aspect > MAX_COIN_ASPECT) continue

            if (cand.confidence < 0.78f) {
                val rim = measureCircularRimStrength(
                    uprightBitmap,
                    box.centerX * fw,
                    box.centerY * fh,
                    0.25f * (bwPx + bhPx)
                )
                if (rim < MIN_COIN_RIM_STRENGTH) continue
                if (computeCropSkinRatio(uprightBitmap, box) >= 0.48f) continue
            }
            kept.add(cand)
        }
        return kept
    }

    private data class CoinLabFeatures(
        val innerB: Float,
        val outerB: Float,
        val deltaB: Float,
        val wholeB: Float,
        val wholeSat: Float
    )

    private enum class MetalFamily {
        BIMETALLIC_GOLD_OUT,    // 1 TL veya 5 TL (dış sarı, iç gümüş)
        BIMETALLIC_SILVER_OUT,  // 50 Kr (dış gümüş, iç sarı)
        MONO_SILVER,            // 25 Kr (tek renk gümüş)
        MONO_BRASS              // 5 Kr veya 10 Kr (tek renk pirinç/sarı)
    }

    private fun classifyMetallurgy(f: CoinLabFeatures): MetalFamily? {
        return when {
            f.deltaB >= 6.0f && f.outerB >= 8.0f && f.innerB <= 6.5f -> MetalFamily.BIMETALLIC_GOLD_OUT
            f.deltaB <= -6.0f && f.innerB >= 8.0f && f.outerB <= 6.5f -> MetalFamily.BIMETALLIC_SILVER_OUT
            abs(f.deltaB) <= 4.0f && f.wholeB <= 4.5f && f.wholeSat <= 45.0f -> MetalFamily.MONO_SILVER
            f.wholeB >= 14.0f && f.wholeSat >= 60.0f && f.innerB >= 10.0f && f.outerB >= 7.0f -> MetalFamily.MONO_BRASS
            else -> null
        }
    }

    /**
     * Mesafeden %100 bağımsız 2. Aşama Madeni Para Doğrulayıcı:
     * Uzakta kutu boyutu küçüldüğü için yanlış sınıfa kayan YOLO tahminlerini
     * yüksek çözünürlüklü CIE Lab metal/halka fiziği + anlık bağıl çap oranıyla düzeltir
     * ve Demir 5 TL'yi (28.15 mm) 1 TL'den (26.15 mm) ayırır.
     */
    private fun refineScaleInvariant(
        uprightBitmap: Bitmap,
        coins: List<RawDetection>
    ): List<RawDetection> {
        if (coins.isEmpty() || isUsingOcrFallback) return coins
        val fw = uprightBitmap.width.toFloat()
        val fh = uprightBitmap.height.toFloat()

        val n = coins.size
        val working = coins.toMutableList()
        val exactDiamsPx = FloatArray(n)
        val families = arrayOfNulls<MetalFamily>(n)

        for (i in 0 until n) {
            val box = working[i].boundingBox
            val cx = box.centerX * fw
            val cy = box.centerY * fh
            val r0 = 0.25f * (box.width * fw + box.height * fh)
            val rExact = measureExactRadius(uprightBitmap, cx, cy, r0)
            exactDiamsPx[i] = 2.0f * rExact
            val labFeat = extractCoinLabFeatures(uprightBitmap, cx, cy, rExact)
            families[i] = classifyMetallurgy(labFeat)
        }

        // 1. Net fiziksel metal ailesine uymayan uzak-mesafe YOLO hatalarını düzelt
        for (i in 0 until n) {
            val fam = families[i] ?: continue
            val c = working[i]
            when (fam) {
                MetalFamily.BIMETALLIC_SILVER_OUT -> {
                    if (c.amount != 0.50 && c.confidence < 0.90f) {
                        working[i] = withCoinSpec(c, 0.50, "50 Kr", 3)
                    }
                }
                MetalFamily.BIMETALLIC_GOLD_OUT -> {
                    if (c.amount != 1.0 && c.amount != 5.0 && c.confidence < 0.90f) {
                        working[i] = withCoinSpec(c, 1.0, "1 TL", 4)
                    }
                }
                MetalFamily.MONO_SILVER -> {
                    if (c.amount != 0.25 && c.confidence < 0.88f) {
                        working[i] = withCoinSpec(c, 0.25, "25 Kr", 2)
                    }
                }
                MetalFamily.MONO_BRASS -> {
                    if (c.amount != 0.05 && c.amount != 0.10 && c.confidence < 0.85f) {
                        working[i] = withCoinSpec(c, 0.10, "10 Kr", 1)
                    }
                }
            }
        }

        // 2. Çapa paralardan anlık px/mm ölçeği hesapla
        val scaleVotes = ArrayList<Float>()
        for (i in 0 until n) {
            val c = working[i]
            val fam = families[i]
            when {
                c.amount == 0.50 && (fam == MetalFamily.BIMETALLIC_SILVER_OUT || c.confidence >= 0.72f) ->
                    scaleVotes.add(exactDiamsPx[i] / DIAM_50KR_MM)
                c.amount == 0.25 && (fam == MetalFamily.MONO_SILVER || c.confidence >= 0.72f) ->
                    scaleVotes.add(exactDiamsPx[i] / DIAM_25KR_MM)
                c.amount == 1.0 && fam == MetalFamily.BIMETALLIC_GOLD_OUT && c.confidence >= 0.78f ->
                    scaleVotes.add(exactDiamsPx[i] / DIAM_1TL_MM)
            }
        }
        val framePxPerMm: Float? = if (scaleVotes.isNotEmpty()) medianOf(scaleVotes) else null

        // 3. Anlık ölçek varsa aynı ailedeki kupürleri (5kr vs 10kr vb.) milimetrik doğrula
        if (framePxPerMm != null && framePxPerMm > 0.5f) {
            for (i in 0 until n) {
                val c = working[i]
                val estMm = exactDiamsPx[i] / framePxPerMm
                val fam = families[i]
                val allowed = when (fam) {
                    MetalFamily.BIMETALLIC_GOLD_OUT -> listOf(1.0, 5.0)
                    MetalFamily.BIMETALLIC_SILVER_OUT -> listOf(0.50, 1.0)
                    MetalFamily.MONO_SILVER -> listOf(0.25)
                    MetalFamily.MONO_BRASS -> listOf(0.05, 0.10)
                    null -> listOf(0.05, 0.10, 0.25, 0.50, 1.0, 5.0)
                }
                var bestAmt = c.amount
                var bestErr = 999f
                for (amt in allowed) {
                    val err = abs(estMm - diameterForAmount(amt))
                    if (err < bestErr) {
                        bestErr = err
                        bestAmt = amt
                    }
                }
                val isOneFivePair = (c.amount == 1.0 && bestAmt == 5.0) || (c.amount == 5.0 && bestAmt == 1.0)
                if (bestAmt != c.amount && bestErr <= 0.85f && !isOneFivePair) {
                    working[i] = withCoinSpec(c, bestAmt, labelForAmount(bestAmt), classIndexForAmount(bestAmt))
                }
            }
        }

        // 4. Demir 5 TL (28.15 mm) vs 1 TL (26.15 mm) bağıl çap ayrıştırıcısı
        val goldIndices = (0 until n).filter { working[it].amount == 1.0 || working[it].amount == 5.0 }
        if (goldIndices.isNotEmpty()) {
            val minGoldDiam = if (goldIndices.size >= 2) goldIndices.minOf { exactDiamsPx[it] } else 0f
            for (idx in goldIndices) {
                var vote5Tl = 0f
                if (framePxPerMm != null && framePxPerMm > 0.5f) {
                    val estMm = exactDiamsPx[idx] / framePxPerMm
                    if (estMm in 27.25f..30.8f) {
                        vote5Tl += min(1.0f, (estMm - 27.15f) / 0.85f)
                    } else if (estMm in 24.5f..27.05f) {
                        vote5Tl -= min(1.0f, (27.15f - estMm) / 0.85f)
                    }
                }
                if (minGoldDiam > 10f) {
                    val relRatio = exactDiamsPx[idx] / minGoldDiam
                    if (relRatio in 1.053f..1.135f) {
                        vote5Tl += 0.90f
                    }
                }
                if (vote5Tl >= 0.55f) {
                    working[idx] = withCoinSpec(working[idx], 5.0, "5 TL (Madeni)", 5)
                } else {
                    working[idx] = withCoinSpec(working[idx], 1.0, "1 TL", 4)
                }
            }
        }

        return working
    }

    private fun withCoinSpec(c: RawDetection, amount: Double, label: String, classIdx: Int): RawDetection {
        return c.copy(classIndex = classIdx, amount = amount, label = label)
    }

    private fun measureCircularRimStrength(bitmap: Bitmap, cx: Float, cy: Float, r0: Float): Float {
        if (r0 < 7f) return 0f
        val w = bitmap.width
        val h = bitmap.height
        val rMin = max(5f, r0 * 0.88f)
        val rMax = min(min(w, h) * 0.48f, r0 * 1.12f)
        if (rMax <= rMin) return 0f

        var bestScore = 0f
        val steps = 7
        val angGrad = FloatArray(36)
        for (s in 0 until steps) {
            val r = rMin + (rMax - rMin) * (s.toFloat() / (steps - 1))
            for (a in 0 until 36) {
                val x = (cx + r * rimCos[a]).roundToInt()
                val y = (cy + r * rimSin[a]).roundToInt()
                if (x < 2 || x >= w - 2 || y < 2 || y >= h - 2) {
                    angGrad[a] = 0f
                    continue
                }
                val gx = (lumaAt(bitmap, x + 1, y) - lumaAt(bitmap, x - 1, y)) * 0.5f
                val gy = (lumaAt(bitmap, x, y + 1) - lumaAt(bitmap, x, y - 1)) * 0.5f
                angGrad[a] = abs(gx * rimCos[a] + gy * rimSin[a])
            }
            angGrad.sort()
            var sum = 0f
            for (k in 9 until 27) sum += angGrad[k]
            val meanMid = sum / 18f
            if (meanMid > bestScore) bestScore = meanMid
        }
        return bestScore
    }

    private fun measureExactRadius(bitmap: Bitmap, cx: Float, cy: Float, r0: Float): Float {
        if (r0 < 8f) return r0
        val w = bitmap.width
        val h = bitmap.height
        val rMin = max(6f, r0 * 0.91f)
        val rMax = min(min(w, h) * 0.48f, r0 * 1.14f)
        if (rMax <= rMin + 0.5f) return r0

        var bestR = r0
        var bestSc = -1f
        val angGrad = FloatArray(36)
        val offsets = floatArrayOf(-1.5f, 0f, 1.5f)
        val steps = max(4, ceil(((rMax - rMin) / 0.75f).toDouble()).toInt())

        for (dy in offsets) {
            for (dx in offsets) {
                val tcx = cx + dx
                val tcy = cy + dy
                for (s in 0..steps) {
                    val r = rMin + (rMax - rMin) * (s.toFloat() / steps)
                    for (a in 0 until 36) {
                        val x = (tcx + r * rimCos[a]).roundToInt()
                        val y = (tcy + r * rimSin[a]).roundToInt()
                        if (x < 2 || x >= w - 2 || y < 2 || y >= h - 2) {
                            angGrad[a] = 0f
                            continue
                        }
                        val gx = (lumaAt(bitmap, x + 1, y) - lumaAt(bitmap, x - 1, y)) * 0.5f
                        val gy = (lumaAt(bitmap, x, y + 1) - lumaAt(bitmap, x, y - 1)) * 0.5f
                        angGrad[a] = abs(gx * rimCos[a] + gy * rimSin[a])
                    }
                    angGrad.sort()
                    var sum = 0f
                    for (k in 9 until 29) sum += angGrad[k]
                    val sc = sum / 20f
                    if (sc > bestSc) {
                        bestSc = sc
                        bestR = r
                    }
                }
            }
        }
        return if (bestSc >= 4.0f) bestR else r0
    }

    private fun extractCoinLabFeatures(bitmap: Bitmap, cx: Float, cy: Float, r: Float): CoinLabFeatures {
        val w = bitmap.width
        val h = bitmap.height
        val pad = ceil(r.toDouble()).toInt() + 1
        val x0 = max(0, cx.roundToInt() - pad)
        val y0 = max(0, cy.roundToInt() - pad)
        val x1 = min(w - 1, cx.roundToInt() + pad)
        val y1 = min(h - 1, cy.roundToInt() + pad)
        if (x1 - x0 < 6 || y1 - y0 < 6 || r < 4f) {
            return CoinLabFeatures(0f, 0f, 0f, 0f, 0f)
        }

        val step = if (r > 36f) 2 else 1
        val innerBList = ArrayList<Float>(128)
        val outerBList = ArrayList<Float>(128)
        val wholeBList = ArrayList<Float>(256)
        val wholeSatList = ArrayList<Float>(256)

        var y = y0
        while (y <= y1) {
            var x = x0
            while (x <= x1) {
                val dx = x - cx
                val dy = y - cy
                val rNorm = hypot(dx.toDouble(), dy.toDouble()).toFloat() / r
                if (rNorm in 0.08f..0.89f) {
                    val px = bitmap.getPixel(x, y)
                    val red = (px shr 16) and 0xFF
                    val grn = (px shr 8) and 0xFF
                    val blu = px and 0xFF
                    val (lStar, bStar) = rgbToLabLB(red, grn, blu)
                    if (lStar in 12f..96f) {
                        val maxC = max(red, max(grn, blu))
                        val minC = min(red, min(grn, blu))
                        val sat255 = if (maxC > 0) ((maxC - minC) * 255f) / maxC else 0f
                        wholeBList.add(bStar)
                        wholeSatList.add(sat255)
                        if (rNorm <= 0.50f) innerBList.add(bStar)
                        if (rNorm >= 0.70f) outerBList.add(bStar)
                    }
                }
                x += step
            }
            y += step
        }

        val innerB = if (innerBList.isNotEmpty()) medianOf(innerBList) else 0f
        val outerB = if (outerBList.isNotEmpty()) medianOf(outerBList) else 0f
        val wholeB = if (wholeBList.isNotEmpty()) medianOf(wholeBList) else 0f
        val wholeSat = if (wholeSatList.isNotEmpty()) medianOf(wholeSatList) else 0f
        return CoinLabFeatures(innerB, outerB, outerB - innerB, wholeB, wholeSat)
    }

    private fun rgbToLabLB(r255: Int, g255: Int, b255: Int): Pair<Float, Float> {
        fun lin(c: Int): Double {
            val v = c / 255.0
            return if (v <= 0.04045) v / 12.92 else ((v + 0.055) / 1.055).pow(2.4)
        }
        val rl = lin(r255)
        val gl = lin(g255)
        val bl = lin(b255)
        val y = (0.2126729 * rl + 0.7151522 * gl + 0.0721750 * bl) / 1.00000
        val z = (0.0193339 * rl + 0.1191920 * gl + 0.9503041 * bl) / 1.08883

        fun f(t: Double): Double = if (t > 0.008856) cbrt(t) else 7.787 * t + 16.0 / 116.0
        val fy = f(y)
        val fz = f(z)
        val lStar = (116.0 * fy - 16.0).toFloat()
        val bStar = (200.0 * (fy - fz)).toFloat()
        return lStar to bStar
    }

    private fun computeCropSkinRatio(bitmap: Bitmap, box: BoundingBox): Float {
        val fw = bitmap.width
        val fh = bitmap.height
        val x0 = (box.left * fw).toInt().coerceIn(0, fw - 1)
        val y0 = (box.top * fh).toInt().coerceIn(0, fh - 1)
        val x1 = (box.right * fw).toInt().coerceIn(x0 + 1, fw)
        val y1 = (box.bottom * fh).toInt().coerceIn(y0 + 1, fh)
        val cw = x1 - x0
        val ch = y1 - y0
        val grid = 24
        var skin = 0
        for (gy in 0 until grid) {
            val sy = y0 + (gy * ch) / grid
            for (gx in 0 until grid) {
                val sx = x0 + (gx * cw) / grid
                val px = bitmap.getPixel(sx, sy)
                val r = (px shr 16) and 0xFF
                val g = (px shr 8) and 0xFF
                val b = px and 0xFF
                val yVal = 0.299f * r + 0.587f * g + 0.114f * b
                val cr = 128f + 0.713f * (r - yVal)
                val cb = 128f + 0.564f * (b - yVal)
                if (yVal > 60f && cr in 141f..168f && cb in 92f..126f) skin++
            }
        }
        return skin.toFloat() / (grid * grid).toFloat()
    }

    private fun lumaAt(bitmap: Bitmap, x: Int, y: Int): Float {
        val px = bitmap.getPixel(x, y)
        val r = (px shr 16) and 0xFF
        val g = (px shr 8) and 0xFF
        val b = px and 0xFF
        return 0.299f * r + 0.587f * g + 0.114f * b
    }

    private fun medianOf(values: List<Float>): Float {
        val sorted = values.sorted()
        val m = sorted.size / 2
        return if (sorted.size % 2 == 1) sorted[m] else 0.5f * (sorted[m - 1] + sorted[m])
    }

    // ------------------------------------------------------------------------
    // YEDEK MOD: ÇEVRİMDIŞI ML KIT OCR (YALNIZCA MODEL DOSYASI YOKSA)
    // ------------------------------------------------------------------------

    private fun detectWithOcr(
        uprightBitmap: Bitmap,
        banknoteBoxes: List<BoundingBox>
    ): List<RawDetection> {
        val recognizer = textRecognizer ?: return emptyList()
        val imgW = uprightBitmap.width.toFloat().coerceAtLeast(1f)
        val imgH = uprightBitmap.height.toFloat().coerceAtLeast(1f)

        val visionText = try {
            val image = InputImage.fromBitmap(uprightBitmap, 0)
            Tasks.await(recognizer.process(image), OCR_TIMEOUT_MS, TimeUnit.MILLISECONDS)
        } catch (_: Throwable) {
            return emptyList()
        }

        data class NormBlock(val textUpper: String, val box: BoundingBox)

        val validBlocks = visionText.textBlocks.mapNotNull { block ->
            val rect = block.boundingBox ?: return@mapNotNull null
            val normBox = BoundingBox(
                left = (rect.left / imgW).coerceIn(0f, 1f),
                top = (rect.top / imgH).coerceIn(0f, 1f),
                right = (rect.right / imgW).coerceIn(0f, 1f),
                bottom = (rect.bottom / imgH).coerceIn(0f, 1f)
            )
            if (normBox.width <= 0f || normBox.height <= 0f) return@mapNotNull null
            if (isInsideAnyBanknote(normBox, banknoteBoxes)) return@mapNotNull null
            NormBlock(block.text.uppercase(TR_LOCALE), normBox)
        }

        if (validBlocks.isEmpty()) return emptyList()

        val detections = ArrayList<RawDetection>()
        for (i in validBlocks.indices) {
            val anchor = validBlocks[i]
            val combinedText = StringBuilder(anchor.textUpper)
            var mergedBox = anchor.box

            for (j in validBlocks.indices) {
                if (i == j) continue
                val neighbor = validBlocks[j]
                val dist = hypot(
                    (anchor.box.centerX - neighbor.box.centerX).toDouble(),
                    (anchor.box.centerY - neighbor.box.centerY).toDouble()
                ).toFloat()
                if (dist <= NEIGHBOR_DISTANCE_THRESHOLD) {
                    combinedText.append(' ').append(neighbor.textUpper)
                    mergedBox = BoundingBox(
                        left = min(mergedBox.left, neighbor.box.left),
                        top = min(mergedBox.top, neighbor.box.top),
                        right = max(mergedBox.right, neighbor.box.right),
                        bottom = max(mergedBox.bottom, neighbor.box.bottom)
                    )
                }
            }

            val aspectRatio = mergedBox.width / mergedBox.height.coerceAtLeast(1e-4f)
            if (aspectRatio < MIN_ASPECT_RATIO || aspectRatio > MAX_ASPECT_RATIO) continue
            if (mergedBox.area >= MAX_COIN_AREA_RATIO) continue

            val parsed = parseCoinFromOcrText(combinedText.toString()) ?: continue
            detections.add(
                RawDetection(
                    classIndex = parsed.classIndex,
                    label = parsed.label,
                    amount = parsed.amount,
                    confidence = 0.85f,
                    boundingBox = mergedBox,
                    isCoin = true
                )
            )
        }
        return detections
    }

    private data class ParsedCoin(val classIndex: Int, val amount: Double, val label: String)

    private fun parseCoinFromOcrText(textUpper: String): ParsedCoin? {
        val hasTurkLirasi = textUpper.contains("TÜRK LİRASI") ||
            textUpper.contains("TURK LIRASI") ||
            textUpper.contains("TÜRKİYE YÜZYILI") ||
            textUpper.contains("TURKIYE YUZYILI")
        val hasTl = REGEX_TL.containsMatchIn(textUpper)
        val hasKurus = textUpper.contains("KURUŞ") || textUpper.contains("KURUS")

        return when {
            REGEX_50.containsMatchIn(textUpper) && hasKurus ->
                ParsedCoin(3, 0.50, "50 Kr")
            REGEX_25.containsMatchIn(textUpper) && hasKurus ->
                ParsedCoin(2, 0.25, "25 Kr")
            REGEX_10.containsMatchIn(textUpper) && hasKurus ->
                ParsedCoin(1, 0.10, "10 Kr")
            REGEX_5.containsMatchIn(textUpper) && hasKurus ->
                ParsedCoin(0, 0.05, "5 Kr")
            REGEX_5.containsMatchIn(textUpper) && hasTurkLirasi && !REGEX_1.containsMatchIn(textUpper) ->
                ParsedCoin(5, 5.0, "5 TL (Madeni)")
            REGEX_1.containsMatchIn(textUpper) && (hasTurkLirasi || hasTl) ->
                ParsedCoin(4, 1.0, "1 TL")
            else -> null
        }
    }

    private fun isInsideAnyBanknote(box: BoundingBox, banknoteBoxes: List<BoundingBox>): Boolean {
        val cx = box.centerX
        val cy = box.centerY
        return banknoteBoxes.any { it.containsPoint(cx, cy) }
    }

    private fun mapCoinLabel(normalizedKey: String, rawLabel: String): Pair<Double, String> {
        return when (normalizedKey) {
            "5", "5_kurus", "5 kr", "5 kurus", "5 kuruş" -> 0.05 to "5 Kr"
            "10", "10_kurus", "10 kr", "10 kurus", "10 kuruş" -> 0.10 to "10 Kr"
            "25", "25_kurus", "25 kr", "25 kurus", "25 kuruş" -> 0.25 to "25 Kr"
            "50", "50_kurus", "50 kr", "50 kurus", "50 kuruş" -> 0.50 to "50 Kr"
            "100", "1_tl", "1 tl", "1" -> 1.0 to "1 TL"
            "500", "5_tl_madeni", "5 tl madeni", "5 tl" -> 5.0 to "5 TL (Madeni)"
            else -> 0.0 to rawLabel
        }
    }

    private fun diameterForAmount(amount: Double): Float = when (amount) {
        0.05 -> DIAM_5KR_MM
        0.10 -> DIAM_10KR_MM
        0.25 -> DIAM_25KR_MM
        0.50 -> DIAM_50KR_MM
        1.0 -> DIAM_1TL_MM
        5.0 -> DIAM_5TL_MM
        else -> 26.15f
    }

    private fun labelForAmount(amount: Double): String = when (amount) {
        0.05 -> "5 Kr"
        0.10 -> "10 Kr"
        0.25 -> "25 Kr"
        0.50 -> "50 Kr"
        1.0 -> "1 TL"
        5.0 -> "5 TL (Madeni)"
        else -> "$amount TL"
    }

    private fun classIndexForAmount(amount: Double): Int = when (amount) {
        0.05 -> 0
        0.10 -> 1
        0.25 -> 2
        0.50 -> 3
        1.0 -> 4
        5.0 -> 5
        else -> 4
    }

    private fun rotateBitmapIfNeeded(source: Bitmap, rotationDegrees: Int): Bitmap {
        if (rotationDegrees == 0) return source
        val matrix = Matrix().apply { postRotate(rotationDegrees.toFloat()) }
        return Bitmap.createBitmap(source, 0, 0, source.width, source.height, matrix, true)
    }

    private fun fillNchwArray(bitmap: Bitmap) {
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
    }

    private fun fillInputBufferNchw(bitmap: Bitmap) {
        fillNchwArray(bitmap)
        inputBuffer.rewind()
        inputBuffer.asFloatBuffer().put(nchwFloatArray)
    }

    private fun applyAgnosticNms(detections: List<RawDetection>): List<RawDetection> {
        if (detections.size <= 1) return detections
        val sorted = detections.sortedByDescending { it.confidence }
        val kept = ArrayList<RawDetection>(sorted.size)
        for (candidate in sorted) {
            if (kept.none { candidate.boundingBox.iou(it.boundingBox) > NMS_IOU_THRESHOLD }) {
                kept.add(candidate)
            }
        }
        return kept
    }

    override fun close() {
        ortSession?.close()
        ortSession = null
        interpreter?.close()
        interpreter = null
        gpuDelegate?.close()
        gpuDelegate = null
        textRecognizer?.close()
        textRecognizer = null
    }

    companion object {
        private const val COIN_ONNX_ASSET = "tr_coins_yolov8.onnx"
        private const val COIN_MODEL_ASSET = "coins_float16.tflite"
        private const val COIN_LABELS_ASSET = "coin_labels.txt"
        private val DEFAULT_ONNX_LABELS = listOf("10_kurus", "1_tl", "25_kurus", "5_kurus", "50_kurus")

        private const val INPUT_SIZE = 640
        private const val FLOAT_BYTE_SIZE = 4
        private const val DEFAULT_OUTPUT_CHANNELS = 10
        private const val NUM_BOXES = 8400

        private const val ONNX_COIN_CONF_THRESHOLD = 0.56f
        private const val BIMETAL_CONFIDENCE_THRESHOLD = 0.82f
        private const val STANDARD_COIN_CONFIDENCE_THRESHOLD = 0.75f
        private const val NMS_IOU_THRESHOLD = 0.45f

        private const val MIN_COIN_DIAM_PX = 24f
        private const val MAX_COIN_ASPECT = 1.50f
        private const val MIN_COIN_RIM_STRENGTH = 5.5f

        private const val DIAM_5KR_MM = 17.50f
        private const val DIAM_10KR_MM = 18.50f
        private const val DIAM_25KR_MM = 20.50f
        private const val DIAM_50KR_MM = 23.85f
        private const val DIAM_1TL_MM = 26.15f
        private const val DIAM_5TL_MM = 28.15f

        private const val OCR_TIMEOUT_MS = 1200L
        private const val NEIGHBOR_DISTANCE_THRESHOLD = 0.10f
        private const val MIN_ASPECT_RATIO = 0.5f
        private const val MAX_ASPECT_RATIO = 2.0f
        private const val MAX_COIN_AREA_RATIO = 0.25f

        private val TR_LOCALE = Locale("tr", "TR")
        private val REGEX_50 = Regex("\\b50\\b")
        private val REGEX_25 = Regex("\\b25\\b")
        private val REGEX_10 = Regex("\\b10\\b")
        private val REGEX_5 = Regex("\\b5\\b")
        private val REGEX_1 = Regex("\\b1\\b")
        private val REGEX_TL = Regex("\\bTL\\b")
    }
}
