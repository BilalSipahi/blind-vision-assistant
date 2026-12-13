package com.example.blindvision.detector

import android.content.Context
import android.graphics.Bitmap
import org.tensorflow.lite.Interpreter
import org.tensorflow.lite.gpu.CompatibilityList
import org.tensorflow.lite.gpu.GpuDelegate
import org.tensorflow.lite.support.common.FileUtil
import java.io.Closeable
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Edge AI YOLO TensorFlow Lite object detector helper.
 *
 * - Dynamically reads class labels from `labels.txt` without hardcoding class counts.
 * - Resizes incoming [Bitmap] frames to `640x640` and normalizes RGB channels to `0.0f..1.0f`
 *   in `[1, 640, 640, 3]` (NHWC) layout (or NCHW if the loaded model requires it).
 * - Decodes `[1, 4 + numClasses, 8400]` (and transposed) YOLO tensors with configurable
 *   general confidence threshold (`0.45f`), IoU NMS (`0.45f`), `ignoredClasses`, and
 *   per-class `classThresholds`.
 */
class ObjectDetectorHelper(
    context: Context,
    modelPath: String = DEFAULT_MODEL_PATH,
    labelPath: String = DEFAULT_LABEL_PATH,
    confidenceThreshold: Float = DetectorFilterConfig.DEFAULT_CONFIDENCE_THRESHOLD,
    iouThreshold: Float = DetectorFilterConfig.DEFAULT_IOU_THRESHOLD,
    ignoredClasses: Set<String> = emptySet(),
    classThresholds: Map<String, Float> = emptyMap(),
    useGpuDelegate: Boolean = true,
    numThreads: Int = DEFAULT_NUM_THREADS
) : Closeable {

    val labels: List<String> = LabelLoader.loadFromAssets(context, labelPath)
    val numClasses: Int get() = labels.size
    val resolvedModelPath: String

    val inputSize: Int
    val isNchwInput: Boolean
    val isTransposedOutput: Boolean
    val numChannels: Int
    val numAnchors: Int
    val isGpuDelegateActive: Boolean

    private val interpreter: Interpreter
    private var gpuDelegate: GpuDelegate? = null
    private val postProcessor: YoloPostProcessor

    private val inputBuffer: ByteBuffer
    private val pixelBuffer: IntArray

    private val outputChannelFirst: Array<Array<FloatArray>>?
    private val outputAnchorFirst: Array<Array<FloatArray>>?

    @Volatile
    private var filterConfig: DetectorFilterConfig = DetectorFilterConfig(
        confidenceThreshold = confidenceThreshold,
        iouThreshold = iouThreshold,
        ignoredClasses = ignoredClasses,
        classThresholds = classThresholds
    )

    @Volatile
    private var isClosed: Boolean = false

    private val inferenceLock = Any()

    init {
        resolvedModelPath = resolveModelAssetPath(context, modelPath)

        var activeGpu = false
        val options = Interpreter.Options()
        if (useGpuDelegate) {
            try {
                val compatList = CompatibilityList()
                if (compatList.isDelegateSupportedOnThisDevice) {
                    val delegate = GpuDelegate(compatList.bestOptionsForThisDevice)
                    options.addDelegate(delegate)
                    gpuDelegate = delegate
                    activeGpu = true
                } else {
                    options.setNumThreads(numThreads)
                }
            } catch (_: Throwable) {
                gpuDelegate?.close()
                gpuDelegate = null
                options.setNumThreads(numThreads)
            }
        } else {
            options.setNumThreads(numThreads)
        }
        isGpuDelegateActive = activeGpu

        val modelBuffer = FileUtil.loadMappedFile(context, resolvedModelPath)
        interpreter = Interpreter(modelBuffer, options)

        val inputShape = interpreter.getInputTensor(0).shape()
        require(inputShape.size == 4) {
            "Expected 4D input tensor, got shape ${inputShape.contentToString()}."
        }
        isNchwInput = inputShape[1] == 3 && inputShape[3] != 3
        inputSize = if (isNchwInput) inputShape[2] else inputShape[1]

        val outputShape = interpreter.getOutputTensor(0).shape()
        require(outputShape.size == 3) {
            "Expected 3D YOLO output tensor, got shape ${outputShape.contentToString()}."
        }

        val expectedChannels = 4 + labels.size
        when {
            outputShape[1] == expectedChannels -> {
                numChannels = outputShape[1]
                numAnchors = outputShape[2]
                isTransposedOutput = false
            }
            outputShape[2] == expectedChannels -> {
                numAnchors = outputShape[1]
                numChannels = outputShape[2]
                isTransposedOutput = true
            }
            outputShape[1] < outputShape[2] -> {
                numChannels = outputShape[1]
                numAnchors = outputShape[2]
                isTransposedOutput = false
            }
            else -> {
                numAnchors = outputShape[1]
                numChannels = outputShape[2]
                isTransposedOutput = true
            }
        }

        require(numChannels > 4) {
            "Invalid YOLO output shape ${outputShape.contentToString()} for ${labels.size} labels."
        }

        inputBuffer = ByteBuffer.allocateDirect(FLOAT_BYTE_SIZE * inputSize * inputSize * RGB_CHANNELS)
            .order(ByteOrder.nativeOrder())
        pixelBuffer = IntArray(inputSize * inputSize)

        if (!isTransposedOutput) {
            outputChannelFirst = Array(1) { Array(numChannels) { FloatArray(numAnchors) } }
            outputAnchorFirst = null
        } else {
            outputChannelFirst = null
            outputAnchorFirst = Array(1) { Array(numAnchors) { FloatArray(numChannels) } }
        }

        postProcessor = YoloPostProcessor(labels = labels, inputSize = inputSize)
    }

    /**
     * Updates runtime detection filters (thresholds and ignored classes) without reloading TFLite.
     */
    fun updateFilterConfig(
        confidenceThreshold: Float = filterConfig.confidenceThreshold,
        iouThreshold: Float = filterConfig.iouThreshold,
        ignoredClasses: Set<String> = filterConfig.ignoredClasses,
        classThresholds: Map<String, Float> = filterConfig.classThresholds,
        classAgnosticNms: Boolean = filterConfig.classAgnosticNms
    ) {
        filterConfig = DetectorFilterConfig(
            confidenceThreshold = confidenceThreshold,
            iouThreshold = iouThreshold,
            ignoredClasses = ignoredClasses,
            classThresholds = classThresholds,
            classAgnosticNms = classAgnosticNms
        )
    }

    fun currentFilterConfig(): DetectorFilterConfig = filterConfig

    /**
     * Runs YOLO object detection on the provided [bitmap].
     */
    fun detect(bitmap: Bitmap): List<Detection> = synchronized(inferenceLock) {
        if (isClosed) return emptyList()

        val needsResize = bitmap.width != inputSize || bitmap.height != inputSize
        val preparedBitmap = if (needsResize) {
            Bitmap.createScaledBitmap(bitmap, inputSize, inputSize, true)
        } else {
            bitmap
        }

        try {
            fillInputBuffer(preparedBitmap)

            val activeConfig = filterConfig
            if (!isTransposedOutput) {
                val output = outputChannelFirst!!
                interpreter.run(inputBuffer, output)
                postProcessor.decodeChannelFirst(
                    output = output,
                    numChannels = numChannels,
                    numAnchors = numAnchors,
                    config = activeConfig
                )
            } else {
                val output = outputAnchorFirst!!
                interpreter.run(inputBuffer, output)
                postProcessor.decodeAnchorFirst(
                    output = output,
                    numAnchors = numAnchors,
                    numChannels = numChannels,
                    config = activeConfig
                )
            }
        } finally {
            if (needsResize && preparedBitmap !== bitmap) {
                preparedBitmap.recycle()
            }
        }
    }

    private fun fillInputBuffer(bitmap: Bitmap) {
        inputBuffer.rewind()
        bitmap.getPixels(pixelBuffer, 0, inputSize, 0, 0, inputSize, inputSize)

        val totalPixels = inputSize * inputSize
        if (isNchwInput) {
            for (i in 0 until totalPixels) {
                inputBuffer.putFloat(((pixelBuffer[i] shr 16) and 0xFF) * INV_255)
            }
            for (i in 0 until totalPixels) {
                inputBuffer.putFloat(((pixelBuffer[i] shr 8) and 0xFF) * INV_255)
            }
            for (i in 0 until totalPixels) {
                inputBuffer.putFloat((pixelBuffer[i] and 0xFF) * INV_255)
            }
        } else {
            // Standard [1, 640, 640, 3] NHWC RGB normalized to 0.0f..1.0f
            for (i in 0 until totalPixels) {
                val pixel = pixelBuffer[i]
                inputBuffer.putFloat(((pixel shr 16) and 0xFF) * INV_255)
                inputBuffer.putFloat(((pixel shr 8) and 0xFF) * INV_255)
                inputBuffer.putFloat((pixel and 0xFF) * INV_255)
            }
        }
        inputBuffer.rewind()
    }

    override fun close() = synchronized(inferenceLock) {
        if (isClosed) return
        isClosed = true
        try {
            interpreter.close()
        } catch (_: Exception) {
        }
        try {
            gpuDelegate?.close()
        } catch (_: Exception) {
        }
        gpuDelegate = null
    }

    private fun resolveModelAssetPath(context: Context, requestedPath: String): String {
        val assetList = context.assets.list("")?.toSet().orEmpty()
        if (requestedPath in assetList) return requestedPath

        if (requestedPath == DEFAULT_MODEL_PATH && FALLBACK_FP16_MODEL_PATH in assetList) {
            return FALLBACK_FP16_MODEL_PATH
        }
        if (requestedPath == FALLBACK_FP16_MODEL_PATH && DEFAULT_MODEL_PATH in assetList) {
            return DEFAULT_MODEL_PATH
        }

        // Still allow nested asset paths (e.g. "models/best_float32.tflite")
        return requestedPath
    }

    companion object {
        const val DEFAULT_MODEL_PATH = "best_float32.tflite"
        const val FALLBACK_FP16_MODEL_PATH = "best_float16.tflite"
        const val DEFAULT_LABEL_PATH = "labels.txt"
        const val DEFAULT_NUM_THREADS = 4

        private const val FLOAT_BYTE_SIZE = 4
        private const val RGB_CHANNELS = 3
        private const val INV_255 = 1.0f / 255.0f
    }
}
