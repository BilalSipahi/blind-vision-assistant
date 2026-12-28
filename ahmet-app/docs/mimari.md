# Mimari Harita

Bütünleşik şartnamedeki adların koddaki karşılıkları, girdi haritası ve duman testi. Dosyalar şartnamedeki klasör ağacına topluca taşınmadı: çalışan akışı riske atıp yalnızca adları değiştirmiş olurdu. Yeni parçalar şartnamedeki yerlerine kondu.

## Ortak çekirdekler

| Şartname | Kod |
|---|---|
| `ModeLifecycleManager` | `core/coordination/mode_lifecycle_manager.dart`; hatlar `services/vision/vision_pipeline_service.dart` sonunda |
| `AudioHapticCoordinator` | `services/audio/audio_coordinator.dart` (ses), `services/audio/haptic_service.dart` (titreşim) |
| `InputArbitrationRegistry` | `core/coordination/input_arbitration.dart` |
| Paylaşılan arayüzler | `core/contracts/contracts.dart` (hepsi tek yerden dışa açılır) |
| `Vl53l1xAdapter` | `features/lost_item/domain/distance_source.dart`; UUID'ler donanım ekibinden bekleniyor, uydurulmadı |
| `TestMode` | `features/user_study/` |

## Bellekte aynı anda tek ağır model

| Mod | Model |
|---|---|
| Yürüyüş | BV40 (416) + MiDaS derinlik |
| Kayıp Eşya | yolo11n COCO (640) + MiDaS derinlik; istenirse yerel VLM |
| Para | `para_tanima`; açılamazsa eski Kotlin motoru |
| Market | model yok: barkod okuyucu + yazı okuyucu; istenirse yerel VLM |
| Hatırlatıcı | model yok |

Şartnameden bilinçli ayrılıklar:
- **MiDaS, Kayıp Eşya'da da açık.** Eşya ararken yürünür; kapatılırsa merdiven ve boşluk uyarısı tamamen kesilirdi.
- **Hatırlatıcı beşinci mod olarak duruyor.** Ekip arkadaşının çalışan modu, şartnamede geçmese de silinmedi.
- **Madeni para açık, tutar sesli.** Şartname ikisini de kapalı istiyordu; proje sahibi 26 Aralık 2026'da varsayılanı böyle seçti. "Madeni paraları kapat" ve "gizli modu aç" ile değişir.

Para ve Market'te "önümde ne var" gibi bir soru gelirse yürüyüş modeli kısa süreliğine yüklenir, son kare çözümlenir ve bırakılır.

## Öncelikler

| Şartname | Kod | Ne keser? |
|---|---|---|
| P0 acil güvenlik | `criticalObstacle` | Her konuşmayı; mikrofon dinlerken titreşim ve sonar sürer |
| P1 kritik sonuç | `criticalResult`: eşya bulundu, alerjen, para tutarı | Acil uyarı dışında her şeyi |
| P2 kullanıcı etkileşimi | `userInteraction` | Her konuşmayı: kullanıcı kendisi istedi |
| P3 yönlendirme | `normalAnnouncement` | Hiçbir şeyi |
| P4 mekansal ses | `sonar` | Hiçbir şeyi; konuşma varken susar |

## Girdi haritası

| Giriş | Yürüyüş, Kayıp Eşya, Hatırlatıcı | Para, Market |
|---|---|---|
| Bir dokunma, sola kaydırma | Sonraki mod | Sonraki mod |
| Sağa kaydırma | Önceki mod | Önceki mod |
| İki dokunma, ses açma tuşu | Mod özeti | Mod özeti |
| Üç dokunma | Fener | Fener |
| Uzun basma, ses kısma tuşu | Bas-Konuş | Bas-Konuş |
| Ses kısma tuşunu basılı tutma | Durdur | Durdur |
| Yukarı kaydırma | Konum | Sonraki alt işlev |
| Aşağı kaydırma | Sustur / devam | Önceki alt işlev |

Para ekranında kameranın altında toplam paneli durur (`features/money/presentation/money_panel.dart`): görünen paraların toplamı, dökümü ve "Tek tek say", "Geri al", "Bitir" düğmeleri. İlk okunan kare "OKUNUYOR…" diye hemen görünür; söylenmesi için iki karede doğrulanması gerekir. Tek tek saymada masa boşaltılmadan yanına konan para yalnızca kendisi kadar eklenir. "Paraları topla" ve "saymaya başla" da aynı işi yapar.

Para: tek okuma → toplam sayma → fiş ve POS. Market: ürün tarama → tarih ve alerjen → fiyat etiketi → sepet ve liste.

Sesli komutta önce fener, "dur", arama ve tekrar komutları; sonra gizlilik ve para; sonra market; en son mod adları ve serbest soru denenir (`core/engines/voice_command_router.dart`).

## Sesli komut akışı

1. Basış (uzun basma, ses kısma tuşu veya "Sesli Asistan") anında titreşir. Titreşim hiçbir şeyi beklemez.
2. Sesler susar, iki notalı açılış sesi biter, mikrofon açılır. Cevap vermeyen ses çalar veya TTS 0,8 saniyeden uzun beklenmez.
3. Telefon Türkçeyi kendi içinde tanıyamıyorsa bir kez izin sorulur: "Sesin internetteki konuşma hizmetine gidecek…". Bu cümle duyulduktan sonraki basış hem izin verir hem dinlemeye başlar.
4. Android "bitti" bildirimini hatadan ve geç gelen sonuçtan önce gönderir. Bu yüzden oturum en çok 2 saniye bekler (`voice_assistant_service.dart`).
5. Tanıyıcı meşgulse bir kez sessizce yeniden denenir. İnternet yok, mikrofon izni yok ve duyulmadı ayrı cümlelerle söylenir.

Kulaklık takılıyken de komut telefonun mikrofonundan duyulur; kulaklık görüşme moduna geçerse 3B ses bozulurdu.

Arızada `adb logcat -s flutter` kayıtlarına bakın: "Sesli komut: basıldı", "Dinleme bitti: …" ve hata kodu release sürümünde de görünür. Söylenen cümle yazılmaz.

## Duman testi (telefonda, 5 dakika)

- [ ] Uygulama açılıyor, "Serbest yürüyüş modu" deniyor, sandalyeye yaklaşınca uyarı geliyor.
- [ ] Beş mod arasında iki tur: her geçişte ses ve titreşim var, kamera görüntüsü donmuyor.
- [ ] Yürüyüş'e dönünce uyarılar yeniden başlıyor.
- [ ] Kayıp Eşya: "Kumandayı bul" ve "Kutuyu bul" ikisi de aranıyor.
- [ ] Para: 50 TL ve bir madeni para sesli söyleniyor. "Gizli modu aç" deyince 50 TL, kulaklık yokken "bir uzun bir kısa" titreşimle bildiriliyor; "sesli söyle" ile geri dönülüyor.
- [ ] Para: yukarı kaydırınca sayma, bir daha kaydırınca fiş okuma açılıyor.
- [ ] Para: 100 ve 50 TL yan yana konunca panelde "150 lira" yazıyor. "Tek tek say" deyip ikisi sırayla gösterilince ya da yan yana konunca toplam 150'ye çıkıyor, "Bitir" sonucu söylüyor.
- [ ] Market: barkod okunuyor, yukarı kaydırma alt işlevi söylüyor.
- [ ] Bluetooth kulaklık bağlıyken telefon yumuşak bir yere bırakılınca bulucu ses kulaklıktan değil telefonun hoparlöründen geliyor, ele alınca susuyor.
- [ ] Ekran kilitlenip açılınca ve telefon çağrısından sonra ses ve kamera geri geliyor.
- [ ] "Dur" ve basılı tutulan ses kısma tuşu konuşmayı kesiyor.
- [ ] Sesli komut: uzun basınca ve ses kısma tuşuna basınca hemen titriyor, sonra iki notalı ses geliyor. Cevap bitmeden yeniden basınca da dinliyor.
- [ ] İnternet kapalıyken sesli komut ya çalışıyor ya da internet olmadığını söylüyor; "seni duyamadım" demiyor.
