# Gerçek Zamanlı TL Madeni Para & Banknot Sayacı (YOLOv8 + OpenCV + Android + Otomatik Excel)

Android telefon kamerasıyla düzlem üzerine konan **Türk Lirası madeni paralarını ve banknotlarını** gerçek zamanlı tespit eden, toplayan ve paralar hareketsiz kalıp toplam tutar değiştiğinde sonucu otomatik olarak biçimlendirilmiş **Excel (`.xlsx`)** dosyasına kaydeden uygulama.

### İki Çalışma Motoru (Tek Tuşla Geçiş!)
1. **Yapay Zeka + Resmi E9 Gravür Eşleştirme Modu (Varsayılan & Önerilen):**
   - **A4 kağıda veya milimetre kalibrasyonuna gerek yoktur!**
   - **Madeni paralar (2 aşamalı, gerçek fotoğraflarla eğitildi):**
     1. `models/tr_coins_yolov8n_gercek.onnx` paraların yerini bulur (`egit_madeni.py`)
     2. `models/tr_coins_sinif.onnx` her parayı orijinal çözünürlükte kırpıp kupürünü okur; 5 TL'yi de öğretmeye gerek kalmadan tanır (`egit_siniflandirici.py`)
   - **Banknotlar (3 Aşamalı — Katlı & Dönük Yüksek Doğruluk):**
     1. `models/tr_banknotes_yolov8.tflite` (Aşama-1 yüksek duyarlıklı konumlandırma + sıcak ışık beyaz dengesi)
     2. `models/tr_banknotes_sift_e9.npz` (`banknote_sift.py`: 12 resmi TCMB E9 ön/arka yüz gravür şablonuyla **RootSIFT + RANSAC homografi** geometrik kilidi — dönme, ışık ve katlanmadan etkilenmez, kaçırılan `20 TL`/katlı banknotları tam karede kurtarır)
     3. `models/tr_banknotes_cls_yolo11.tflite` (Aşama-2 `YOLOv11n-cls` yedek doğrulayıcı) + çoklu kare SIFT-ağırlıklı kupür oylaması.
   - Herhangi bir masa yüzeyinde, elde tutulan telefonda, farklı mesafe, katlı para ve açılarda (0°/90°/180°/270°) çalışır.
2. **Klasik Görüntü İşleme Modları (`Mod: A4` ve `Mod: 1 TL Ref`):**
   - Ödev karşılaştırması veya `5 TL` madeni para ölçümü için klasik OpenCV boru hattı (A4 homografi, Power Diagram, CIE Lab renk analizi ve dokunarak canlı öğretme) de tek tuşla kullanılabilir.

---

## Bu dal hakkında

Blind Vision'ın para sayma özelliğinin en güncel hali (25.12.2026). Blind Vision'a eklenecek Flutter modülü `telefon/para_tanima/` klasöründedir; ekleme adımları [oradaki README](telefon/para_tanima/README.md) dosyasında yazar. Hemen denemek için `telefon/ParaTanima.apk` telefona kurulabilir.

Depo herkese açık olduğu için bunlar bu dalda yoktur:

- `veri/madeni` ve `veri/banknot` fotoğrafları (lisansları belirtilmemiş; adresleri 7. bölümde). `degerlendir.py`, eğitim betikleri ve 11. test onlar indirilmeden çalışmaz.
- Kişisel para kayıtları ve sunucu anahtarları (`certs/`). Anahtarlar ilk çalıştırmada yeniden üretilir.
- Artık kullanılmayan eski madeni para modeli (`tr_coins_yolov8.*`).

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

## 2. En Kolay Kullanım: Fotoğraftan Excel'e (kamera gerekmez)

```powershell
python fotodan_excel.py masa.jpg
```

Fotoğraf yerine klasör de verilebilir. Her fotoğraf Excel'e bir satır ekler, işaretli görüntü `sonuclar/` klasörüne yazılır.

---

## 3. Android Telefonda Çalıştırma (Ek Uygulama Gerektirmez!)

### Bilgisayarsız: `telefon/`
`telefon/ParaTanima.apk` telefona kurulunca para tanıma tamamen telefonun içinde çalışır; bilgisayar ve internet gerekmez. Aynı tanıma, başka bir Flutter uygulamasına (Blind Vision) eklenebilir: adımlar `telefon/para_tanima/README.md` dosyasında. Excel kaydı yalnız bilgisayar sürümünde vardır.

Aşağıdaki iki yolda ise tanımayı bilgisayar yapar, telefon kamera olarak kullanılır.

### Yol A: USB kabloyla (önerilen)
1. Telefonda **Ayarlar → Telefon hakkında → Yapım numarası**'na 7 kez dokunun, sonra **Geliştirici seçenekleri → USB hata ayıklama**'yı açın.
2. Kabloyu takın, telefondaki izin sorusunu onaylayın ve çalıştırın (bilgisayarda `adb` gerekir):

```powershell
python telefon_usb.py
```

Sayfa telefonda kendiliğinden açılır.

### Yol B: Wi-Fi ile
Bilgisayar ve telefon **aynı Wi-Fi ağına** bağlıyken:

### Adım 1: Bilgisayarda Sunucuyu Başlatın
```powershell
python mobile_server.py
```

Sunucu açıldığında otomatik HTTPS (TLS) sertifikası üretir ve terminalde okutabileceğiniz bir **QR kod** + adres (`https://192.168.x.x:8443`) gösterir.

### Adım 2: Android Chrome'da Açın
1. Terminaldeki **QR kodu** telefon kamerasıyla okutun (veya adresi Android Chrome'a yazın).
2. Yerel sertifika uyarısında **Gelişmiş → Siteye devam et** dokunun.
3. **"Sesli Saymayı Başlat"** butonuna basıp kamerayı doğrudan paraların üzerine tutun (A4 kağıda gerek yok!).
4. Paralar `1.5 saniye` sabit kaldığında toplam tutar bilgisayardaki `para_kayitlari.xlsx` dosyasına otomatik kaydedilir, telefon hafifçe titrer ve sağ alttaki **Excel (N)** butonundan `.xlsx` dosyasını telefonunuza indirebilirsiniz.

### Görme engelliler için sesli kullanım (varsayılan olarak açık)
- **Sonuç sesle söylenir:** "Toplam 110 lira. 2 para gördüm: 1 adet 100 lira, 1 adet 10 lira. Excel'e kaydedildi."
- **Yönlendirme:** para görünmüyorsa, kadrajdan taşıyorsa, görüntü karanlıksa (telefon destekliyorsa fener açılır), telefon sallanıyorsa veya bağlantı koptuysa söyler.
- **Tekrar oku** düğmesi veya kamera görüntüsüne dokunmak son sonucu tekrarlar.
- **Tek tek say:** paralar sırayla gösterilir; her biri "eklendi" diye onaylanır, toplam birikir, **Bitir ve kaydet** Excel'e tek satır yazar. Para kaldırılmadan ikinci kez eklenmez, **Son ekleneni geri al** vardır. **Üst üste veya deste halindeki paralar için bu modu kullanın.**
- Ses kapatılırsa aynı metinler TalkBack'e verilir. Telefonda Türkçe metin okuma sesi kurulu olmalıdır.
- Program bilgisayarda çalışır; telefon tek başına sayamaz.

---

## 4. Otomatik Excel Kaydı (`para_kayitlari.xlsx`)

- **Hareket Kontrolü & Titreme Toleransı:** Eliniz kadrajdayken sayaç sıfırlanır; el çekilip paralar `1.5 sn` sabit kaldığında otomatik yeni satır eklenir.
- **Düzlem Boşaltma:** Tüm paralar kaldırıldığında boş satır yazılmaz, hafıza sıfırlanır; yeni para grubu tekrar kaydedilir.
- **Excel Açık Koruması:** Dosya Microsoft Excel'de açık unutulursa kayıtlar yedek CSV'ye (`para_kayitlari_yedek.csv`) yazılır ve kuyruğa alınır; Excel kapatılınca otomatik `.xlsx` dosyasına aktarılır.
- **Sayfalar:** `Kayitlar` (16 sütun: `5 kr` – `200 TL`, Toplam Adet, Toplam Tutar) ve `Ozet` (canlı `=SUM`, `=COUNTA`, `=MAX` Excel formülleri).

---

## 5. Masaüstü Sürümü (Opsiyonel)

```powershell
python main.py --source 0
# Klasik A4 modunda başlatmak için:
python main.py --source 0 --mode a4
```

Masaüstü kısayolları: `M` (Mod Değiştir: `YOLO` → `A4` → `REFERENCE`), `C` (Referans 1 TL Kalibre), `D` (Debug), `R` (Oturumu Sıfırla), `Q` (Çıkış).

---

## 6. Doğruluk (gerçek fotoğraflarla)

`degerlendir.py` hızlı örneklemi (60 madeni para + 60 banknot fotoğrafı, 25.12.2026):

| | İlk hali | Şimdi |
|---|---|---|
| Doğru tanınan madeni para (duyarlılık) | %24,9 | **%92,8** |
| Fotoğraftaki bütün madeni paralar doğru | 0/60 | **28/60** |
| 5 TL sanılan başka nesne | 35 | **0** |
| Madeni para sahnesinde hayali banknot | 33 | **0** |
| Banknot fotoğrafı tamamen doğru | 51/60 | **55/60** |
| Yanlış kupürle sayılan / fazladan banknot | 2 | **0** |

Madeni para fotoğrafları zordur: her birinde ortalama 10 kadar, çoğu üst üste ve eğik çekilmiş para vardır.

**Üst üste banknotlar** (gerçek banknot fotoğraflarından bilgisayarda oluşturulmuş, ayar için kullanılmamış 80 sahne):

| Sahne | Bulunan banknot | Tamamı doğru sahne |
|---|---|---|
| 2 banknot, her birinin en az %60'ı açıkta | 48/48 | 24/24 |
| 2 banknot, en az %40'ı açıkta | 39/48 | 15/24 |
| 3 banknot, en az %40'ı açıkta | 47/60 | 7/20 |
| 4 banknot, en az %30'u açıkta | 25/48 | 1/12 |

Bu sahnelerde 5 banknot yanlış kupürle sayıldı (hepsi 3 banknotlu sahnelerde). Eksik kalan sahnelerde program susmaz: banknota bitişik tanınmamış bir parça veya üst üste duran para görürse sesle uyarır. Telefonda ölçülen 40 sahnenin 16'sı hatalıydı ve 16'sında da uyarı vardı.

Ölçümü tekrarlamak için: `python degerlendir.py` (tüm fotoğraflar: `--tam`).

**Veri:** Madeni para testinde kullanılan 300 fotoğrafın birçoğunun neredeyse aynısı veri setinin eğitim kısmında da vardı; bu 203 kopya eğitimden çıkarıldı, yani sonuçlar modelin görmediği fotoğraflardandır.

**Bilinen sınırlar**
- **5 TL madeni para:** Hazır veri setlerinde 5 TL yok; model, gerçek para fotoğraflarına işlenen 5 TL kabartmaları (`sentez_5tl.py`) ve tek bir gerçek 5 TL'nin telefon görüntüleriyle eğitildi. İkinci bir gerçek 5 TL'yi telefonda 20 karenin 18'inde tanıdı; lekeli bir 1 TL'yi ise 2 karede 5 TL okudu. 5 TL eşikleri test fotoğraflarına da bakılarak seçildi, bambaşka ortamlarda hata biraz daha yüksek olabilir.
- **Katlı banknotlar:** 5-10, 20-50 ve 100-200 TL'nin portreleri neredeyse aynıdır; yalnız portre görünüyorsa kupüre portrenin rengiyle karar verilir (`banknote_sift.py`, `settle_twin`). Renkli veya çok loş ışıkta karışabilir.
- **Küçük görünen banknotlar:** Masanın renginden ayrılan ama tanınmayan bölgelere ikinci kez yakından bakılır (`find_missed`). Masayla aynı renkteki banknotta bu adım işe yaramaz.
- **Üst üste banknotlar:** Altta kalanın yarısından fazlası görünmüyorsa çoğu zaman sayılmaz; tamamen örtülen parayı hiçbir kamera göremez. Program görünen banknotlar örtüşüyorsa veya banknota bitişik tanınmamış bir parça varsa uyarır; aynı hizada, tam üst üste konmuş bir desteyi ise fark edemez, böyle durumda "Tek tek say" kullanılmalıdır.
- Üst üste duran veya çok eğik çekilen paralarda, özellikle 5/10/25 kuruşta hata artar. Paraları aralıklı dizin, tepeden çekin.

## 7. Veri Kaynakları

- Madeni para: [ynsgkturk/CoinDetectionProject](https://github.com/ynsgkturk/CoinDetectionProject)
- 5 TL madeni para kabartmaları (`veri/5tl_kaynak/`): [Wikimedia Commons, Coins of Turkey](https://en.wikipedia.org/wiki/Coins_of_Turkey) (kamu malı / CC0)
- Banknot: [ozgurshn/TurkishBanknoteDataset](https://github.com/ozgurshn/TurkishBanknoteDataset)

İki GitHub deposunda da lisans belirtilmemiştir; `veri/madeni` ve `veri/banknot` klasörlerini yeniden yayımlamayın.
