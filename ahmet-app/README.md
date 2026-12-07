# BlindVision — Mobil Uygulama, 3B Mekansal Ses ve Erişilebilirlik (`ahmet-app`)

Görme engelli bireyler için **PC'siz, tamamen telefon üzerinde** çalışan; kablolu kulaklıkla **3B mekansal ses (ITD + ILD + frekans modülasyonu)**, **YOLOv8n (Android Native TFLite + GPU Delegate ~15 FPS)**, **çevrimdışı ML Kit OCR / ilaç SKT & TL para tanıma**, **API Key gerektirmeyen canlı GPS harita + Google Maps sesli yürüme navigasyonu** ve **ESP32 (USB Kablo + Bluetooth SPP ayrı ayrı)** destekli mobil yardımcı uygulama.

## Temel Yetenekler

- **Tek Tam Ekran "Sıfır Karmaşa" Erişilebilir Arayüz (TalkBack / VoiceOver uyumlu):**
  - **İki Kez Dokunma (Çift Dokunma):** Mod değiştirir (`Nesne ve Engel Tespiti` → `Metin ve İlaç Okuma` → `TL Para Tanıma`). Tek dokunma yanlışlıkla mod değiştirmez.
  - **Uzun Basma / Ses Kısma Tuşu / Kulaklık Medya Tuşu:** Türkçe **Bas-Konuş** asistanını başlatır (*"Elimdeki ilacın son kullanma tarihi ne?"*, *"Sandalye nerede?"*, *"Bu kaç lira?"*, *"Neredeyim?"*, *"Beni Taksim'e götür"*).
- **Kamera Netliği ve Sıfır Kayma:**
  - `ResolutionPreset.high` + sürekli oto-odak (`FocusMode.auto`) + oran koruyucu `FittedBox(BoxFit.cover)` + Android Native Letterbox YOLO ile sıfır yamulma ve piksel hassasiyetinde kutu hizalaması.
- **Kesin Tek Ses Hakemi (`AudioCoordinator`):**
  - Konuşma (TTS) sürerken ve sonrasındaki 350 ms tamponda 3B sonar tamamen susar; normal uyarılar konuşmayı bölmez; aynı anda yalnızca **tek bir ses** çalar.
- **Cihaz İçi Gerçek Zamanlı Yapay Zeka:**
  - `assets/models/yolov8n.tflite` (Ultralytics YOLOv8n v8.4.227, 640×640, 80 sınıf) + Türkçe `labels.txt` üzerinde Android Native LiteRT GPU Delegate çıkarımı (~15 FPS).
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

```bash
cd ahmet-app
flutter pub get
flutter analyze
flutter test
flutter build apk --debug
```
