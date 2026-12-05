# BlindVision — Bağımsız YOLOv8n Mobil Yapay Zeka Paketi (`ahmet-ai-model`)

Bu klasör, BlindVision ekibindeki tüm geliştiricilerin (Flutter, Android Native Kotlin veya Python) mobil uygulamayı indirmek zorunda kalmadan **doğrudan çekip kendi projelerine takabilmesi** için hazırlanmış bağımsız YOLOv8n TFLite yapay zeka paketidir.

## Paket İçeriği

| Dosya | Açıklama |
| :--- | :--- |
| `yolov8n.tflite` | Ultralytics YOLOv8n (`v8.4.227`), COCO 80 sınıf, 640×640, mobil TFLite / LiteRT uyumlu (12.84 MB) |
| `labels_tr.txt` | 0–79 arası sınıf indeksleriyle birebir eşleşen Türkçe etiket listesi |
| `labels_en.txt` | Modelin `metadata.json` içinden çıkarılmış orijinal İngilizce COCO etiket listesi |
| `metadata.json` | Ultralytics dışa aktarım meta verileri (`imgsz`, `stride`, `names`, tarih) |

## Model Teknik Özellikleri

- **Görev:** Nesne Tespiti (`detect`)
- **Giriş Tensörü:** `[1, 640, 640, 3]` (veya `[1, 3, 640, 640]`), `float32`, piksel değerleri `[0.0, 1.0]` aralığında normalize edilmiş RGB
- **Çıkış Tensörü:** `[1, 84, 8400]` (4 koordinat: `cx, cy, w, h` + 80 sınıf olasılığı)
- **Önerilen Eşikler:** `confThreshold = 0.25`, `iouThreshold = 0.45` (NMS)
- **SHA-256 (`yolov8n.tflite`):** `84F7B31EDDB6132D4D9C9F8FE04A29247ECFC0D6AED6FF7123FC6092AAD0FB28`

## Ekip Arkadaşları İçin Hızlı Kullanım

### 1. Bu Yapay Zeka Paketini Ayrı Çekmek
```bash
git fetch origin ahmet/yolo-ai-model
git checkout origin/ahmet/yolo-ai-model -- ahmet-ai-model
```

### 2. Android (Kotlin / AGP 9 + Google LiteRT)
`build.gradle.kts` içine AGP 9 uyumlu LiteRT ekleyin ve `.tflite` sıkıştırmasını kapatın:
```kotlin
androidResources {
    noCompress += "tflite"
}

dependencies {
    implementation("com.google.ai.edge.litert:litert:1.0.1")
    implementation("com.google.ai.edge.litert:litert-gpu:1.0.1")
    implementation("com.google.ai.edge.litert:litert-gpu-api:1.0.1")
}
```
Ardından `yolov8n.tflite` ve `labels_tr.txt` dosyalarını `app/src/main/assets/` dizinine kopyalayın.

### 3. Flutter Uygulaması (`ahmet-app` Branch'i)
Tam entegreli Flutter + 3B Mekansal Ses + OCR + Harita uygulaması ayrı branch'te tutulur:
- Branch: **`ahmet/blindvision-app`** → Klasör: **`ahmet-app/`**

### 4. Python (Hızlı Doğrulama)
```python
from ultralytics import YOLO
model = YOLO("ahmet-ai-model/yolov8n.tflite", task="detect")
results = model.predict("test.jpg", imgsz=640, conf=0.25)
```
