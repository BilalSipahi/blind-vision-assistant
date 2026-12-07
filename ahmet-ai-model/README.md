# BlindVision — Bağımsız Çift Yapay Zeka Paketi (`ahmet-ai-model`)

Bu klasör, BlindVision ekibindeki tüm geliştiricilerin (Flutter, Android Native Kotlin veya Python) mobil uygulamayı indirmek zorunda kalmadan **doğrudan çekip kendi projelerine takabilmesi** için hazırlanmış bağımsız TFLite yapay zeka paketidir.

## Paket İçeriği

| Dosya | Açıklama |
| :--- | :--- |
| **`yolov8n_oiv7_416.tflite`** *(Önerilen v2)* | Ultralytics YOLOv8n-OIV7, **601 Open Images V7 sınıfı** (`Stairs`, `Door`, `Table`, `Desk`, `Countertop`, `Stool`, `Shelf`, `Cabinetry`, `Window`, `Street light`, `Waste container` vb.), `416×416` FP16 TFLite (**6.76 MB**) |
| `labels_oiv7.txt` | `yolov8n_oiv7_416.tflite` için 0–600 arası birebir sıralı 601 İngilizce sınıf etiketi |
| `oiv7_meta.json` | 601 sınıflı OIV7 dışa aktarım meta verileri ve doğrulanan kritik görme engelli sınıfları |
| `training/download_midas.py` | 63 MB boyutundaki **Intel ISL MiDaS v2.1 Small (`256×256`)** monoküler derinlik modelini tek komutla indirir |
| `training/train_blindvision_rtx3050ti.py` | RTX 3050 Ti (4 GB VRAM) için yerel merdiven/masa/kapı fine-tuning + Windows-uyumlu ONNX→TFLite FP16 dışa aktarım betiği |
| `training/export_oiv7_416.py` | YOLOv8n-OIV7 modelini yeniden `416×416` FP16 TFLite'a dönüştürme ve görsel doğrulama betiği |
| `training/blindvision_dataset.yaml` | 25 kritik görme engelli sınıfı için özel ince ayar veri seti şablonu |
| `yolov8n.tflite` *(v1 Geriye Dönük)* | Ultralytics YOLOv8n (`v8.4.227`), COCO 80 sınıf, `640×640` TFLite (12.84 MB) |
| `labels_tr.txt` / `labels_en.txt` / `metadata.json` | v1 COCO-80 modeli için Türkçe/İngilizce etiketler ve meta veriler |

## Model Teknik Özellikleri

### v2 — `yolov8n_oiv7_416.tflite` (Önerilen)
- **Görev:** Nesne Tespiti (`detect`, 601 sınıf — merdiven, kapı, masa, raf dahil)
- **Giriş Tensörü:** `[1, 416, 416, 3]` `float32`, `[0.0, 1.0]` normalize RGB (Letterbox 114/255 gri dolgu)
- **Çıkış Tensörü:** `[1, 605, 3549]` (4 koordinat `cx, cy, w, h` + 601 sınıf olasılığı)
- **Önerilen Eşikler:** `confThreshold = 0.22`, `iouThreshold = 0.45` (NMS)
- **SHA-256:** `E031501586E47A525F723A06173AF07993BF824A39A9E334B71A4BAB7BC1373A`

### v2 Derinlik — `midas_v21_small_256.tflite` (Tek Komutla İndirilir)
- **İndirme:** `python ahmet-ai-model/training/download_midas.py`
- **Giriş / Çıkış:** `[1, 256, 256, 3]` ImageNet-normalize RGB → `[1, 256, 256, 1]` göreli ters-derinlik haritası (sınıf-bağımsız yakın engel tespiti)

### v1 — `yolov8n.tflite` (COCO 80)
- **Giriş / Çıkış:** `[1, 640, 640, 3]` → `[1, 84, 8400]`
- **SHA-256:** `84F7B31EDDB6132D4D9C9F8FE04A29247ECFC0D6AED6FF7123FC6092AAD0FB28`

## Ekip Arkadaşları İçin Hızlı Kullanım

### 1. Bu Yapay Zeka Paketini Ayrı Çekmek
```bash
git fetch origin ahmet/yolo-ai-model
git checkout origin/ahmet/yolo-ai-model -- ahmet-ai-model
python ahmet-ai-model/training/download_midas.py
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
Ardından `yolov8n_oiv7_416.tflite`, `labels_oiv7.txt` ve (isteğe bağlı) `midas_v21_small_256.tflite` dosyalarını `app/src/main/assets/` dizinine kopyalayın.

### 3. Flutter Uygulaması (`ahmet/blindvision-app` Branch'i)
Tam entegreli Flutter + Çift Yapay Zeka (OIV7 + MiDaS) + 3B Mekansal Ses + OCR + Harita uygulaması ayrı branch'te tutulur:
- Branch: **`ahmet/blindvision-app`** → Klasör: **`ahmet-app/`**

### 4. Python (Hızlı Doğrulama)
```python
from ultralytics import YOLO
model = YOLO("ahmet-ai-model/yolov8n_oiv7_416.tflite", task="detect")
results = model.predict("test.jpg", imgsz=416, conf=0.22)
```
