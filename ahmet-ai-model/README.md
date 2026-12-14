# BlindVision — Bağımsız Çift Yapay Zeka Paketi (`ahmet-ai-model`)

Bu klasör, BlindVision ekibindeki tüm geliştiricilerin (Flutter, Android Native Kotlin veya Python) mobil uygulamayı indirmek zorunda kalmadan **doğrudan çekip kendi projelerine takabilmesi** için hazırlanmış bağımsız TFLite yapay zeka paketidir.

## Paket İçeriği

| Dosya | Açıklama |
| :--- | :--- |
| **`yolo11s_bv30_416.tflite`** *(Önerilen v3)* | **RTX 3050 Ti 2-turlu öz-eğitimli YOLO11s-BV30**, **30 odaklı Türkçe görme engelli sınıfı** (saf `merdiven`, **`yaya_kirmizi`**, **`yaya_yesil`**, `kapi`, `masa`, `sandalye`, `raf`, `dolap`, `trafik_isigi`, `insan`, araçlar vb.), `416×416` FP16 TFLite (**18.11 MB**) |
| **`tr_currency_yolo11s_640.tflite`** *(TL Para Stage-1 v2)* | **Birleşik 12-Sınıflı Türk Lirası YOLO11s R2 (`640×640` FP16 TFLite, 18.12 MB)**: 6 madeni para (`5kr, 10kr, 25kr, 50kr, 1TL, 5TL`) + 6 banknot (`5..200 TL`) — 360°, LED parlaması, makro yakın çekim, video sekansı ve zor-negatif madenciliği ile eğitilmiş (`mAP50=%98.25`, `mAP50-95=%96.42`, `P=%95.81`) + `labels_tr_currency.txt` |
| **`tr_currency_verifier_224.tflite`** *(TL Para Stage-2 YOLO Dışı)* | **YOLO Dışı `MobileNetV3-Large` Doğrulayıcı (`224×224` FP16 TFLite, 8.09 MB)**: 13 sınıf (`12 TL kupürü + NOT_MONEY`) — fare, kulaklık kutusu, masa dokusu gibi sahte alarmları eler (`ozgurshn/test` 180 gerçek banknotta hibrit **%100.0**, 107 rastgele negatifte **%0.93 FP**) + `labels_tr_currency_verifier.txt` |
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

### v3 — `yolo11s_bv30_416.tflite` (Önerilen — Güncel Üretim Modeli)
- **Görev:** Nesne Tespiti (`detect`, **30 odaklı Türkçe görme engelli sınıfı** — saf `merdiven`, **`yaya_kirmizi`**, **`yaya_yesil`**, `kapi`, `masa`, `sandalye`, `raf`, `dolap`, `trafik_isigi` vb.)
- **Giriş Tensörü:** `[1, 416, 416, 3]` `float32`, `[0.0, 1.0]` normalize RGB (Letterbox 114/255 gri dolgu)
- **Çıkış Tensörü:** `[1, 34, 3549]` (4 koordinat `cx, cy, w, h` + 30 sınıf olasılığı — 601 sınıflı OIV7 çıkışından **18× daha hafif**!)
- **Önerilen Eşikler:** `bv30_meta.json` içindeki `per_class_thresholds` (`merdiven: 0.52`, `yaya_kirmizi/yaya_yesil: 0.40`, `masa/kapi/raf: 0.28`, `insan: 0.36`, `iouThreshold = 0.45`)
- **Doğrulanan Metrikler:** `merdiven mAP50: %58.9` (gerçek telefonda `%85.1`), `yaya_kirmizi mAP50: %99.8`, `yaya_yesil mAP50: %100.0`, 107 kör merdivensiz rastgele odada yanlış merdiven `%1.87` (2-kare onayıyla `~%0`), yanlış iç mekan yaya ışığı `%0`
- **SHA-256:** `F1172FEDCBB48F8FE0636523D20339A872DFC158C0AB61DACC556329BD609D8D`

### TL Para Tanıma v2 (3 Aşamalı Çok Mimarili Hibrit Motor) — `tr_currency_yolo11s_640.tflite` + `tr_currency_verifier_224.tflite`
- **Stage-1 Birleşik Tespit (`tr_currency_yolo11s_640.tflite` — 18.12 MB, `YOLO11s R2`):**
  - Giriş / Çıkış: `[1, 640, 640, 3]` → `[1, 16, 8400]` (12 sınıf: `coin_5, coin_10, coin_25, coin_50, coin_100, coin_500, banknote_5, banknote_10, banknote_20, banknote_50, banknote_100, banknote_200`)
  - Metrikler: `mAP50: %98.25`, `mAP50-95: %96.42` (`YOLOv8s` `%93.60`'a karşı `+2.82%`), `Precision: %95.81`
  - **SHA-256:** `62F365CCDA4F3A5A876CFB09FB869119AB5BEE59F6B033D2C5BD36974E6E3CF7`
- **Stage-2 YOLO Dışı Doğrulayıcı (`tr_currency_verifier_224.tflite` — 8.09 MB, `MobileNetV3-Large R2`):**
  - Giriş / Çıkış: `[1, 224, 224, 3]` `[0..1]` RGB (ImageNet normalizasyonu grafik içinde gömülü) → `[1, 13]` logits (`12 TL kupürü + NOT_MONEY`)
  - Kıyaslanan 3 YOLO dışı mimari (`timm`): `MobileNetV3-Large` (`%99.16` val, **kazanan**), `EfficientNetV2-B0` (`%98.92`), `ConvNeXt-Atto` (`%98.43`)
  - Uçtan uca TFLite doğrulaması: Görülmemiş 180 gerçek elde banknot (`ozgurshn/test`) **`180/180 (%100.0)`**, 107 görülmemiş rastgele internet fotoğrafında tek kare sahte alarm **`1/107 (%0.93)`**
  - **SHA-256:** `41B9A728AC5DBE804D3FF31F891E365D274FF845E748285AC6220DD533A8CB46`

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
