package com.tlparasayar.app.ml

import android.content.Context
import android.graphics.Bitmap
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
import java.io.FileInputStream
import java.io.InputStreamReader
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.MappedByteBuffer
import java.nio.channels.FileChannel
import java.util.Locale
import java.util.concurrent.TimeUnit
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

/**
 * Hybrid Turkish Lira coin detector supporting:
 * 1) Priority Mode: Custom TFLite model (coins_float16.tflite + coin_labels.txt) in (1, 3, 640, 640) NCHW format.
 * 2) Fallback Mode: Offline ML Kit Text Recognition (OCR) with banknote overlap filtering and geometric constraints.
 */
class CoinDetector(private val context: Context) : AutoCloseable {

    private var interpreter: Interpreter? = null
    private var gpuDelegate: GpuDelegate? = null
    private var coinLabels: List<String> = emptyList()
    private var outputChannels: Int = DEFAULT_OUTPUT_CHANNELS
    private var numBoxes: Int = NUM_BOXES
    private var outputBuffer: Array<Array<FloatArray>>? = null

    private var textRecognizer: TextRecognizer? = null

    var isUsingOcrFallback: Boolean = false
        private set

    // Pre-allocated TFLite input buffers
    private val pixelBuffer = IntArray(INPUT_SIZE * INPUT_SIZE)
    private val nchwFloatArray = FloatArray(3 * INPUT_SIZE * INPUT_SIZE)
    private val inputBuffer: ByteBuffer = ByteBuffer
        .allocateDirect(1 * 3 * INPUT_SIZE * INPUT_SIZE * FLOAT_BYTE_SIZE)
        .order(ByteOrder.nativeOrder())

    init {
        initialize()
    }

    private fun initialize() {
        val assetList = try {
            context.assets.list("")?.toSet() ?: emptySet()
        } catch (_: Throwable) {
            emptySet()
        }

        if (COIN_MODEL_ASSET in assetList && COIN_LABELS_ASSET in assetList) {
            val loadedLabels = loadCoinLabels()
            val modelBuffer = loadModelBuffer()
            if (loadedLabels.isNotEmpty() && modelBuffer != null && initTflite(modelBuffer, loadedLabels)) {
                isUsingOcrFallback = false
                return
            }
        }

        // Fallback to offline ML Kit OCR
        isUsingOcrFallback = true
        textRecognizer = TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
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

    private fun loadModelBuffer(): MappedByteBuffer? {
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
        val rotatedBitmap = rotateBitmapIfNeeded(bitmap, rotationDegrees)
        return try {
            val detections = if (!isUsingOcrFallback && interpreter != null) {
                detectWithTflite(rotatedBitmap, banknoteBoxes)
            } else {
                detectWithOcr(rotatedBitmap, banknoteBoxes)
            }
            applyAgnosticNms(detections)
        } finally {
            if (rotatedBitmap !== bitmap && !rotatedBitmap.isRecycled) {
                rotatedBitmap.recycle()
            }
        }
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
            if (isInsideAnyBanknote(box, banknoteBoxes)) continue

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

        data class NormBlock(
            val textUpper: String,
            val box: BoundingBox
        )

        val validBlocks = visionText.textBlocks.mapNotNull { block ->
            val rect = block.boundingBox ?: return@mapNotNull null
            val normBox = BoundingBox(
                left = (rect.left / imgW).coerceIn(0f, 1f),
                top = (rect.top / imgH).coerceIn(0f, 1f),
                right = (rect.right / imgW).coerceIn(0f, 1f),
                bottom = (rect.bottom / imgH).coerceIn(0f, 1f)
            )
            if (normBox.width <= 0f || normBox.height <= 0f) return@mapNotNull null

            // Critical Banknote Overlap Filter: ignore text centered inside any banknote
            if (isInsideAnyBanknote(normBox, banknoteBoxes)) return@mapNotNull null

            NormBlock(
                textUpper = block.text.uppercase(TR_LOCALE),
                box = normBox
            )
        }

        if (validBlocks.isEmpty()) return emptyList()

        val detections = ArrayList<RawDetection>()
        for (i in validBlocks.indices) {
            val anchor = validBlocks[i]
            val combinedText = StringBuilder(anchor.textUpper)
            var mergedBox = anchor.box

            // Include close neighbor text blocks belonging to the same coin face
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

            // Geometric Filter: aspect ratio [0.5 .. 2.0] and area < 25% of frame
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

    private data class ParsedCoin(
        val classIndex: Int,
        val amount: Double,
        val label: String
    )

    private fun parseCoinFromOcrText(textUpper: String): ParsedCoin? {
        val hasTurkLirasi = textUpper.contains("TÜRK LİRASI") ||
            textUpper.contains("TURK LIRASI") ||
            textUpper.contains("TÜRKİYE YÜZYILI") ||
            textUpper.contains("TURKIYE YUZYILI")
        val hasTl = REGEX_TL.containsMatchIn(textUpper)
        val hasKurus = textUpper.contains("KURUŞ") || textUpper.contains("KURUS")

        return when {
            REGEX_5.containsMatchIn(textUpper) && hasTurkLirasi ->
                ParsedCoin(classIndex = 5, amount = 5.0, label = "5 TL (Madeni)")

            REGEX_1.containsMatchIn(textUpper) && (hasTurkLirasi || hasTl) ->
                ParsedCoin(classIndex = 4, amount = 1.0, label = "1 TL")

            REGEX_50.containsMatchIn(textUpper) && hasKurus ->
                ParsedCoin(classIndex = 3, amount = 0.50, label = "50 Kr")

            REGEX_25.containsMatchIn(textUpper) && hasKurus ->
                ParsedCoin(classIndex = 2, amount = 0.25, label = "25 Kr")

            REGEX_10.containsMatchIn(textUpper) && hasKurus ->
                ParsedCoin(classIndex = 1, amount = 0.10, label = "10 Kr")

            REGEX_5.containsMatchIn(textUpper) && hasKurus ->
                ParsedCoin(classIndex = 0, amount = 0.05, label = "5 Kr")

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
            "5_kurus", "5 kr", "5 kurus", "5 kuruş" -> 0.05 to "5 Kr"
            "10_kurus", "10 kr", "10 kurus", "10 kuruş" -> 0.10 to "10 Kr"
            "25_kurus", "25 kr", "25 kurus", "25 kuruş" -> 0.25 to "25 Kr"
            "50_kurus", "50 kr", "50 kurus", "50 kuruş" -> 0.50 to "50 Kr"
            "1_tl", "1 tl" -> 1.0 to "1 TL"
            "5_tl_madeni", "5 tl madeni", "5 tl" -> 5.0 to "5 TL (Madeni)"
            else -> 0.0 to rawLabel
        }
    }

    private fun rotateBitmapIfNeeded(source: Bitmap, rotationDegrees: Int): Bitmap {
        if (rotationDegrees == 0) return source
        val matrix = Matrix().apply { postRotate(rotationDegrees.toFloat()) }
        return Bitmap.createBitmap(source, 0, 0, source.width, source.height, matrix, true)
    }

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
        interpreter?.close()
        interpreter = null
        gpuDelegate?.close()
        gpuDelegate = null
        textRecognizer?.close()
        textRecognizer = null
    }

    companion object {
        private const val COIN_MODEL_ASSET = "coins_float16.tflite"
        private const val COIN_LABELS_ASSET = "coin_labels.txt"

        private const val INPUT_SIZE = 640
        private const val FLOAT_BYTE_SIZE = 4
        private const val DEFAULT_OUTPUT_CHANNELS = 10
        private const val NUM_BOXES = 8400
        private const val BIMETAL_CONFIDENCE_THRESHOLD = 0.82f
        private const val STANDARD_COIN_CONFIDENCE_THRESHOLD = 0.75f
        private const val NMS_IOU_THRESHOLD = 0.45f

        private const val OCR_TIMEOUT_MS = 1200L
        private const val NEIGHBOR_DISTANCE_THRESHOLD = 0.16f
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
