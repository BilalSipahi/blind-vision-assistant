# BlindVision / `ahmet-app` — Aşama 0 devir notu

Bu dosya, Claude Code'un (veya projeyi devralan birinin) sıfırdan keşif yapmadan devam etmesi içindir.
22 Aralık 2026 itibarıyla **hiçbir kaynak dosya değiştirilmedi**. Aşağıdaki bulgular kod okunarak çıkarıldı; derleme ve test çalıştırılmadı.

## Çalışma kuralları

1. **Her adımdan önce kullanıcıdan onay al.** Adım bitince dur, sonucu göster, onay bekle.
2. Kullanıcıyla Türkçe konuş. Uygulamanın tüm sesli metinleri Türkçe.
3. Yeni proje açma; `ahmet-app` içindeki mevcut dosyalar üzerinden ilerle.
4. Uyumluluk sorununu sürüm düşürerek değil, güncel API karşılığıyla çöz.
5. Push yapma. Commit için kullanıcıya sor.
6. YOLO, MiDaS ve para tanıma motorlarına (Kotlin `Native*Engine`) dokunma; zaten ayrı `Executor` iş parçacıklarında çalışıyorlar.

## Kesinleşen kararlar

- State management: Riverpod, **kademeli** geçiş (önce `ProviderScope`, sonra parça parça).
- iOS: cihaz ve Mac yok. Kod ve ayarlar yazılacak, "test edilmedi" diye işaretlenecek.
- Donanım: fiziksel prototip yok. Telefon kamerası ve simülasyonla ilerlenecek.
- Mod eşlemesi: Nesne + Detaylı Tarif → **Serbest Yürüyüş**, yeni → **Kayıp Eşya**, Para → **Para ve Ödeme**, Metin → **Market**.
- Jestler: sağa/sola kaydırma = mod, **çift dokunma = aktif modun kısa özeti**, üç dokunma = fener, uzun basma = sesli komut, yukarı = konum, aşağı = sustur/devam.

## Kullanıcı onayı bekleyen davranış değişiklikleri

Koda başlamadan önce bunları sor:

- Acil uyarı (`criticalObstacle`) devam eden konuşmayı kesecek; başka bir acil uyarıyı kesmeyecek. `audio_coordinator_test.dart` içindeki testler bugün tersini şart koşuyor ve güncellenmeli.
- Detaylı tarifin yaklaşık 5,5 saniyelik otomatik anlatımı kalkacak; çift dokunma veya "detaylı anlat" ile okunacak.
- İlaç/SKT ve metin okuma Market moduna taşınacak; "metin modu" ve "ilaç modu" komutları Market'e yönlenecek.
- Kayıp Eşya bu aşamada iskelet kalacak. Model çanta, şişe, bardak ve kutuyu tanıyor; anahtar, cüzdan, telefon ve gözlük sınıfları yok.

## Kodda bulunan hatalar

1. **Mikrofon kilidi (güvenlik riski).** `AudioCoordinator.endListening()` yalnızca nihai STT sonucu gelince, dinleme başlatılamayınca veya kullanıcı tekrar basınca çağrılıyor. `VoiceAssistantService` içindeki `onError` ve `onStatus` ise sadece kendi `_isListening` alanını sıfırlıyor. Konuşma algılanmazsa `_manualListeningLock` açık kalıyor ve sesli engel uyarıları susuyor.
2. **Kamera toparlanmıyor.** İzin sonradan ayarlardan verilirse `resumed` yalnızca `startStream()` çağırıyor; `_cameraController` null olduğu için hiçbir şey olmuyor.
3. **Sessiz hatalar.** `lib` içinde 47 adet `catch (_)` var. `_ttsInitialized` false ise `speak()` sessizce dönüyor.
4. `initialize()` ile çağrılan `_requestCorePermissions()` sonuçları hiç değerlendirilmiyor.

## Adımlar

### 0 — Başlangıç ölçümü
- `git status` temiz mi bak; değilse kullanıcıya sor. Mevcut dal: `ahmet/blindvision-app`.
- `git switch -c ahmet/asama0-iskelet`
- `ahmet-app` içinde `flutter --version`, `flutter pub get`, `flutter analyze`, `flutter test`. Mevcut hataları kaydet ki yenilerle karışmasın.

### 1 — Ses güvenilirliği
- Dinlemenin **her** bitişinde (sonuç, sessizlik, hata, iptal, zaman aşımı) kilidi tek noktadan ve yalnızca bir kez aç. Ek olarak bir emniyet zamanlayıcısı koy.
- Sonuç gelmediyse "Seni duyamadım" de.
- Acil uyarı önceliği (kullanılmayan `criticalInterruptCooldown` alanı hazır).
- Mikrofon açılış/kapanış için iki farklı earcon (`BinauralSynthesizer`). Açılış sesi STT başlamadan bitmeli.
- TTS yoksa bip + titreşim yedeği.
- Test: sessizlikten sonra engel uyarısı yeniden konuşuyor; acil uyarı normal konuşmayı kesiyor, acil uyarıyı kesmiyor.

### 2 — Modlar
- `app_mode.dart`: `freeWalk`, `lostItem`, `money`, `market` (0–3).
- `HapticService`: her moda ayrı titreşim örüntüsü; hata için ayrı örüntü. Her moda ayrı kısa ses.
- `voice_command_router.dart`: "yürüyüş modu", "kayıp eşya moduna geç", "para modu", "market modu". "En yakın market" navigasyon komutu olarak kalmalı.
- `vision_pipeline_service.dart` ve `blind_vision_home.dart` içindeki mod dallarını güncelle.
- `widget_test.dart` ve `voice_command_router_test.dart` eski mod adlarına bağlı.

### 3 — Hata kaydı, izinler, kamera
- `services/logging/`: seviyeli kayıt ve sınırlı boyutlu dosya. Görüntü, konuşma metni ve konum yazma.
- `services/permissions/`: her izin için sesli sorun + çözüm; kalıcı redde ayarları açma.
- `resumed` olayında izin ve kontrolcü denetimi, gerekirse yeniden başlatma. Çağrı ve ses odağı kesintileri (`audio_session`).

### 4 — Soyutlamalar
- `FrameSource`: ilk uygulama telefon kamerası, ikinci uygulama ESP32-CAM MJPEG iskeleti. Bugün `yolo_service` ve `ocr_vision_service` doğrudan `CameraImage` alıyor.
- `HardwareTriggerSource`: ses tuşu ve dokunma simülasyonu, BLE iskeleti. `firmware-esp32` bugün Klasik Bluetooth SPP kullanıyor; iOS için BLE gerekecek.
- `playDirectionalCue(azimuthDeg, distanceM, urgency)`: mevcut `SpatialAudioService` üzerine.
- OCR için `_yuv420ToNv21` bugün UI iş parçacığında çalışıyor; Isolate'e taşı.

### 5 — Riverpod ve ana ekranın bölünmesi
- `flutter_riverpod` 3.x. 1.769 satırlık `blind_vision_home.dart` dosyasını `features/modes/` altına parça parça taşı.
- Her taşımadan sonra testler geçmeli.

### 6 — Platform
- Android: kamera + mikrofon tipli ön plan servisi. Uygulama görünürken başlatılmalı.
- iOS: `Info.plist` içinde kamera, mikrofon, konuşma tanıma, konum ve Bluetooth açıklamaları **yok**; ekle. `UIBackgroundModes`: `audio`, `bluetooth-central`. iOS kilitliyken telefon kamerasını kullandırmaz; bunu belgele.

### 7 — Erişilebilirlik ve kabul
- TalkBack açıkken tek parmak kaydırma ekran okuyucuya gider; mod değişimi için `CustomSemanticsAction` ekle.
- Koyu tema + yüksek kontrastlı yeşil/neon vurgu, büyük yazı.
- `docs/` altında mod geçişi doğrulama kontrol listesi.

## Kabul ölçütü

Kullanıcı ekrana bakmadan uygulamayı açabilmeli, 4 mod arasında kaydırma, sesli komut ve donanım simülasyonuyla geçebilmeli, her geçişte farklı titreşim ve sesli onay almalı. Kamera ve mikrofon kilitlenmemeli, hiçbir hata sessiz kalmamalı.
