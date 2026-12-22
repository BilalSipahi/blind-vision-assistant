# Yoldaş: Aşama 1, kayıp eşya bulucu

Görme engelliler için sesli asistan. Aşama 0'daki iskeletin (kamera, Türkçe ses, sesli komut,
üç mod) üstüne **kayıp eşya bulucu** eklendi.

## Aşama 1: kayıp eşya bulucu

**Nasıl kullanılır:** Üst yarıya dokunup "bardağımı bul" (ya da yalnızca "bardak") deyin.

1. Uygulama "Bardak aranıyor. Telefonu göğsünün önünde dik tut, yavaşça sağa sola çevir." der.
2. Kamera bardağı görünce yönünü söyler: "Bardak görüldü. Solda, biraz aşağıda."
3. Bardak görüntüdeyken telefon kısa kısa titrer. Yaklaştıkça titreşim hızlanır
   (uzakta saniyede 1, çok yakında saniyede 6-7).
4. Bardak ekranın ortasında ve büyükse "Bardak tam önünde, çok yakın. Elini uzat." der ve arama biter.
5. 30 saniye boyunca göremezse "Bardak görünmedi. Başka bir yerde deneyelim." der.
6. Aramayı durdurmak için üst yarıya tekrar dokunun ya da bir mod düğmesine basın.

Ekranda aranan eşyanın çevresine sarı kutu çizilir ve "Görülen: bardak %72" yazar.
Bu, görenlerin (ve jürinin) ne olduğunu takip etmesi içindir.

**Tanıyabildiği eşyalar:** bardak, fincan, şişe, telefon, kumanda, kitap, çanta, kase, makas,
sandalye, şemsiye, bilgisayar, bavul.
**Henüz tanıyamadıkları:** anahtar, cüzdan, gözlük, kalem, baston. Bunlar hazır modelde yok,
kendi fotoğraflarımızla model eğitmemiz gerekecek. Sorulunca uygulama bunu söyler.

Tanıma telefonun içinde yapılır, **internet gerekmez**. Kullanılan model SSD MobileNet v1 (COCO).

### Kurulum (bir kez)

1. Modeli indirin:
   https://storage.googleapis.com/download.tensorflow.org/models/tflite/task_library/object_detection/android/lite-model_ssd_mobilenet_v1_1_metadata_2.tflite
2. Dosyanın adını `ssd_mobilenet.tflite` yapın ve `yoldas/assets/models/` klasörüne koyun.
3. Yeni paketi (tflite_flutter) indirin:
   ```
   flutter --no-version-check pub get
   ```
4. Çalıştırın:
   ```
   flutter --no-version-check run
   ```

Model yoksa uygulama yine çalışır, yalnızca eşya ararken "model yüklenemedi" der.

### Telefonda test listesi

| # | Ne yapın | Ne olmalı |
|---|---|---|
| 1 | Masaya bir bardak koyun, 1-2 metreden "bardağımı bul" deyin | "Bardak aranıyor..." der |
| 2 | Telefonu yavaşça çevirin | Bardak görününce yönünü söyler, sarı kutu çıkar, titreşim başlar |
| 3 | Bardağa doğru yürüyün | Titreşim hızlanır, sonunda "çok yakın, elini uzat" der |
| 4 | Bardağı kameradan çıkarın | "Bardak kayboldu..." der, titreşim durur |
| 5 | Ortada bardak yokken arayın, 30 saniye bekleyin | "Bardak görünmedi..." der |
| 6 | Arama sürerken üst yarıya dokunun | "Arama durduruldu" der |
| 7 | "anahtarımı bul" deyin | Henüz tanıyamadığını söyler, tanıyabildiklerini sayar |
| 8 | Kayıp eşya düğmesine basın | "Ne arıyorsun?" diye sorar |
| 9 | Şişe, telefon, kumanda, kitapla da deneyin | Her biri için 10 denemede kaçında bulduğunu not alın |
| 10 | Loş ışıkta deneyin | Ne kadar zorlandığını not alın |
| 11 | 5 dakika arama yapın | Telefon aşırı ısınmamalı, uygulama takılmamalı |

Aşamanın hedefi: 5 eşyada, 10 denemenin 8'inde bulmak. 9. satırın sonuçları bu ölçüm.

### Bilinen sınırlar (Aşama 1)

- Kod telefonda henüz çalıştırılmadı. Bu oturumda Flutter yoktu, analiz ve derleme sizin makinenizde
  ilk kez yapılacak. Komut anlama ve arama mantığı testleri `flutter test` ile çalıştırılabilir
  (`test/arama_test.dart`, `test/widget_test.dart`).
- Model küçük ve hızlı ama çok isabetli değil. Uzaktaki ya da yarısı görünen eşyaları kaçırabilir,
  bazen bardak yerine kase diyebilir. Yeterli olmazsa sonraki adımda daha güçlü bir modele geçeriz.
- Yön, kameranın gördüğü görüntüye göredir ("solda" = telefonun solu).

## Aşama 0 düzeltmeleri

- **Titreşim:** Artık telefonun gerçek titreşim motoru kullanılıyor (`MainActivity.kt`).
  "Dokunma geri bildirimi" ayarı kapalı olsa da titrer. Her titreşim 0,2 saniye, aralarında
  0,35 saniye boşluk var; 1, 2, 3 kolayca sayılır. iPhone'da güçlü dokunsal geri bildirim kullanılır.
- **Ekran açık kalır:** Uygulama açıkken ekran kararmaz, böylece kamera kendiliğinden kapanmaz.
- **Türkçe ses kontrolü:** Telefonda Türkçe ses yoksa uygulama bunu İngilizce söyler ve
  ekrana Türkçe yazar.
- **TalkBack:** TalkBack açıkken uygulama kendi sesiyle konuşmaz. Söyleyeceği cümleyi
  ekrandaki sarı yazı satırına yazar, TalkBack onu kendi sesiyle okur. Sesler artık üst üste binmez.
- **Komutlar:** "anahtarım nerede", "gözlüğüm nerde", "telefonumu bulur musun" artık kayıp eşya
  modunu açar. "paragraf", "paraşüt" gibi kelimeler artık para modunu açmaz.
- **Aranan eşya:** "bardağımı bul" denince uygulama hangi eşyanın arandığını anlar ve söyler
  ("bardak aranacak"). Bu, Aşama 1'in hazırlığı.
- **Konuşma bitişi:** Konuşma bitince haber veriliyor. Aşama 1'deki "söyle, sonra dinle" sırası için gerekli.
- iPhone'da ekran yalnızca dikey.

Yeni paket eklenmedi. Android Studio'da ▶ ile yeniden çalıştırmak yeterli.

## Kurulum

Flutter 3.47 ya da daha yeni bir sürüm gerekir (`flutter --version`).

```bash
cd yoldas
flutter create --platforms=android,ios --project-name yoldas .
flutter pub get
flutter run
```

`flutter create` komutu, hazır gelen kamera ve mikrofon izinlerini **silmez**,
yalnızca eksik dosyaları (gradle, Xcode projesi vb.) tamamlar.

Gerçek telefonla deneyin. Emülatörde kamera ve mikrofon çoğu zaman düzgün çalışmaz.

### Android
- Telefonda geliştirici seçeneklerini ve USB hata ayıklamayı açın.
- Türkçe sesin yüklü olması gerekir: *Ayarlar > Erişilebilirlik > Metin okuma çıkışı*.
- Sesli komut için Google uygulaması güncel olmalı.
- Derleme "minSdk" hatası verirse `android/app/build.gradle` (ya da `.kts`) içinde `minSdk = 24` yapın.

### iPhone
- Mac ve Xcode gerekir. İlk çalıştırmada Xcode'da imzalama (Signing) ayarını yapın.
- Konuşma tanıma için Ayarlar'da Siri ve Dikte açık olmalı.

## Telefonda nasıl denenir

1. Uygulama açılınca "Yoldaş açıldı. Kayıp eşya bulucu açık..." demeli.
2. Alttaki üç büyük düğmeye dokunun. Her biri o modun adını söylemeli. Titreşim sayısı 1, 2, 3 olmalı.
3. Üst yarıya dokunun, titreşimden sonra **"market modu"** deyin. Market moduna geçmeli.
4. "para", "ödeme", "kayıp eşya", "alışveriş" deneyin.
5. **"hangi mod"** deyin. Açık modu söylemeli.
6. **"yardım"** deyin. Kullanımı anlatmalı.
7. Hiçbir şey söylemeden bekleyin. "Seni duyamadım" demeli.
8. Anlamsız bir şey söyleyin. "Bu komutu bilmiyorum" demeli.
9. Uygulamayı arka plana alıp geri dönün. Kamera yeniden açılmalı.
10. Ayarlardan kamera ya da mikrofon iznini kapatıp deneyin. Uygulama sesli olarak söylemeli, çökmemeli.

TalkBack açıkken dokunmak yerine çift dokunmak gerekir. Bu doğru davranış, çünkü TalkBack böyle çalışıyor.

## Dosyalar

| Dosya | İş |
|---|---|
| `lib/komutlar.dart` | Söylenen cümleyi komuta çevirir, aranan eşyayı bulur. Türkçe ek ve büyük/küçük harf farkını halleder. |
| `lib/modlar.dart` | Üç mod. Yeni mod eklemek için buraya satır eklenir. |
| `lib/ses_servisi.dart` | Konuşma, dinleme, titreşim. |
| `lib/ana_ekran.dart` | Ekran ve kamera. |
| `test/widget_test.dart` | Komut anlama testleri (`flutter test`). |
| `android/.../MainActivity.kt` | Titreşim ve ekranı açık tutma (Android). |
| `lib/nesne_bulucu.dart` | Kamera karesini arka planda modele verir, bulunan nesneleri döndürür. |
| `lib/esya_arama.dart` | Bir arama: yön söyleme, titreşim, bulundu/zaman aşımı. |
| `lib/arama_mantigi.dart` | Yön tarifi, titreşim hızı, "çok yakın" hesabı (testli). |
| `assets/models/` | Eşya tanıma modeli (`ssd_mobilenet.tflite`) buraya konur. |
| `test/arama_test.dart` | Arama mantığı testleri. |

## Bilinen sınırlar

- `test/` içinde 34 örnek var (komut anlama ve aranan eşya). Düzeltmelerden sonra
  `flutter test` ile yeniden çalıştırın.
- iPhone'da VoiceOver açıkken uygulama kendi sesiyle de konuşur, iki ses üst üste binebilir.
  Android'deki TalkBack için bu sorun çözüldü.
- Konuşma tanıma Android'de çoğunlukla internet ister. İnternetsiz çalışma sonraki aşamalarda ele alınır.

## Sıradaki adım: Aşama 2, para ve ödeme

TL banknotlarını tanıma, birden fazla banknotu toplama, fiş ve POS tutarını okuma.
