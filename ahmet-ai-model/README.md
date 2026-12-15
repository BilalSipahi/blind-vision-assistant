# BlindVision — Bağımsız Çift Yapay Zeka Paketi (`ahmet-ai-model`)

Bu klasör, BlindVision ekibindeki tüm geliştiricilerin (Flutter, Android Native Kotlin veya Python) mobil uygulamayı indirmek zorunda kalmadan **doğrudan çekip kendi projelerine takabilmesi** için hazırlanmış bağımsız TFLite yapay zeka paketidir.

## Paket İçeriği

| Dosya | Açıklama |
| :--- | :--- |
| **`yolo11s_bv40_416.tflite`** *(Önerilen v4 — Bilal YOLO Absorbe)* | **RTX 3050 Ti Bilal Öğretmen Damıtmalı Birleşik YOLO11s-BV40**, **40 odaklı Türkçe görme engelli sınıfı** (30 BV30 sınıfı + `origin/bilal:best_float32.tflite` modelinden absorbe edilen **`çukur`, `su birikintisi`, `bozuk yol`, `su kanalı`, `yaya geçidi`, `bariyer`, `yol engeli`, `el arabası`, `engel`, `yol dönüşü`**), `416×416` FP16 TFLite (**18.12 MB**) |
| **`tr_currency_yolo11s_640.tflite`** *(TL Para Stage-1 v3 — Uzaklıktan Bağımsız)* | **Birleşik 12-Sınıflı Türk Lirası YOLO11s v3 (`640×640` FP16 TFLite, 18.12 MB)**: 6 madeni para (`5kr..5TL`) + 6 banknot (`5..200 TL`) — ölçekten bağımsız 15–85 cm uzak-yakın eğitim (uzaktaki `50 kr` → `10 kr` sapması giderildi) + `labels_tr_currency.txt` |
| **`tr_currency_verifier_224.tflite`** *(TL Para Stage-2 v3 — YOLO Dışı)* | **YOLO Dışı `MobileNetV3-Large v3` Doğrulayıcı (`224×224` FP16 TFLite, 8.09 MB)**: 13 sınıf (`12 TL kupürü + NOT_MONEY`) — düşük çözünürlüklü uzak çekim bulanıklığı + `NOT_MONEY` %100.0 doğrulama reddi (`ozgurshn/test` **180/180 %100.0**, 107 rastgele negatif **%0.93 FP**) + `labels_tr_currency_verifier.txt` |
| `labels_bv40.txt` / `bv40_meta.json` | `yolo11s_bv40_416.tflite` için 0–39 arası birebir sıralı 40 Türkçe sınıf etiketi, Bilal öğretmen damıtma raporu ve kalibre sınıf eşikleri (`per_class_thresholds`) |
| `training/build_and_train_bv40_absorb_bilal.py` / `training/train_currency_v3_distance_proof.py` | Bilal'in 22 sınıflı GitHub YOLO modelini (`best_float32.tflite`) `BV40`'a absorbe eden ve uzaklıktan bağımsız Madeni Para v3 eğiten uçtan uca betikler |
| `training/BlindVision_Currency_MultiArch_Colab.ipynb` | Google Colab (T4/A100) çok mimarili eğitim defteri (`YOLO11s/m` + `YOLOv8s` + `RT-DETR-L` + `MobileNetV3-Large` / `EfficientNetV2-B0` / `ConvNeXt-Atto`) |
| `training/build_currency_v2_dataset.py` | Çok kaynaklı Türk Lirası + LED parlaması + video sekansı + zor negatif veri seti üreticisi |
| `training/train_stage1_detectors.py` / `train_stage2_multiarch.py` / `round2_hardneg_mine_and_finetune.py` / `export_and_verify_currency_v2.py` | 5 farklı derin öğrenme mimarisini (`YOLO11s`, `YOLOv8s`, `MobileNetV3-Large`, `EfficientNetV2-B0`, `ConvNeXt-Atto`) RTX 3050 Ti'da eğiten, Tur 2 madencilik yapan ve FP16 TFLite'a aktaran uçtan uca betikler |
| `labels_bv30.txt` | `yolo11s_bv30_416.tflite` için 0–29 arası birebir sıralı 30 Türkçe sınıf etiketi |
| `bv30_meta.json` | Eğitim/doğrulama metrikleri, 986 rastgele internet fotoğrafı Çift Öğretmen madencilik raporu ve **sınıf bazlı kalibre güven eşikleri (`per_class_thresholds`)** |
| `training/build_blindvision30_v2_dataset.py` | COCO 2017 + Open Images V6 `train` (temiz `Stairs`, `Ladder` hariç) + zor negatif odalar + Türkiye/Avrupa 2-lensli kırmızı/yeşil yaya ışığı veri seti oluşturucu |
| `training/train_yolo11s_bv30_v2.py` | RTX 3050 Ti (4 GB VRAM) için Tur 1 `YOLO11s` (`416×416`, 40 epoch, renk-korumalı çoğaltma) eğitim betiği |
| `training/random_internet_self_train.py` | 1.000+ rastgele internet fotoğrafında `YOLOv8x-OIV7` + `YOLO11x` Çift Dev Öğretmen zor-negatif/pozitif madenciliği, Tur 2 ince ayarı, eşik kalibrasyonu ve FP16 TFLite aktarım hattı |
| `yolov8n_oiv7_416.tflite` *(v2 Geriye Dönük)* | Ultralytics YOLOv8n-OIV7, 601 Open Images V7 sınıfı, `416×416` FP16 TFLite (6.76 MB) |
| `labels_oiv7.txt` / `oiv7_meta.json` | v2 OIV7-601 modeli için etiketler ve meta veriler |
| `training/download_midas.py` | 63 MB boyutundaki **Intel ISL MiDaS v2.1 Small (`256×256`)** monoküler derinlik modelini tek komutla indirir |
| `training/train_blindvision_rtx3050ti.py` | Eski v1/v2 fine-tuning şablon betiği |
| `training/export_oiv7_416.py` | v2 OIV7-601 dışa aktarım betiği |
| `training/blindvision_dataset.yaml` | Eski v1/v2 veri seti şablonu |
| `yolov8n.tflite` *(v1 Geriye Dönük)* | Ultralytics YOLOv8n (`v8.4.227`), COCO 80 sınıf, `640×640` TFLite (12.84 MB) |
| `labels_tr.txt` / `labels_en.txt` / `metadata.json` | v1 COCO-80 modeli için Türkçe/İngilizce etiketler ve meta veriler |

## Model Teknik Özellikleri

### v4 — `yolo11s_bv40_416.tflite` (Önerilen — Bilal GitHub YOLO Absorbe Edilmiş Güncel Model)
- **Görev:** Birleşik İç + Dış Mekan Engel Tespiti (**40 sınıf** = 30 BV30 sınıfı + Bilal'in `origin/bilal:best_float32.tflite` modelinden damıtılan 10 yeni dış mekan tehlikesi: `cukur`, `su_birikintisi`, `bozuk_yol`, `su_kanali`, `yaya_gecidi`, `bariyer`, `yol_engeli`, `el_arabasi`, `engel`, `yon_donus`)
- **Giriş / Çıkış Tensörü:** `[1, 416, 416, 3]` `float32` RGB `[0..1]` → `[1, 44, 3549]`
- **Önerilen Eşikler:** `bv40_meta.json` içindeki `per_class_thresholds` (`merdiven: 0.52`, `cukur/su_kanali/bozuk_yol/yaya_gecidi: 0.36`, `yaya_kirmizi/yaya_yesil: 0.40`)
- **Doğrulanan Metrikler:** `Precision: %54.5`, gerçek ahşap merdiven `%74.3`, 107 kör iç mekan testinde yanlış merdiven **`1/107 (%0.93)`**, yanlış iç mekan dış-tehlike **`1/107 (%0.93)`**
- **SHA-256:** `9B69500E9982905D2BEEDB5E05E21C9871B1E11613C002F0A3940D9FD637DA4F`

### TL Para Tanıma v3 (Uzaklıktan Bağımsız 3 Aşamalı Çok Mimarili Hibrit Motor) — `tr_currency_yolo11s_640.tflite` + `tr_currency_verifier_224.tflite`
- **Stage-1 Birleşik Tespit (`tr_currency_yolo11s_640.tflite` — 18.12 MB, `YOLO11s v3`):**
  - Giriş / Çıkış: `[1, 640, 640, 3]` → `[1, 16, 8400]` (12 sınıf: `coin_5..coin_500`, `banknote_5..banknote_200`)
  - Ölçekten bağımsız eğitim ile 15 cm–65 cm mesafe merdiveninde gerçek `50 kuruş` **sıfır `10 kuruş` sapması**
  - **SHA-256:** `DAFE6AAB9443AE28D5DA669C2EBE1C4216D793539EC9553A2369FF4807A4F784`
- **Stage-2 YOLO Dışı Doğrulayıcı (`tr_currency_verifier_224.tflite` — 8.09 MB, `MobileNetV3-Large v3`):**
  - Giriş / Çıkış: `[1, 224, 224, 3]` `[0..1]` RGB (ImageNet normalizasyonu gömülü) → `[1, 13]` logits (`12 TL kupürü + NOT_MONEY`)
  - Düşük çözünürlüklü uzak çekim doğrulaması: `val=%98.70`, `NOT_MONEY=%100.0`, 180 görülmemiş gerçek banknot (`ozgurshn/test`) **`180/180 (%100.0)`**, 107 rastgele negatif **`1/107 (%0.93)`**
  - **SHA-256:** `9081043446437F3DB65466CA4F19AE037149FAECFD38DA8B77FFC096EE5F9CD7`

### v2 — `yolov8n_oiv7_416.tflite` (Geriye Dönük)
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
Ardından `yolo11s_bv30_416.tflite`, `labels_bv30.txt`, `bv30_meta.json` ve (isteğe bağlı) `midas_v21_small_256.tflite` dosyalarını `app/src/main/assets/` dizinine kopyalayın.

### 3. Flutter Uygulaması (`ahmet/blindvision-app` Branch'i)
Tam entegreli Flutter + Çift Yapay Zeka (`YOLO11s-BV30` + `MiDaS`) + %100 Gözsüz Sesli Arayüz + 3B Mekansal Ses + OCR + Harita uygulaması ayrı branch'te tutulur:
- Branch: **`ahmet/blindvision-app`** → Klasör: **`ahmet-app/`**

### 4. Python (Hızlı Doğrulama)
```python
from ultralytics import YOLO
model = YOLO("ahmet-ai-model/yolo11s_bv30_416.tflite", task="detect")
results = model.predict("test.jpg", imgsz=416, conf=0.36)
```
