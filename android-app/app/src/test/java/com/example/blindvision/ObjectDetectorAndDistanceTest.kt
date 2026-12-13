package com.example.blindvision

import com.example.blindvision.detector.Detection
import com.example.blindvision.detector.DetectorFilterConfig
import com.example.blindvision.detector.LabelLoader
import com.example.blindvision.detector.NormalizedRect
import com.example.blindvision.detector.YoloPostProcessor
import com.example.blindvision.distance.CameraHeuristicDistanceProvider
import com.example.blindvision.distance.DistanceSource
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.File

class ObjectDetectorAndDistanceTest {

    private val sampleLabels = listOf(
        "belokan kanan",
        "belokan kiri",
        "genangan air",
        "gerobak",
        "hambatan",
        "jalan rusak",
        "kotak sampah",
        "kursi",
        "lubang",
        "mobil",
        "motor",
        "orang",
        "pagar",
        "palang gerbang",
        "penghalang jalan",
        "pintu",
        "pohon",
        "pot",
        "selokan",
        "tangga",
        "tiang",
        "zebra cross"
    )

    @Test
    fun labelLoader_readsAssetsLabelsDynamicallyWithoutHardcoding() {
        val assetsFile = File("src/main/assets/labels.txt")
        assertTrue("Expected labels.txt in app/src/main/assets", assetsFile.exists())

        val loaded = assetsFile.inputStream().use { LabelLoader.loadFromStream(it) }
        assertEquals(22, loaded.size)
        assertEquals("belokan kanan", loaded.first())
        assertEquals("zebra cross", loaded.last())
    }

    @Test
    fun labelLoader_trimsAndSkipsBlankLines() {
        val raw = "\n  orang \r\n\n  tangga  \n   \n"
        val loaded = LabelLoader.loadFromStream(ByteArrayInputStream(raw.toByteArray()))
        assertEquals(listOf("orang", "tangga"), loaded)
    }

    @Test
    fun yoloPostProcessor_decodes26x8400AndAppliesThresholdIgnoreAndNms() {
        val numClasses = sampleLabels.size // 22
        val numChannels = 4 + numClasses   // 26
        val numAnchors = 8400
        val output = Array(1) { Array(numChannels) { FloatArray(numAnchors) } }

        val orangIdx = sampleLabels.indexOf("orang")
        val lubangIdx = sampleLabels.indexOf("lubang")
        val pohonIdx = sampleLabels.indexOf("pohon")

        // Anchor 0: "orang" high confidence (0.82), pixel-scale box centered at (320, 320), 160x320
        output[0][0][0] = 320f
        output[0][1][0] = 320f
        output[0][2][0] = 160f
        output[0][3][0] = 320f
        output[0][4 + orangIdx][0] = 0.82f

        // Anchor 1: overlapping "orang" lower confidence (0.65) -> suppressed by NMS (IoU > 0.45)
        output[0][0][1] = 324f
        output[0][1][1] = 322f
        output[0][2][1] = 158f
        output[0][3][1] = 316f
        output[0][4 + orangIdx][1] = 0.65f

        // Anchor 2: "pohon" (0.75) -> ignored via ignoredClasses
        output[0][0][2] = 100f
        output[0][1][2] = 120f
        output[0][2][2] = 80f
        output[0][3][2] = 180f
        output[0][4 + pohonIdx][2] = 0.75f

        // Anchor 3: "lubang" (0.50) -> below class-specific threshold 0.60
        output[0][0][3] = 500f
        output[0][1][3] = 500f
        output[0][2][3] = 90f
        output[0][3][3] = 70f
        output[0][4 + lubangIdx][3] = 0.50f

        // Anchor 4: "lubang" (0.68) -> passes class-specific threshold 0.60
        output[0][0][4] = 520f
        output[0][1][4] = 520f
        output[0][2][4] = 90f
        output[0][3][4] = 70f
        output[0][4 + lubangIdx][4] = 0.68f

        val processor = YoloPostProcessor(labels = sampleLabels, inputSize = 640)
        val config = DetectorFilterConfig(
            confidenceThreshold = 0.45f,
            iouThreshold = 0.45f,
            ignoredClasses = setOf("Pohon"), // Case-insensitive check
            classThresholds = mapOf("lubang" to 0.60f)
        )

        val detections = processor.decodeChannelFirst(
            output = output,
            numChannels = numChannels,
            numAnchors = numAnchors,
            config = config
        )

        assertEquals(2, detections.size)
        assertEquals("orang", detections[0].label)
        assertEquals(0.82f, detections[0].confidence, 0.001f)
        assertEquals(0.5f, detections[0].normalizedCenterX, 0.01f)

        assertEquals("lubang", detections[1].label)
        assertEquals(0.68f, detections[1].confidence, 0.001f)
    }

    @Test
    fun cameraHeuristicDistanceProvider_estimatesCloserDistanceForLargerBox() {
        val provider = CameraHeuristicDistanceProvider()
        assertEquals(DistanceSource.CAMERA_HEURISTIC, provider.source)
        assertTrue(provider.isSensorConnected())

        val nearPerson = Detection(
            label = "orang",
            classIndex = 11,
            confidence = 0.90f,
            boundingBox = NormalizedRect(left = 0.30f, top = 0.10f, right = 0.70f, bottom = 0.90f)
        )
        val farPerson = Detection(
            label = "orang",
            classIndex = 11,
            confidence = 0.85f,
            boundingBox = NormalizedRect(left = 0.45f, top = 0.40f, right = 0.55f, bottom = 0.65f)
        )
        val unknownClass = Detection(
            label = "custom_obstacle",
            classIndex = 99,
            confidence = 0.70f,
            boundingBox = NormalizedRect(left = 0.30f, top = 0.30f, right = 0.70f, bottom = 0.70f)
        )

        val nearEstimate = provider.estimateDistance(nearPerson)
        val farEstimate = provider.estimateDistance(farPerson)
        val fallbackEstimate = provider.estimateDistance(unknownClass)

        assertNotNull(nearEstimate)
        assertNotNull(farEstimate)
        assertNotNull(fallbackEstimate)
        assertTrue(nearEstimate!!.distanceMeters < farEstimate!!.distanceMeters)
        assertTrue(nearEstimate.isReliable)
        assertTrue(!fallbackEstimate!!.isReliable)
    }
}
