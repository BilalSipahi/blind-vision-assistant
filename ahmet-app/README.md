# BlindVision — Mobil Uygulama, 3B Mekansal Ses ve Erişilebilirlik (`ahmet-app`)

Görme engelli bireyler için **PC'siz, tamamen telefon üzerinde** çalışan; kablolu kulaklıkla **3B mekansal ses (ITD + ILD + frekans modülasyonu)**, **YOLOv8n-OIV7 (601 sınıf — merdiven, kapı, masa, raf) + Intel MiDaS v2.1 monoküler derinlik (sınıf-bağımsız bilinmeyen engel tespiti)**, **çevrimdışı ML Kit OCR / ilaç SKT & TL para tanıma**, **API Key gerektirmeyen canlı GPS harita + Google Maps sesli yürüme navigasyonu** ve **ESP32 (USB Kablo + Bluetooth SPP ayrı ayrı)** destekli mobil yardımcı uygulama.

## Temel Yetenekler

- **%100 Gözsüz (Eyes-Free — Sıfır Görsel Buton) Tam Ekran Arayüz:**
  - Ana ekranda görme engelli kullanıcının arayıp basması gereken hiçbir küçük buton, harita menüsü, metin kutusu veya ayar anahtarı yoktur; **ekranın tamamı tek etkileşim yüzeyidir**.
  - **Uzun Basma (ekranın herhangi bir yeri) / Ses Kısma Tuşu / Kulaklık Tuşu:** Merkezi Türkçe **Sesli Komut Motorunu (`VoiceCommandRouter`)** açar (*"Neredeyim?"*, *"En yakın eczaneye götür"*, *"Beni Taksim'e götür"*, *"Sensöre bağlan"*, *"Bağlantı durumu"*, *"Ses testi yap"*, *"Detaylı anlat"*, *"Feneri aç"*, *"Sus"*, *"Yardım"*).
  - **Ses Açma Tuşu:** Tek basışta *"Etrafımda ne var?"* çevrimdışı çevre özetini okur.
  - **İki Kez Dokunma veya Sağa/Sola Kaydırma:** 4 çevrimdışı mod arasında geçer (`Nesne ve Engel Tespiti` → `Detaylı Çevre Tarifi` → `Metin ve İlaç Okuma` → `TL Para Tanıma`). Tek dokunma yanlışlıkla mod değiştirmez.
  - **Üç Kez Dokunma:** Sesli onaylı fener kontrolü.
  - **Yukarı / Aşağı Kaydırma:** Yukarı = anında *"Neredeyim?"* konum okuma; Aşağı = anında Sustur / Devam Et.
- **Sıfır Ayarlı Otomatik ESP32 Bağlantısı:**
  - Takılı USB-OTG sensör veya önceden eşli `BlindVision_ESP32` Bluetooth cihazı açılışta otomatik bağlanır ve sesle bildirir; tüm kontrol sesli komutlarla yapılır.
- **Kamera Netliği ve Sıfır Kayma:**
  - `ResolutionPreset.high` + sürekli oto-odak (`FocusMode.auto`) + oran koruyucu `FittedBox(BoxFit.cover)` + Android Native Letterbox YOLO ile sıfır yamulma ve piksel hassasiyetinde kutu hizalaması.
  - Yalnızca kamera merceği gerçekten kapalıysa uyarı verir (sürekli rahatsız etmez).
- **Kesintisiz Tek Ses Hakemi (`AudioCoordinator`) + Zamansal `SceneTracker`:**
  - Hiçbir engel uyarısı devam eden bir cümleyi ortadan kesmez; yalnızca kullanıcının kendi komutu kesebilir.
  - Ön-yüklemeli kısa cümleler (*"Dikkat, önünde masa, 0.8 metre. Sağ taraf açık."*), 2-kare hayalet eleme, çakışan etiket birleştirme (`Furniture` + `Table` → `masa`) ve **durgunluk 3-tekrar-sonra-bekle** kuralı.
  - **Telefon Düşme Bulucu:** Dahili ivmeölçer telefonun yere düştüğünü algılayınca yüksek çift-tonlu bulucu sinyal ve sesli yönlendirme başlatır; eline alınınca veya dokununca durur.
  - **Serbest Yol Rehberi + Trafik Işığı & Yaya Geçidi:** Ön kapalıysa MiDaS ile açık yan koridoru söyler; trafik ışığı rengi (kırmızı/sarı/yeşil) ve yaya geçidi ayrı mod gerekmeden doğrudan kamera/OCR hattında çalışır.
- **Cihaz İçi Çift Yapay Zeka (YOLOv8n-OIV7 + MiDaS Derinlik + Merdiven Dedektörü):**
  - `assets/models/yolov8n_oiv7_416.tflite` (**601 Open Images V7 sınıfı**, 416×416, 6.76 MB FP16) + `labels_oiv7.txt`: **merdiven (`Stairs`), kapı (`Door`), masa (`Table/Desk`), tezgah (`Countertop`), tabure (`Stool`), raf (`Shelf`), dolap (`Cabinetry`), pencere, sokak lambası, çöp kutusu** dahil 601 sınıfı cihaz içinde tanır.
  - `assets/models/midas_v21_small_256.tflite` (**Intel ISL MiDaS v2.1 Small**, 256×256 monoküler derinlik) + **geometrik paralel basamak dedektörü**: YOLO'nun tanıyamadığı tüm yakın engelleri (yan masa, raf, tırabzan, duvar, direk) sınıf-bağımsız olarak **Sol / Orta / Sağ** bölgelerde **"yakın nesne"** şeklinde bildirir ve merdiven iniş/çıkışlarını çift katmanlı doğrular.
  - Hızlandırılmış tam sayı (fixed-point) YUV→RGB ön işleme + GPU Delegate (otomatik 4-çekirdek CPU yedekli) + her 2 karede bir dönüşümlü derinlik çıkarımı.
  - `ai_training/`: RTX 3050 Ti (4 GB VRAM) için özel merdiven/masa/kapı fine-tuning (`train_blindvision_rtx3050ti.py`), veri seti şablonu (`blindvision_dataset.yaml`) ve TFLite dışa aktarım (`export_oiv7_416.py`) betikleri.
  - Çevrimdışı Google ML Kit OCR ile tabela/metin okuma, ilaç kutusu `SKT/TETT/EXP` tarih ayıklama ve 5–200 TL banknot tanıma.
  - PC veya bulut API gerektirmeyen yerel Türkçe soru-cevap motoru (`LocalAssistantEngine`).
- **3B Mekansal Ses & Bilişsel Yük Kontrolü:**
  - Kablolu / stereo kulaklık otomatik algılanır: Woodworth baş modeliyle ITD + sabit güç ILD + mesafeye göre frekans/nabız modülasyonlu 3B sonar üretir.
  - Kulaklık çıkarılırsa otomatik olarak **Hoparlör Güvenli Uyarı Modu**'na geçer.
  - 2–3.5 m arası engeller yalnızca 3B sonar ile bildirilir; < 1 m kritik tehlikelerde telefon titreşimi + acil TTS devreye girer.
- **Harita & Google Maps Yürüme Navigasyonu (API Key Gerektirmez):**
  - Konum izniyle canlı GPS + OpenStreetMap harita görünümü + Türkçe sokak/ilçe adres seslendirme.
  - Sesli komutla veya tek dokunuşla doğrudan Google Maps adım adım sesli yürüme navigasyonu başlatma.
- **Sensörsüz Telefon Modu + Hazır ESP32 Çift Bağlantı Altyapısı:**
  - Donanım olmadan doğrudan telefon kamerası + kablolu kulaklık ile çalışır; Bağlantı panelindeki **Simülasyon Sürgüsü (25–450 cm)** ile cam kapı (< 120 cm) ve acil (< 100 cm) senaryoları test edilebilir.
  - ESP32 + JSN-SR04T eklendiğinde **USB-OTG Kablolu Serial** ve **Klasik Bluetooth SPP (`BlindVision_ESP32`, `DIST:<cm>\n`)** ayrı ayrı açılıp kapatılabilir.

## Geliştirme ve Test Komutları

> **Not:** `yolov8n_oiv7_416.tflite` (6.76 MB) doğrudan depodadır. 63 MB boyutundaki Intel MiDaS v2.1 derinlik modelini derleme öncesi tek komutla indirin:

```bash
cd ahmet-app
python ai_training/download_midas.py
flutter pub get
flutter analyze
flutter test
flutter build apk --debug
```
