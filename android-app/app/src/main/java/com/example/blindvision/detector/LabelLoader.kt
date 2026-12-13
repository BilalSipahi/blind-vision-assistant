package com.example.blindvision.detector

import android.content.Context
import java.io.BufferedReader
import java.io.InputStream
import java.io.InputStreamReader

/**
 * Loads class labels dynamically at runtime from assets or any [InputStream]
 * so class counts are never hardcoded in application logic.
 */
object LabelLoader {

    fun loadFromAssets(context: Context, assetPath: String = "labels.txt"): List<String> {
        return context.assets.open(assetPath).use { inputStream ->
            loadFromStream(inputStream)
        }
    }

    fun loadFromStream(inputStream: InputStream): List<String> {
        val labels = BufferedReader(InputStreamReader(inputStream, Charsets.UTF_8)).useLines { lines ->
            lines
                .map { it.trim() }
                .filter { it.isNotEmpty() }
                .toList()
        }
        require(labels.isNotEmpty()) { "Label file is empty; at least one class label is required." }
        return labels
    }
}
