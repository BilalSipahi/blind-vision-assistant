# para_tanima

Türk lirası madeni paraları (5, 10, 25, 50 kuruş, 1 TL, 5 TL) ve banknotları (5–200 TL) kameradan tanıyıp toplayan Flutter paketi.
**Tamamen telefonun içinde çalışır; bilgisayar, sunucu veya internet gerekmez.** Görme engelli kullanıcılar için yazıldı: sonuç, sesli okunmaya hazır Türkçe cümle olarak gelir.

## Blind Vision'a ekleme

Blind Vision'ın arayüzü, düğmeleri ve sesi aynı kalır. Yalnızca "Para" kipinin arkasındaki tanıma değişir.

### 1. Klasörü kopyalayın

`para_tanima` klasörünü `flutter-app` klasörünün **yanına** koyun:

```
bitirme projesi/
├── flutter-app/
└── para_tanima/
```

### 2. `flutter-app/pubspec.yaml`

`tflite_flutter` satırının altına:

```yaml
  para_tanima:
    path: ../para_tanima
```

Dosyanın **en sonuna** (satır başından başlayarak):

```yaml
hooks:
  user_defines:
    dartcv4:
      include_modules:
        - imgproc
        - imgcodecs
        - features2d
        - calib3d
```

Bu liste OpenCV'nin yalnız gereken parçalarını alır; yazılmazsa uygulama gereksiz yere büyür.

### 3. `lib/services/currency_recognizer.dart`

```dart
import 'package:para_tanima/para_tanima.dart';
```

Sınıfın içine:

```dart
  final MoneySession moneySession = MoneySession();
  MoneyReader? _moneyReader;
```

`tryLoadCustomModel()` işlevinin başına:

```dart
    try {
      _moneyReader = await MoneyReader.start();
      return;
    } catch (_) {
      _moneyReader = null; // yüklenemezse eski yöntemle devam edilir
    }
```

`processNv21Frame(...)` işlevinde, "1. Özel TFLite TL para modeli" satırının üstüne:

```dart
    final reader = _moneyReader;
    if (reader != null) {
      final result = await reader.readNv21(
        nv21: nv21Bytes,
        width: width,
        height: height,
        sensorOrientation: sensorOrientation,
      );
      return result == null ? null : moneySession.add(result);
    }
```

`reset()` içine `moneySession.reset();`, `close()` içine `await _moneyReader?.close();` ekleyin.

### 4. `lib/ui/home_screen.dart`

`ResolutionPreset.medium` yerine `ResolutionPreset.high` yazın. Düşük çözünürlükte madeni paraların üstündeki yazı okunmaz.
Altına `fps: 15,` ekleyin; kamera akışı hafifler ve para daha çabuk okunur.

### 5. Android derleme ayarları

Bu iki ayar para modülünden bağımsızdır; Blind Vision'ın kullandığı `tflite_flutter` ve `permission_handler` eklentileri ister.

`android/app/build.gradle.kts` içinde `compileSdk = flutter.compileSdkVersion` yerine:

```kotlin
    compileSdk = 37
```

`android/build.gradle.kts` dosyasının sonuna:

```kotlin
subprojects {
    if (name == "tflite_flutter") {
        tasks.withType<org.jetbrains.kotlin.gradle.tasks.KotlinJvmCompile>().configureEach {
            compilerOptions.jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_11)
        }
    }
}
```

### 6. Yayın sürümü için küçültme kuralı

`google_mlkit_text_recognition` eklentisi yüzünden yayın derlemesi "Missing classes detected while running R8" diye durur. `android/app/proguard-rules.pro` adıyla bir dosya açıp içine şunu yazın (Flutter dosyayı kendiliğinden kullanır):

```
-dontwarn com.google.mlkit.vision.text.chinese.**
-dontwarn com.google.mlkit.vision.text.devanagari.**
-dontwarn com.google.mlkit.vision.text.japanese.**
-dontwarn com.google.mlkit.vision.text.korean.**
```

### 7. Klasör yolu

Proje yolunda Türkçe harf varsa (örneğin `Masaüstü`), Flutter'ın yayın derlemesi (`flutter build apk --release`) durur. Hata ayıklama derlemesi (`flutter run`, `flutter build apk --debug`) aynı klasörde çalışır.
Yayın sürümü için iki klasörü birlikte `C:\src\bitirme` gibi Türkçe harf ve boşluk içermeyen bir yere kopyalayıp orada derleyin.

### Derleme

İlk derlemede OpenCV'nin kaynak kodu (yaklaşık 95 MB) GitHub'dan indirilip derlenir. Bu yüzden ilk derleme internet ister ve uzun sürer; sonrakiler normal hızdadır.

Bilgisayarda `flutter test` çalıştırmak da OpenCV'yi Windows için derlemeye kalkar. CMake (Visual Studio C++ araçları) kurulu değilse testler "Failed to find cmake" diye durur; telefona kurmayı etkilemez.

## "Tek tek say" (isteğe bağlı)

Üst üste duran veya çok sayıda parayı tek tek göstererek saymak için. Her işlev, sesli okunacak cümleyi döndürür:

| İşlev | Ne yapar |
|---|---|
| `moneySession.startCounting()` | Saymayı başlatır |
| `moneySession.undo()` | Son eklenen parayı çıkarır |
| `moneySession.finishCounting()` | Toplamı söyler, saymayı bitirir |
| `moneySession.repeat()` | Son cümleyi tekrarlar |

`example/lib/main.dart` bunların hepsini kullanan küçük bir uygulamadır.

## Kullanıcıya söylenecekler

- Telefonu paranın yaklaşık 30 santim üstünde, düz tutun.
- Madeni paralar birbirine değebilir ama üst üste binmemelidir.
- Tamamen örtülen parayı hiçbir kamera göremez; emin olmak için "tek tek say" kullanılmalıdır.

## Doğruluk ve hız

Samsung Galaxy A24 üzerinde, bilgisayarsız ölçüldü (25.12.2026):

| Deneme | Sonuç |
|---|---|
| Gerçek masa: 4 banknot (2'si katlı) + 5 madeni para, 10 kare | 9 karede 4 banknot da, 7 karede 5 madeni para da doğru; fazladan veya yanlış banknot yok |
| 30 banknot fotoğrafı | 29'u bulundu, yanlış değer yok; 2'sinde fazladan bir madeni para sayıldı, 2'sinde gereksiz uyarı var |
| 20 katlı banknot sahnesi (bilgisayarda oluşturuldu) | 19 doğru, 1 iki kez sayıldı, yanlış değer yok |
| 24 sahne: üst üste 2 banknot (bilgisayarda oluşturuldu) | 21'i tamamen doğru; kalan 3'ünde uyarı verildi |
| 16 sahne: üst üste 3–4 banknot (bilgisayarda oluşturuldu) | 3'ü tamamen doğru; kalan 13'ünde uyarı verildi |
| 30 madeni para fotoğrafı (296 para, çoğu sık ve eğik) | 277 para doğru, 14 fotoğrafın tamamı doğru |
| Kare başına süre | az para varken 1,5–2 saniye, kalabalık masada 2,5–3,5 saniye |

Her karede birkaç para kaçabildiği için `MoneySession` son beş okumayı birleştirir. Gerçek masada (bir önceki sürümle) tam doğru toplam, 272 lira 75 kuruş, 7. karede tamamlandı. Para eklenip çıkarıldıkça yeni toplam söylenir; kaldırılan banknot 4–5 kare sonra düşer. **Sonuç için telefonu 10–20 saniye sabit tutmak gerekir.**

### Üst üste para uyarısı

`MoneyResult` iki bilgi daha taşır; `MoneySession` bunları kendiliğinden seslendirir:

| Alan | Anlamı | Söylenen |
|---|---|---|
| `unexplained` | Banknotun yanında tanınmamış bir parça var | "En az … lira. … Dikkat, tanıyamadığım para olabilir, toplam eksik kalmış olabilir. Paraları ayırın." |
| `stacked` | Tanınan paralar birbirinin üstünde | "Paralar üst üste duruyor. Altta kalan para sayılmamış olabilir, ayırıp yeniden gösterin." |

Uyarı bir kez söylenir; paralar ayrılınca "Paralar artık ayrı. Toplam …" denir.

**Bilinen sınırlar**

- **Tam üst üste konmuş para görünmez.** Aynı hizada duran bir deste veya kule tek para gibi görünür; bunu kamera bilemez, uyarı da çıkmaz. Böyle durumda "Tek tek say" kullanılmalıdır.

- Görüntünün kenarında kesilen para eksik veya yanlış okunabilir; bütün paralar kadrajın içinde olmalıdır.
- 5 TL madeni para, tek bir gerçek 5 TL'nin görüntüleriyle öğretildi. İkinci bir gerçek 5 TL'yi masada 20 karenin 18'inde tanıdı. Lekeli, eski bir 1 TL'yi ise 2 karede 5 TL okudu.
- 5 TL eşikleri, yukarıdaki test fotoğraflarına da bakılarak seçildi; bambaşka ortamlarda hata biraz daha yüksek olabilir.
- 5, 10 ve 25 kuruş en çok karışan paralardır; paraları aralıklı dizip tepeden çekmek hatayı azaltır.
- Yalnız Android telefonda denendi.
