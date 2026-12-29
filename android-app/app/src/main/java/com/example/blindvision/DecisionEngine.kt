package com.example.blindvision

import android.os.SystemClock
import java.util.Locale

data class DetectionResult(
    val label: String,
    val confidence: Float,
    val normalizedCenterX: Float,
    val normalizedCenterY: Float,
    val boxAreaRatio: Float
)

class DecisionEngine {
    private val lastSpokenMap = HashMap<String, Long>()
    private val cooldownMs = 3500L
    private var lastSpokenAnnouncement: String? = null

    // Anlamlı ve geçerli nesne isimleri sözlüğü (BV40 40 sınıf + İngilizce/Türkçe karşılıklar)
    private val validMeaningfulObjects = mapOf(
        // BV40 40 Sınıf (Tam Kapsama)
        "merdiven" to "merdiven", "stairs" to "merdiven",
        "kapi" to "kapı", "kapı" to "kapı", "door" to "kapı",
        "pencere" to "pencere", "window" to "pencere",
        "masa" to "masa", "dining table" to "masa", "yemek masasi" to "masa",
        "sandalye" to "sandalye", "chair" to "sandalye",
        "koltuk" to "koltuk", "couch" to "koltuk", "sofa" to "koltuk",
        "raf" to "raf", "shelf" to "raf",
        "dolap" to "dolap",
        "yatak" to "yatak", "bed" to "yatak",
        "korkuluk" to "korkuluk", "fence" to "korkuluk",
        "direk" to "direk",
        "trafik_isigi" to "trafik ışığı", "trafik isigi" to "trafik ışığı", "traffic light" to "trafik ışığı",
        "dur_tabelasi" to "dur tabelası", "dur tabelasi" to "dur tabelası", "stop sign" to "dur tabelası",
        "cop_kutusu" to "çöp kutusu", "çöp kutusu" to "çöp kutusu",
        "insan" to "insan", "person" to "insan",
        "araba" to "araba", "car" to "araba",
        "otobus" to "otobüs", "otobüs" to "otobüs", "bus" to "otobüs",
        "kamyon" to "kamyon", "truck" to "kamyon",
        "bisiklet" to "bisiklet", "bicycle" to "bisiklet",
        "motosiklet" to "motosiklet", "motorcycle" to "motosiklet",
        "kopek" to "köpek", "köpek" to "köpek", "dog" to "köpek",
        "kedi" to "kedi", "cat" to "kedi",
        "canta" to "çanta", "çanta" to "çanta", "backpack" to "sırt çantası", "sirt cantasi" to "sırt çantası",
        "kutu" to "kutu", "box" to "kutu",
        "sise" to "şişe", "şişe" to "şişe", "bottle" to "şişe",
        "bardak" to "bardak", "cup" to "bardak",
        "ekran_cihaz" to "ekran", "tv" to "televizyon", "televizyon" to "televizyon", "laptop" to "bilgisayar", "dizustu bilgisayar" to "bilgisayar", "bilgisayar" to "bilgisayar",
        "bitki_agac" to "ağaç", "potted plant" to "saksı bitkisi", "saksi bitkisi" to "saksı bitkisi",
        "yaya_kirmizi" to "kırmızı yaya ışığı",
        "yaya_yesil" to "yeşil yaya ışığı",
        "cukur" to "çukur", "çukur" to "çukur",
        "su_birikintisi" to "su birikintisi",
        "bozuk_yol" to "bozuk yol",
        "su_kanali" to "su kanalı",
        "yaya_gecidi" to "yaya geçidi",
        "bariyer" to "bariyer",
        "yol_engeli" to "yol engeli",
        "el_arabasi" to "el arabası",
        "engel" to "engel",
        "yon_donus" to "yol dönüşü",
        // Ek COCO / Genel Etiketler
        "bench" to "bank", "bank" to "bank",
        "cell phone" to "telefon", "cep telefonu" to "telefon", "telefon" to "telefon",
        "suitcase" to "bavul", "bavul" to "bavul",
        "umbrella" to "şemsiye", "semsiye" to "şemsiye",
        "book" to "kitap", "kitap" to "kitap",
        "keyboard" to "klavye", "klavye" to "klavye",
        "mouse" to "fare", "fare" to "fare",
        "clock" to "saat", "saat" to "saat",
        "vase" to "vazo", "vazo" to "vazo",
        "scissors" to "makas", "makas" to "makas",
        "teddy bear" to "oyuncak ayı", "oyuncak ayi" to "oyuncak ayı"
    )

    fun getDisplayLabel(rawLabel: String): String? {
        val key = rawLabel.lowercase().trim()
        return validMeaningfulObjects[key]
    }

    fun calculateDirection(normX: Float): String {
        return when {
            normX < 0.33f -> "Solunda"
            normX > 0.66f -> "Sağında"
            else -> "Önünde"
        }
    }

    /**
     * Kadrajdaki tespitleri değerlendirir:
     * 1. Şartlama: Yalnızca anlamlı nesne sözlüğünde olan nesneler kabul edilir.
     * 2. En Fazla Yer Kaplayan Cisim: Kamerada bounding box alanı (boxAreaRatio) EN BÜYÜK olan tek nesne seçilir.
     * 3. Cooldown: Aynı nesne 3.5 sn geçmeden tekrar anons edilmez.
     */
    fun evaluateDetections(detections: List<DetectionResult>, tofDistanceCm: Int): String? {
        if (detections.isEmpty()) return null

        // 1. Şartlama: Sadece anlamlı bir Türkçe nesne adına karşılık gelen nesneleri al
        val validDetections = detections.mapNotNull { detection ->
            val turkishLabel = getDisplayLabel(detection.label)
            if (turkishLabel != null) {
                Pair(detection, turkishLabel)
            } else {
                null
            }
        }

        // Anlamlı bir kelime/nesne yoksa KESİNLİKLE SESLENDİRME YAPMA
        if (validDetections.isEmpty()) return null

        // 2. Kamerada EN FAZLA YER KAPLAYAN (boxAreaRatio en büyük olan) cismi seç
        val (largestObject, displayLabel) = validDetections.maxByOrNull { it.first.boxAreaRatio } ?: return null

        val now = SystemClock.elapsedRealtime()

        // 3. Cooldown Kontrolü (3.5 saniye)
        val lastSpokenTime = lastSpokenMap[displayLabel] ?: 0L
        if (now - lastSpokenTime < cooldownMs) {
            return null
        }

        val direction = calculateDirection(largestObject.normalizedCenterX)

        val estimatedCm = if (largestObject.normalizedCenterX in 0.33f..0.66f && tofDistanceCm in 10..350) {
            tofDistanceCm
        } else {
            estimateDistanceFromBox(largestObject.boxAreaRatio)
        }

        if (estimatedCm > 300 || estimatedCm <= 0) return null

        val meters = estimatedCm / 100.0f
        val announcement = String.format(Locale.getDefault(), "%s, %.1f metrede %s", direction, meters, displayLabel)

        // Gereksiz tekrarları önleme
        if (announcement == lastSpokenAnnouncement && (now - lastSpokenTime < cooldownMs * 2)) {
            return null
        }

        lastSpokenMap[displayLabel] = now
        lastSpokenAnnouncement = announcement

        return announcement
    }

    private fun estimateDistanceFromBox(areaRatio: Float): Int {
        return when {
            areaRatio > 0.35f -> 50
            areaRatio > 0.15f -> 80
            areaRatio > 0.05f -> 120
            areaRatio > 0.015f -> 180
            else -> 250
        }
    }
}
