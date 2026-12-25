# BlindVision — Mobil Uygulama, 3B Mekansal Ses ve Erişilebilirlik (`ahmet-app`)

Görme engelli bireyler için **PC'siz, tamamen telefon üzerinde** çalışan; kablolu kulaklıkla **3B mekansal ses (ITD + ILD + frekans modülasyonu)**, **özel eğitimli YOLO11s-BV30 v2 (30 sınıf — temiz merdiven, kırmızı/yeşil yaya ışığı, kapı, masa, raf, araçlar) + Intel MiDaS v2.1 monoküler derinlik (sınıf-bağımsız bilinmeyen engel tespiti)**, **çevrimdışı ML Kit OCR / ilaç SKT & TL para tanıma**, **API Key gerektirmeyen canlı GPS harita + Google Maps sesli yürüme navigasyonu** ve **ESP32 (USB Kablo + Bluetooth SPP ayrı ayrı)** destekli mobil yardımcı uygulama.

## Temel Yetenekler

- **%100 Gözsüz (Eyes-Free — Sıfır Görsel Buton) Tam Ekran Arayüz:**
  - Ana ekranda görme engelli kullanıcının arayıp basması gereken hiçbir küçük buton, harita menüsü, metin kutusu veya ayar anahtarı yoktur; **ekranın tamamı tek etkileşim yüzeyidir**.
  - **Uzun Basma (ekranın herhangi bir yeri) / Ses Kısma Tuşu / Kulaklık Tuşu:** Merkezi Türkçe **Sesli Komut Motorunu (`VoiceCommandRouter`)** açar (*"Neredeyim?"*, *"En yakın eczaneye götür"*, *"Beni Taksim'e götür"*, *"Sensöre bağlan"*, *"Bağlantı durumu"*, *"Ses testi yap"*, *"Detaylı anlat"*, *"Feneri aç"*, *"Sus"*, *"Yardım"*).
  - **Ses Açma Tuşu:** Tek basışta *"Etrafımda ne var?"* çevrimdışı çevre özetini okur.
  - **Tek Dokunma veya Sağa/Sola Kaydırma:** 5 mod arasında geçer (`Serbest Yürüyüş` → `Kayıp Eşya` → `Para ve Ödeme` → `Market` → `Hatırlatıcı`); her geçişte modun adı sesli söylenir.
  - **İki Kez Dokunma:** Aktif modun özetini okur.
  - **Üç Kez Dokunma:** Sesli onaylı fener kontrolü.
  - **Yukarı / Aşağı Kaydırma:** Yürüyüş, Kayıp Eşya ve Hatırlatıcı'da yukarı = *"Neredeyim?"*, aşağı = Sustur / Devam Et. Para ve Market'te alt işlev değiştirir (Para: tek okuma, toplam sayma, fiş ve POS; Market: ürün tarama, tarih ve alerjen, fiyat etiketi, sepet ve liste).
  - **Ses Kısma Tuşu:** Kısa basma = Bas-Konuş, basılı tutma = süren işi durdur ("Dur" ile aynı).
- **İlaç Hatırlatıcı (sabah, öğle, akşam):**
  - Sesle kayıt: *"Sabah 8 ile 10 arası aspirin"*. *"İçtim"*, *"İlaçlarım neler"*, *"Sabah aspirini sil"*.
  - *"İlaçlarımı listele"*: vakit sorulur, ilaçlar numarayla okunur; ardından *"parol 9 ile 10 arası"*, *"ikinciyi sil"*, *"parolü akşama al"*. Her ilacın kendi saati olabilir.
  - Aralık bitene kadar *"içtim"* denmezse sesli alarm çalar; 10 dakika arayla en çok 3 kez tekrarlanır. Uygulama kapalıyken ve telefon yeniden başlatıldıktan sonra da çalışır (yalnızca Android).
  - Kayıt telefonda kalır. Uygulama ilaç veya doz önermez.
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
- **Cihaz İçi Çift Yapay Zeka (Özel Eğitimli YOLO11s-BV30 v2 + MiDaS Derinlik + Kırmızı/Yeşil Yaya Işığı):**
  - `assets/models/yolo11s_bv30_416.tflite` (**RTX 3050 Ti ile 2-turlu öz-eğitimli YOLO11s**, 30 odaklı Türkçe görme engelli sınıfı, 416×416, **18.11 MB** FP16, SHA-256: `F1172FEDCBB48F8FE0636523D20339A872DFC158C0AB61DACC556329BD609D8D`) + `labels_bv30.txt` + kalibre sınıf eşikli `bv30_meta.json`:
    - **Saf `merdiven` (`mAP50 %58.9`, gerçek telefonda `%85.1`)**, **`yaya_kirmizi` (`%99.8`)**, **`yaya_yesil` (`%100.0`)**, `kapi`, `pencere`, `masa`, `sandalye`, `koltuk`, `raf`, `dolap`, `yatak`, `korkuluk`, `direk`, `trafik_isigi` (araç ışığı), `dur_tabelasi`, `cop_kutusu`, `insan`, `araba`, `otobus`, `kamyon`, `bisiklet`, `motosiklet`, `kopek`, `kedi`, `canta`, `kutu`, `sise`, `bardak`, `ekran_cihaz`, `bitki_agac`.
    - **986 rastgele internet fotoğrafında** Çift Dev Öğretmen (`YOLOv8x-OIV7` + `YOLO11x`) ile otomatik Zor Negatif / Zor Pozitif madenciliği ve Tur 2 ince ayarı yapılmıştır (kör merdivensiz iç mekanlarda yanlış merdiven oranı tek karede `%1.87`, 2-kare onayı + `0.52` kalibre eşikle `~%0`, iç mekanda yanlış yaya ışığı `%0`).
  - `assets/models/midas_v21_small_256.tflite` (**Intel ISL MiDaS v2.1 Small**, 256×256 monoküler derinlik) + **3-kare onaylı düzenli basamak & yaya geçidi dedektörü**: ayrı paralel iş parçacığında çalışarak YOLO karelerini bloklamadan Sol/Orta/Sağ bilinmeyen yakın engelleri ve yürümeye açık koridoru hesaplar.
  - `ai_training/`: v2 çoklu-kaynak veri seti oluşturucu (`build_blindvision30_v2_dataset.py`), RTX 3050 Ti `YOLO11s` Tur 1 eğitici (`train_yolo11s_bv30_v2.py`) ve rastgele internet fotoğrafı Çift Öğretmen öz-eğitim + eşik kalibrasyon + TFLite aktarım hattı (`random_internet_self_train.py`).
  - **TL Madeni Para & Banknot Çift YOLO (`TL Para Tanıma` Modu):** `assets/models/tr_coins_yolov8_640.tflite` (`5 kr, 10 kr, 25 kr, 50 kr, 1 TL` + bağıl çap/OCR destekli `5 TL` madeni para) ve `assets/models/tr_banknotes_yolov8.tflite` (`5, 10, 20, 50, 100, 200 TL` görsel banknot) tembel (lazy) yüklenerek yürüyüş FPS'ini düşürmeden masadaki/eldeki madeni ve kağıt paraları toplayıp seslendirir (banknot içi sahte madeni para filtresi + 2-kare kararlılık).
  - Çevrimdışı Google ML Kit OCR ile tabela/metin okuma, ilaç kutusu `SKT/TETT/EXP` tarih ayıklama ve yedek TL banknot metin doğrulama.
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

> **Not:** `yolo11s_bv30_416.tflite` (`18.11 MB`), `labels_bv30.txt` ve kalibre `bv30_meta.json` doğrudan depodadır. 63 MB boyutundaki Intel MiDaS v2.1 derinlik modelini derleme öncesi tek komutla indirin:

```bash
cd ahmet-app
python ai_training/download_midas.py
flutter pub get
flutter analyze
flutter test
flutter build apk --debug
```
