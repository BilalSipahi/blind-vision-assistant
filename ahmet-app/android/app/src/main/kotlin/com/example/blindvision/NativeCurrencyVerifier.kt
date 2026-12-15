package com.example.blindvision

import android.content.Context
import io.flutter.FlutterInjector
import org.tensorflow.lite.Interpreter
import java.io.FileInputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.MappedByteBuffer
import java.nio.channels.FileChannel
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.sqrt

/**
 * 3 Aşamalı Hibrit Türk Lirası Doğrulayıcı (Stage-2 + Stage-3):
 *
 * - **Stage-1 (`NativeYoloEngine` + `tr_currency_yolo11s_640.tflite`)**: 12 sınıflı birleşik
 *   (6 madeni para + 6 banknot) aday kutuları önerir.
 * - **Stage-2 (YOLO Dışı `MobileNetV3-Large` — `tr_currency_verifier_224.tflite`)**: Her aday
 *   kırpımı `224×224` çözünürlükte 13 sınıfa (`12 TL kupürü + NOT_MONEY`) ayırır; fare, kulaklık
 *   kutusu, masa dokusu, boş cisimler gibi sahte alarmları `NOT_MONEY` kapısıyla anında eler.
 * - **Stage-3 (Fiziksel Bimetalik Halka Polaritesi)**: Madeni paralarda iç disk ile dış halka
 *   sarı-mavi kontrast farkını (`deltaY = innerYellow - outerYellow`) ölçerek `50 kuruş`
 *   (gümüş dış / sarı iç, `dY > +5.5`) ile `1 TL / 5 TL` (sarı dış / gümüş iç, `dY < -5.0`)
 *   ayrımını parlama ve 90° döndürme altında dahi korur.
 */
class NativeCurrencyVerifier(
    context: Context,
    modelAssetPath: String = "assets/models/tr_currency_verifier_224.tflite",
    labelAssetPath: String = "assets/models/labels_tr_currency_verifier.txt"
) {
    private val interpreter: Interpreter
    private val labels: List<String>
    private val labelToIndex: Map<String, Int>
    private val notMoneyIndex: Int
    private val inputSize: Int
    private val isNCHW: Boolean
    private val inputBuffer: ByteBuffer
    private val outputLogits: Array<FloatArray>
    private val inv255 = 1.0f / 255.0f

    init {
        val loader = FlutterInjector.instance().flutterLoader()
        val resolvedModel = loader.getLookupKeyForAsset(modelAssetPath)
        val resolvedLabels = loader.getLookupKeyForAsset(labelAssetPath)

        val modelBuffer = loadMappedModel(context, resolvedModel)
        val options = Interpreter.Options().apply {
            setNumThreads(4)
            setUseXNNPACK(true)
        }
        interpreter = Interpreter(modelBuffer, options)

        labels = context.assets.open(resolvedLabels).bufferedReader().useLines { lines ->
            lines.map { it.trim() }.filter { it.isNotEmpty() }.toList()
        }
        labelToIndex = labels.withIndex().associate { (i, name) -> name.lowercase() to i }
        notMoneyIndex = labelToIndex["not_money"] ?: (labels.size - 1)

        val inShape = interpreter.getInputTensor(0).shape()
        isNCHW = inShape.size == 4 && inShape[1] == 3
        inputSize = if (inShape.size == 4) {
            if (isNCHW) inShape[2] else inShape[1]
        } else {
            224
        }

        val outShape = interpreter.getOutputTensor(0).shape()
        val outClasses = if (outShape.isNotEmpty()) outShape.last() else labels.size
        outputLogits = Array(1) { FloatArray(outClasses) }

        inputBuffer = ByteBuffer.allocateDirect(4 * inputSize * inputSize * 3).apply {
            order(ByteOrder.nativeOrder())
        }
    }

    /**
     * Stage-1 YOLO11s adaylarını Stage-2 MobileNetV3-Large (`NOT_MONEY` kapısı) ve
     * Stage-3 Bimetalik Halka Fizik Kuralı ile doğrular, sahte pozitifleri eler.
     */
    fun verifyDetections(
        detector: NativeYoloEngine,
        rawCandidates: List<Map<String, Any>>
    ): List<Map<String, Any>> {
        if (rawCandidates.isEmpty()) return emptyList()
        val verified = mutableListOf<Map<String, Any>>()

        for (item in rawCandidates.take(10)) {
            val rawLabel = (item["label"] as? String)?.trim()?.lowercase() ?: continue
            val detCid = labelToIndex[rawLabel] ?: continue
            if (detCid >= notMoneyIndex) continue
            val detConf = (item["confidence"] as? Number)?.toFloat() ?: continue
            val left = (item["left"] as? Number)?.toFloat() ?: continue
            val top = (item["top"] as? Number)?.toFloat() ?: continue
            val right = (item["right"] as? Number)?.toFloat() ?: continue
            val bottom = (item["bottom"] as? Number)?.toFloat() ?: continue

            val crop = detector.cropFromLastLetterbox(
                leftNorm = left,
                topNorm = top,
                rightNorm = right,
                bottomNorm = bottom,
                padRatio = 0.08f,
                outSize = inputSize
            ) ?: continue

            val probs = classifyCrop(crop)
            val pBg = probs[notMoneyIndex]
            if (pBg >= 0.42f) {
                continue // Stage-2 Non-YOLO NOT_MONEY kapısı: sahte pozitif reddedildi!
            }

            // Stage-1 + Stage-2 olasılık füzyonu (12 TL kupürü üzerinde)
            var bestCid = detCid
            var bestFused = -1f
            for (c in 0 until notMoneyIndex) {
                val f = probs[c] * 0.55f + (if (c == detCid) detConf * 0.45f else 0f)
                if (f > bestFused) {
                    bestFused = f
                    bestCid = c
                }
            }
            var pBest = probs[bestCid]

            // Koruma 1: Stage-1 yüksek güvenli 1 TL tespitini, parlama altındaki Atatürk ön yüzünde
            // tek kırpım tahminiyle 5 TL'ye çevirme (5 TL ters yüzü veya bağıl çap kuralı onaylar).
            if (detCid == 4 && bestCid == 5 && detConf >= 0.72f && pBest < 0.95f) {
                bestCid = 4
                pBest = probs[4]
                bestFused = probs[4] * 0.55f + detConf * 0.45f
            }

            val bw = right - left
            val bh = bottom - top
            val aspect = bw / max(0.001f, bh)

            // Koruma 2: Banknot sahte alarm kalkanı (yuvarlak madeni para üzerinde banknot halüsinasyonunu engeller)
            if (bestCid >= 6) {
                if (pBg >= 0.25f || (pBest < 0.40f && detConf < 0.75f)) {
                    continue
                }
                var bestCoinProb = 0f
                var bestCoinIdx = 0
                for (c in 0 until 6) {
                    if (probs[c] > bestCoinProb) {
                        bestCoinProb = probs[c]
                        bestCoinIdx = c
                    }
                }
                if (aspect in 0.78f..1.28f && bestCoinProb >= 0.30f) {
                    bestCid = bestCoinIdx
                    pBest = bestCoinProb
                    bestFused = probs[bestCid] * 0.55f + (if (bestCid == detCid) detConf * 0.45f else 0f)
                }
            }

            if (bestFused < 0.44f || (pBest < 0.30f && detConf < 0.68f)) {
                continue
            }

            // Koruma 3: Stage-3 Gelişmiş Bimetalik Halka Polaritesi (uzak çekimde 50 kr vs 5 kr / 10 kr / 25 kr / 1 TL)
            // 50 kr: gümüş dış halka + pirinç iç disk (deltaY >= +4.2) -> tek tip pirinç 5 kr / 10 kr OLAMAZ!
            if (bestCid < 6 && aspect in 0.72f..1.38f) {
                val deltaY = computeBimetallicYellowDelta(crop, inputSize)
                if ((bestCid == 0 || bestCid == 1 || bestCid == 2 || bestCid == 4) &&
                    pBest < 0.85f && deltaY >= 4.2f && probs[3] >= 0.08f
                ) {
                    bestCid = 3 // 50 kuruş (gümüş dış halka, pirinç iç disk)
                    pBest = probs[3]
                } else if (bestCid == 3 && pBest < 0.80f && deltaY <= -5.0f && probs[4] >= 0.12f) {
                    bestCid = 4 // 1 TL (pirinç dış halka, gümüş iç disk)
                    pBest = probs[4]
                }
            }

            val finalConf = max(bestFused, if (bestCid == detCid) detConf else pBest).coerceIn(0f, 0.99f)
            val updated = HashMap(item)
            updated["label"] = labels[bestCid]
            updated["confidence"] = finalConf.toDouble()
            verified.add(updated)
        }

        return verified
    }

    private fun classifyCrop(rgbPixels: IntArray): FloatArray {
        inputBuffer.rewind()
        val total = inputSize * inputSize
        if (!isNCHW) {
            for (i in 0 until total) {
                val p = rgbPixels[i]
                inputBuffer.putFloat(((p shr 16) and 0xFF) * inv255)
                inputBuffer.putFloat(((p shr 8) and 0xFF) * inv255)
                inputBuffer.putFloat((p and 0xFF) * inv255)
            }
        } else {
            for (shift in intArrayOf(16, 8, 0)) {
                for (i in 0 until total) {
                    inputBuffer.putFloat(((rgbPixels[i] shr shift) and 0xFF) * inv255)
                }
            }
        }

        interpreter.run(inputBuffer, outputLogits)
        val logits = outputLogits[0]
        var maxLogit = Float.NEGATIVE_INFINITY
        for (v in logits) {
            if (v > maxLogit) maxLogit = v
        }
        val probs = FloatArray(logits.size)
        var sumExp = 0.0
        for (i in logits.indices) {
            val e = exp((logits[i] - maxLogit).toDouble())
            probs[i] = e.toFloat()
            sumExp += e
        }
        val invSum = if (sumExp > 1e-12) (1.0 / sumExp).toFloat() else 0f
        for (i in probs.indices) {
            probs[i] *= invSum
        }
        return probs
    }

    /**
     * Madeni paranın iç diski (`r <= 0.48R`) ile dış halkası (`0.68R <= r <= 0.90R`)
     * arasındaki sarılık farkını (`(R+G)/2 - B`) hesaplar.
     * - Pozitif (`> +5.5`): Gümüş dış / sarı iç -> `50 kuruş`
     * - Negatif (`< -5.0`): Sarı dış / gümüş iç -> `1 TL` veya `5 TL`
     */
    private fun computeBimetallicYellowDelta(rgbPixels: IntArray, size: Int): Float {
        // Kırpımda %8 dolgu olduğu için para yarıçapı yaklaşık size * 0.43 civarındadır
        val half = (size - 1) * 0.5f
        val coinRadius = size * 0.43f
        var innerSum = 0.0
        var innerCount = 0
        var outerSum = 0.0
        var outerCount = 0

        val step = max(1, size / 48)
        var y = 0
        while (y < size) {
            val dy = (y - half) / coinRadius
            val rowOff = y * size
            var x = 0
            while (x < size) {
                val dx = (x - half) / coinRadius
                val r = sqrt(dx * dx + dy * dy)
                if (r <= 0.48f || (r in 0.68f..0.90f)) {
                    val p = rgbPixels[rowOff + x]
                    val red = (p shr 16) and 0xFF
                    val grn = (p shr 8) and 0xFF
                    val blu = p and 0xFF
                    val yellow = 0.5 * (red + grn) - blu
                    if (r <= 0.48f) {
                        innerSum += yellow
                        innerCount++
                    } else {
                        outerSum += yellow
                        outerCount++
                    }
                }
                x += step
            }
            y += step
        }

        if (innerCount < 10 || outerCount < 10) return 0f
        return ((innerSum / innerCount) - (outerSum / outerCount)).toFloat()
    }

    private fun loadMappedModel(context: Context, assetPath: String): MappedByteBuffer {
        val afd = context.assets.openFd(assetPath)
        FileInputStream(afd.fileDescriptor).use { fis ->
            val channel = fis.channel
            return channel.map(FileChannel.MapMode.READ_ONLY, afd.startOffset, afd.declaredLength)
        }
    }

    fun close() {
        try {
            interpreter.close()
        } catch (_: Exception) {
        }
    }
}
