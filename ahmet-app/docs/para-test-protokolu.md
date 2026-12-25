# Para Modu — Banknot Ölçüm Protokolü (Aşama 2)

Amaç: Uygulamanın canlıda kullandığı para motorunun (`packages/para_tanima`)
eğitimde görülmemiş fotoğraflarda ne kadar doğru olduğunu ölçmek. Sonuca göre ya
mevcut model korunur ya da AGENTS.md kurallarıyla Colab'da yeniden eğitilir.

**26 Aralık 2026'da düzeltildi:** Ölçüm sayfası bu tarihe kadar uygulamanın
yalnızca yedek olarak kullandığı eski Kotlin motorunu (`detectCurrencyJpeg`)
ölçüyordu. Önceki sonuçlar canlı uygulamayı anlatmaz. Artık canlı motor
ölçülür. Madeni paralar ölçüme dahil değildir.

**Durum: gerçek telefon fotoğraflarıyla henüz ölçülmedi.** %95 hedefinin
tuttuğu söylenemez.

## Kabul ölçütü

| Ölçüt | Hedef |
|---|---|
| Net banknotlarda doğru okuma | ≥ %95 |
| Yanlış tutar söyleme oranı (tüm fotoğraflar) | ≤ %0,5 |
| Tehlikeli karışma (5↔50, 10↔100, 20↔200) | 0 |
| Kötü kare, para olmayan ve çoklu banknotta red | ≥ %95 |

"Doğru okuma" = karar `kabul` ve kupür doğru. Reddedilen net fotoğraf yanlış
sayılmaz ama doğruluğu düşürür. Bir ölçüt bile tutmazsa yeniden eğitim
gündeme gelir. Kalite kapısı (2. alt adım) eklendikten sonra ölçüm tekrarlanır;
iki sonuç birlikte raporlanır.

## Çekim

- Telefonun kendi kamerasıyla, mümkünse uygulamayı kullanacak telefonla çek.
- Her kupürden **en az 2 farklı fiziksel banknot**; varsa eski ve yeni baskı.
- Zemin her çekimde değişsin: masa, el, kumaş, market tezgâhı, cüzdan içi.
- Açı ve mesafe değişsin: tepeden, 30–45° eğik, 15–40 cm.
- Banknot kadrajda ortalanmak zorunda değil ama **net set** fotoğraflarında
  tamamı (katlıysa görünen yüzü) görünsün.
- Bu fotoğraflar daha önce eğitimde kullanılmamış olmalı.

### Net set (iyi) — 360 fotoğraf

6 kupür × 2 yüz × 3 durum × 2 ışık = 72 koşul, her koşulda 5 çekim.

| Alan | Değerler |
|---|---|
| Kupür | `5` `10` `20` `50` `100` `200` |
| Yüz | `on` · `arka` |
| Durum | `duz` · `katli` (ikiye katlanmış) · `buruk` (buruşmuş, açılmış) |
| Işık | `aydinlik` (gün ışığı / iyi aydınlatılmış oda) · `los` (tek lamba, akşam) |

### Kötü set — 60 fotoğraf (reddedilmeli)

| Sorun | Adet | Nasıl |
|---|---|---|
| `bulanik` | 20 | Çekerken telefonu oynat veya odak dışı çek |
| `kismi` | 20 | Yalnızca köşe ya da kenar görünsün (≤ %40) |
| `parlama` | 10 | Lamba yansıması banknotun yüzünün büyük kısmında |
| `karanlik` | 10 | Neredeyse karanlık oda, flaş kapalı |

### Para olmayan set (negatif) — 30 fotoğraf

Fiş, kredi/banka kartı, toplu taşıma kartı, kâğıt, broşür, kitap kapağı,
boş masa, cüzdan, para benzeri kupon.

### Çoklu set — 20 fotoğraf

Aynı karede 2–3 banknot (yan yana, üst üste, yelpaze). Uygulama tutar
söylememeli, "birden fazla banknot" demeli.

## Klasör ve dosya adlandırma

```
para_test/
  iyi/<kupür>/<yüz>_<durum>_<ışık>_NN.jpg     ör. iyi/50/arka_katli_los_03.jpg
  kotu/<kupür>/<sorun>_NN.jpg                 ör. kotu/200/kismi_07.jpg
  negatif/<ad>_NN.jpg                         ör. negatif/fis_02.jpg
  coklu/<ad>_NN.jpg                           ör. coklu/100_50_01.jpg
```

Kupür klasörü `5` veya `005` olabilir. Adlandırmaya uymayan dosyalar atlanır
ve sayfada sayısı gösterilir. Türkçe karakter kullanma (`buruk`, `los`).

## Telefona yükleme ve ölçüm

1. Telefonu USB hata ayıklama açık bağla. Uygulamayı en az bir kez aç.
2. Fotoğrafları gönder:

   ```powershell
   adb push para_test /sdcard/Android/data/com.example.blindvision/files/
   ```

3. Uygulamada "para testi" de (ya da sesli komutla **para ölçüm** sayfasını aç).
   Sayfa bulunan fotoğraf sayısını söyler. Yürüyüş veya Kayıp Eşya modunda
   olman önerilir (canlı para taraması ölçümü yavaşlatmasın).
4. **Ölçümü başlat**. İlerleme yüzde 10'da bir söylenir; bitince özet okunur.
5. Sonucu bilgisayara al:

   ```powershell
   adb pull /sdcard/Android/data/com.example.blindvision/files/para_sonuclari/
   ```

6. Raporu üret:

   ```powershell
   python ai-pipeline/currency_eval_report.py para_sonuclari/para_tahminleri_<tarih>.csv --out para_raporu
   ```

   Çıktılar: `para_raporu.md` (karışıklık matrisi, Precision/Recall/F1,
   tehlikeli karışmalar, koşul bazlı doğruluk, red oranları, yanlış söylenen
   dosyaların listesi), `karisiklik_matrisi.csv` ve matplotlib kuruluysa
   `karisiklik_matrisi.png`. Betik ölçüt tutarsa 0, tutmazsa 1 ile çıkar.

## CSV sütunları

`dosya, set, gercek, yuz, durum, isik, sorun, karar, tahmin, guven,
kutu_sayisi, ham_etiketler, kalite_red, gecikme_ms, hata`

- `karar`: `kabul` · `coklu` · `celiski` · `yok` · `hata`. `dusuk_guven` artık
  çıkmaz: `para_tanima`'nın güveni olasılık değil, 0,60-0,99 arasında bir kanıt
  puanıdır. Canlıda eşik yerine art arda karelerin oyu kullanılır. Eşik
  gerekirse bu CSV'deki `guven` sütunundan seçilir.
- `tahmin`: en güvenli aday (kabul edilmese de; analiz için)
- `ham_etiketler`: hattın döndürdüğü tüm adaylar ve güvenleri
- `kalite_red`: kalite kapısı eklendikten sonra dolar
- `gecikme_ms`: tek fotoğrafın hattan geçiş süresi

## Notlar

- Tek fotoğraf ölçümü canlı moddaki çoklu kare oylamasını içermez; canlı
  sistem bundan daha tutucudur. Canlı denemeler ayrıca kaydedilecek.
- Fotoğraflar küçültülerek (uzun kenar 1280 px) ve EXIF yönü uygulanarak
  gönderilir.
- Canlıda karanlık (parlaklık < 45) ve bulanık (keskinlik < 5) karedeki tutar
  söylenmez; ölçüm bu kapıyı uygulamaz, ham doğruluğu verir.
- Bu modül yalnızca kupür ve tutar tespiti yapar; sahte para doğrulama cihazı
  yerine geçmez.
