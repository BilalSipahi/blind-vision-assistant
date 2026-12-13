package com.example.blindvision

import com.example.blindvision.decision.DirectionZone
import com.example.blindvision.decision.NavigationDecisionEngine
import com.example.blindvision.detector.Detection
import com.example.blindvision.detector.LabelLoader
import com.example.blindvision.detector.NormalizedRect
import com.example.blindvision.distance.CameraHeuristicDistanceProvider
import com.example.blindvision.tts.AccessibleTtsManager
import com.example.blindvision.tts.SpeechEngine
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class NavigationAndTtsTest {

    private class FakeSpeechEngine : SpeechEngine {
        override var isReady: Boolean = true
        override var isSpeaking: Boolean = false
        val spokenPhrases = mutableListOf<String>()

        override fun speakFlush(text: String, utteranceId: String) {
            spokenPhrases.add(text)
            isSpeaking = true
        }

        override fun stop() {
            isSpeaking = false
        }

        override fun shutdown() {
            isReady = false
            isSpeaking = false
        }
    }

    @Test
    fun labelToTurkishMap_coversEveryClassInAssetsLabelsTxt() {
        val labelsFile = File("src/main/assets/labels.txt")
        assertTrue("Expected labels.txt to exist", labelsFile.exists())

        val assetLabels = labelsFile.inputStream().use { LabelLoader.loadFromStream(it) }
        val map = AccessibleTtsManager.DEFAULT_LABEL_TO_TURKISH_MAP

        for (label in assetLabels) {
            assertTrue(
                "Missing Turkish translation for asset label: '$label'",
                map.containsKey(label.lowercase().trim())
            )
            assertTrue(
                "Empty Turkish translation for asset label: '$label'",
                map[label.lowercase().trim()].orEmpty().isNotBlank()
            )
        }
    }

    @Test
    fun decisionEngine_assignsDirectionsAndPrioritizesCriticalFrontObstacle() {
        val engine = NavigationDecisionEngine(
            distanceProvider = CameraHeuristicDistanceProvider()
        )

        assertEquals(DirectionZone.LEFT, engine.calculateDirection(0.20f))
        assertEquals(DirectionZone.CENTER, engine.calculateDirection(0.50f))
        assertEquals(DirectionZone.RIGHT, engine.calculateDirection(0.80f))

        val sidePot = Detection(
            label = "pot",
            classIndex = 17,
            confidence = 0.90f,
            boundingBox = NormalizedRect(left = 0.72f, top = 0.45f, right = 0.92f, bottom = 0.75f)
        )
        val frontPothole = Detection(
            label = "lubang",
            classIndex = 8,
            confidence = 0.78f,
            boundingBox = NormalizedRect(left = 0.36f, top = 0.60f, right = 0.64f, bottom = 0.92f)
        )
        val leftPole = Detection(
            label = "tiang",
            classIndex = 20,
            confidence = 0.85f,
            boundingBox = NormalizedRect(left = 0.05f, top = 0.15f, right = 0.18f, bottom = 0.85f)
        )

        val topDecision = engine.evaluate(listOf(sidePot, frontPothole, leftPole))
        assertNotNull(topDecision)
        assertEquals("lubang", topDecision!!.rawLabel)
        assertEquals(DirectionZone.CENTER, topDecision.direction)
        assertTrue(topDecision.isCritical)
    }

    @Test
    fun ttsManager_enforcesCooldownAndInterruptsOnlyForDifferentHigherPriorityObstacle() {
        var fakeNow = 10_000L
        val fakeSpeech = FakeSpeechEngine()
        val ttsManager = AccessibleTtsManager(
            speechEngine = fakeSpeech,
            cooldownMs = 3500L,
            nowMsProvider = { fakeNow }
        )
        val engine = NavigationDecisionEngine()

        val rightPoleDecision = engine.evaluate(
            listOf(
                Detection(
                    label = "tiang",
                    classIndex = 20,
                    confidence = 0.80f,
                    boundingBox = NormalizedRect(0.75f, 0.30f, 0.88f, 0.70f)
                )
            )
        )!!
        val frontZebraDecision = engine.evaluate(
            listOf(
                Detection(
                    label = "zebra cross",
                    classIndex = 21,
                    confidence = 0.85f,
                    boundingBox = NormalizedRect(0.30f, 0.55f, 0.70f, 0.95f)
                )
            )
        )!!
        val farLeftPotDecision = engine.evaluate(
            listOf(
                Detection(
                    label = "pot",
                    classIndex = 17,
                    confidence = 0.60f,
                    boundingBox = NormalizedRect(0.05f, 0.35f, 0.15f, 0.50f)
                )
            )
        )!!

        // 1. Speaks first obstacle
        assertEquals("Sağda direk", ttsManager.announceDecision(rightPoleDecision))
        assertEquals(listOf("Sağda direk"), fakeSpeech.spokenPhrases)

        // 2. While speaking, lower-priority obstacle must NOT interrupt
        assertNull(ttsManager.announceDecision(farLeftPotDecision))

        // 3. While speaking, different & higher-priority obstacle MUST interrupt with QUEUE_FLUSH
        assertTrue(frontZebraDecision.priorityScore > rightPoleDecision.priorityScore)
        assertEquals("Tam önünde yaya geçidi", ttsManager.announceDecision(frontZebraDecision))
        assertEquals(listOf("Sağda direk", "Tam önünde yaya geçidi"), fakeSpeech.spokenPhrases)

        // 4. Finished speaking, same (class, direction) within 3.5s cooldown -> suppressed
        fakeSpeech.isSpeaking = false
        fakeNow += 2000L
        assertNull(ttsManager.announceDecision(frontZebraDecision))

        // 5. After 3.5s cooldown -> allowed again
        fakeNow += 1600L
        assertEquals("Tam önünde yaya geçidi", ttsManager.announceDecision(frontZebraDecision))
    }

    @Test
    fun ttsManager_speakImmediateSummaryBypassesCooldownAndFormatsSingleSentence() {
        val fakeSpeech = FakeSpeechEngine()
        val ttsManager = AccessibleTtsManager(
            speechEngine = fakeSpeech,
            cooldownMs = 3500L,
            nowMsProvider = { 50_000L }
        )
        val engine = NavigationDecisionEngine()

        val ranked = engine.rankDetections(
            listOf(
                Detection("tangga", 19, 0.85f, NormalizedRect(0.35f, 0.55f, 0.65f, 0.92f)),
                Detection("tiang", 20, 0.80f, NormalizedRect(0.75f, 0.25f, 0.88f, 0.78f)),
                Detection("orang", 11, 0.82f, NormalizedRect(0.08f, 0.30f, 0.24f, 0.75f))
            )
        )

        // Trigger cooldown on the top item first
        ttsManager.announceDecision(ranked.first())
        fakeSpeech.isSpeaking = false

        // Immediate summary MUST bypass cooldown
        val summary = ttsManager.speakImmediateSummary(ranked, maxItems = 3)
        assertEquals("Tam önünde merdiven, sağda direk ve solda insan.", summary)

        // Empty scene summary
        assertEquals(
            "Önünüzde engel görünmüyor.",
            ttsManager.speakImmediateSummary(emptyList())
        )
    }
}
