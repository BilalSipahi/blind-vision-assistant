# Gerçek Zamanlı TL Madeni Para & Banknot Sayacı (YOLOv8 + OpenCV + Android + Otomatik Excel)

Android telefon kamerasıyla düzlem üzerine konan **Türk Lirası madeni paralarını ve banknotlarını** gerçek zamanlı tespit eden, toplayan ve paralar hareketsiz kalıp toplam tutar değiştiğinde sonucu otomatik olarak biçimlendirilmiş **Excel (`.xlsx`)** dosyasına kaydeden uygulama.

### İki Çalışma Motoru (Tek Tuşla Geçiş!)
1. **Yapay Zeka — YOLOv8 + YOLOv11 Modu (Varsayılan & Önerilen):**
   - **A4 kağıda veya milimetre kalibrasyonuna gerek yoktur!**
   - **Madeni paralar:** `models/tr_coins_yolov8.onnx` (`5 kr`, `10 kr`, `25 kr`, `50 kr`, `1 TL`) + ikinci aşama **demir `5 TL` ayrıştırıcısı** (`coin_refiner.py`: bağıl alt-piksel çap oranı + SIFT/Polar-FFT görsel desen eşleştirme).
   - **Banknotlar (2 Aşamalı):** `models/tr_banknotes_yolov8.tflite` (Aşama-1 doğrudan `640×640` yüksek yakalama) + `models/tr_banknotes_cls_yolo11.tflite` (Aşama-2 `YOLOv11n-cls` %97.2 doğruluklu kırpma sınıflandırıcı: `5 TL`, `10 TL`, `20 TL`, `50 TL`, `100 TL`, `200 TL`).
   - Herhangi bir masa yüzeyinde, elde tutulan telefonda, farklı mesafe ve açılarda (0°/90°/180°/270°) çalışır.
2. **Klasik Görüntü İşleme Modları (`Mod: A4` ve `Mod: 1 TL Ref`):**
   - Ödev karşılaştırması veya `5 TL` madeni para ölçümü için klasik OpenCV boru hattı (A4 homografi, Power Diagram, CIE Lab renk analizi ve dokunarak canlı öğretme) de tek tuşla kullanılabilir.

---

## 1. Kurulum

Python 3.10+ ortamında bağımlılıkları yükleyin:

```powershell
pip install -r requirements.txt
```

Doğrulama test paketini çalıştırarak tüm motorları doğrulayın:

```powershell
python test_pipeline.py
```

---

## 2. Android Telefonda Çalıştırma (Ek Uygulama Gerektirmez!)

Bilgisayar ve Android telefon **aynı Wi-Fi ağına** bağlıyken:

### Adım 1: Bilgisayarda Sunucuyu Başlatın
```powershell
python mobile_server.py
```

Sunucu açıldığında otomatik HTTPS (TLS) sertifikası üretir ve terminalde okutabileceğiniz bir **QR kod** + adres (`https://192.168.x.x:8443`) gösterir.

### Adım 2: Android Chrome'da Açın
1. Terminaldeki **QR kodu** telefon kamerasıyla okutun (veya adresi Android Chrome'a yazın).
2. Yerel sertifika uyarısında **Gelişmiş → Siteye devam et** dokunun.
3. **"Arka Kamerayı Başlat"** butonuna basıp kamerayı doğrudan paraların üzerine tutun (A4 kağıda gerek yok!).
4. Paralar `1.5 saniye` sabit kaldığında toplam tutar bilgisayardaki `para_kayitlari.xlsx` dosyasına otomatik kaydedilir, telefon hafifçe titrer ve sağ alttaki **Excel (N)** butonundan `.xlsx` dosyasını telefonunuza indirebilirsiniz.

---

## 3. Otomatik Excel Kaydı (`para_kayitlari.xlsx`)

- **Hareket Kontrolü & Titreme Toleransı:** Eliniz kadrajdayken sayaç sıfırlanır; el çekilip paralar `1.5 sn` sabit kaldığında otomatik yeni satır eklenir.
- **Düzlem Boşaltma:** Tüm paralar kaldırıldığında boş satır yazılmaz, hafıza sıfırlanır; yeni para grubu tekrar kaydedilir.
- **Excel Açık Koruması:** Dosya Microsoft Excel'de açık unutulursa kayıtlar yedek CSV'ye (`para_kayitlari_yedek.csv`) yazılır ve kuyruğa alınır; Excel kapatılınca otomatik `.xlsx` dosyasına aktarılır.
- **Sayfalar:** `Kayitlar` (16 sütun: `5 kr` – `200 TL`, Toplam Adet, Toplam Tutar) ve `Ozet` (canlı `=SUM`, `=COUNTA`, `=MAX` Excel formülleri).

---

## 4. Masaüstü Sürümü (Opsiyonel)

```powershell
python main.py --source 0
# Klasik A4 modunda başlatmak için:
python main.py --source 0 --mode a4
```

Masaüstü kısayolları: `M` (Mod Değiştir: `YOLO` → `A4` → `REFERENCE`), `C` (Referans 1 TL Kalibre), `D` (Debug), `R` (Oturumu Sıfırla), `Q` (Çıkış).
