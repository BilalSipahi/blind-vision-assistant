package com.tlparasayar.app.domain

import android.content.Context
import java.io.BufferedReader
import java.io.InputStreamReader
import java.util.Locale
import kotlin.math.roundToLong

/**
 * Reads banknote class labels from assets/labels.txt and maps normalized
 * Turkish Lira strings to exact Double values.
 */
class DenominationMapper(context: Context) {

    val labels: List<String>

    init {
        labels = loadLabels(context)
    }

    private fun loadLabels(context: Context): List<String> {
        return try {
            context.assets.open(LABELS_ASSET_PATH).use { inputStream ->
                BufferedReader(InputStreamReader(inputStream)).use { reader ->
                    reader.lineSequence()
                        .map { it.trim() }
                        .filter { it.isNotEmpty() }
                        .toList()
                }
            }.ifEmpty { DEFAULT_LABELS }
        } catch (_: Exception) {
            DEFAULT_LABELS
        }
    }

    fun labelForIndex(classIndex: Int): String {
        return labels.getOrElse(classIndex) { "Bilinmeyen" }
    }

    fun amountForIndex(classIndex: Int): Double {
        val rawLabel = labels.getOrNull(classIndex) ?: return 0.0
        return amountForLabel(rawLabel)
    }

    fun amountForLabel(rawLabel: String): Double {
        val normalized = rawLabel.trim().lowercase(Locale.ROOT)
        return DENOMINATION_MAP[normalized] ?: 0.0
    }

    fun shortLabelForAmount(amount: Double): String {
        val intAmount = amount.roundToLong()
        return "$intAmount ₺"
    }

    fun formatSpokenTotal(amount: Double): String {
        val intAmount = amount.roundToLong()
        return "Toplam $intAmount lira"
    }

    companion object {
        private const val LABELS_ASSET_PATH = "labels.txt"

        private val DEFAULT_LABELS = listOf(
            "10 TL",
            "100 TL",
            "20 TL",
            "5 TL",
            "50 TL",
            "200 TL"
        )

        private val DENOMINATION_MAP: Map<String, Double> = mapOf(
            "5 tl" to 5.0,
            "10 tl" to 10.0,
            "20 tl" to 20.0,
            "50 tl" to 50.0,
            "100 tl" to 100.0,
            "200 tl" to 200.0
        )
    }
}
