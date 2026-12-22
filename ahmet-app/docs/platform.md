# BlindVision — Platform notları (Aşama 0, Adım 6)

## Android: ekran kapalıyken rehberlik

Android, ekran kilitlenince veya başka uygulamaya geçilince kamerayı ve
mikrofonu yalnızca **görünür bir ön plan servisi** varsa kullandırır. Bu yüzden
`GuidanceForegroundService` (Kotlin) eklendi.

| Durum | Davranış |
|---|---|
| Uygulama açılır, kamera/mikrofon izni var | Servis başlar; bildirim: "BlindVision sesli rehberlik açık" |
| Ekran kilitlenir / başka uygulamaya geçilir, servis çalışıyor | Kamera, engel uyarıları, titreşim ve çağrı algılama **sürer**. Açık sesli komut dinlemesi kapatılır. |
| Ekran kilitlenir, servis çalışmıyor (izin yok, sistem reddetti) | Eskisi gibi: kamera bırakılır, sesler susar. |
| Bildirimde **Durdur** | Servis kapanır. Arka plandaysa "Arka plan rehberliği durduruldu" denir, kamera bırakılır. Bu oturumda servis yeniden başlatılmaz. |
| Uygulama son uygulamalardan kaydırılır veya geri tuşuyla kapatılır | Servis kapanır. |

Kurallar ve sınırlamalar:

- **Android 14+:** `camera` ve `microphone` tipli servis yalnızca uygulama
  görünürken ve ilgili izin verilmişken başlatılabilir. Servis bu yüzden açılışta
  ve uygulamaya her dönüşte, yalnızca **izni verilmiş türlerle** başlatılır.
  Sistem reddederse uygulama çökmez; kayda uyarı düşer ve arka planda eski
  davranış geçerli olur.
- **Android 13+:** Bildirim izni (`POST_NOTIFICATIONS`) verilmezse servis yine
  çalışır, ama bildirim ve "Durdur" düğmesi bildirim çubuğunda görünmez. İzin
  açılışta istenir; verilmezse sesli olarak açıklanır.
- Ekran kilitliyken **ses tuşu Bas-Konuş çalışmaz** (tuş olayları kilit
  ekranındaki etkinliğe gelmez). Sesli komut için ekranı açmak gerekir.
- Ekranı açık tutma: servis **çalışmıyorsa** (izin yok, sistem reddetti veya
  kullanıcı bildirimden durdurdu) uygulama açıkken ekran kararmaz; aksi halde
  ekran kararınca Android kamerayı kapatır ve kullanıcı fark etmez. Servis
  çalışıyorsa ekran normal süresinde kararır: kamera sürer, cepteyken yanlış
  dokunma ve pil tüketimi azalır.
- Pil: arka planda kamera ve yapay zeka çalışmaya devam eder. Uzun yürüyüşlerde
  pil tüketimi gerçek cihazda ölçülmeli.
- Durum: **Android cihazda henüz denenmedi.** `flutter build apk --debug` ile
  derlendi.

## iOS

**Mac ve iOS cihaz olmadığı için hiçbiri test edilmedi.**

- `Info.plist` içine kamera, mikrofon, konuşma tanıma, konum ve Bluetooth izin
  açıklamaları (Türkçe) eklendi. Bunlar olmadan iOS izni hiç sormaz ve izin
  istendiği anda uygulamayı kapatır.
- `UIBackgroundModes`: `audio` (kilitlenince başlamış konuşma ve uyarılar
  kesilmesin), `bluetooth-central` (BLE düğme ve sensör bağlantısı kopmasın).
- **iOS, kilitliyken veya uygulama arka plandayken telefon kamerasını
  kullandırmaz.** Android'deki ön plan servisinin karşılığı yoktur; engel
  tanıma yalnızca uygulama açık ve ekran açıkken çalışır. Arka plana geçince
  kamera bırakılır.
- `permission_handler` bu projede Swift Package Manager ile derleniyor ve hangi
  izinlerin etkin olacağını `Info.plist` anahtarlarından okuyor. Uygulama
  `flutter build ios` / `flutter run` yerine doğrudan Xcode.app'ten
  derlenecekse, paketin `Info.plist`'i bulabilmesi için:

  ```sh
  launchctl setenv PERMISSION_HANDLER_INFO_PLIST "$PWD/ios/Runner/Info.plist"
  rm -rf ~/Library/Developer/Xcode/DerivedData
  ```

- Bildirim izni iOS'ta istenmez (ön plan servisi yok).
- Uygulama açıkken ekran kararmaz (`isIdleTimerDisabled`), çünkü iOS'ta ekran
  kilitlenince kamera durur. Cepte yanlış dokunma riski cihazda denenmeli.

## Mac'te ilk denemede kontrol edilecekler

1. İlk açılışta kamera, mikrofon, konuşma tanıma, konum ve Bluetooth izinleri
   Türkçe açıklamalarla soruluyor mu?
2. İzin reddedilince sesli açıklama geliyor mu, "ayarları aç" çalışıyor mu?
3. Ekran kilitlenince başlamış konuşma tamamlanıyor mu?
4. Telefon görüşmesinde sesler duruyor, görüşme bitince "Sesli rehberlik devam
   ediyor" deniyor mu?
