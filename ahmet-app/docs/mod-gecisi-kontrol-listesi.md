# Mod geçişi ve erişilebilirlik — doğrulama kontrol listesi (Aşama 0, Adım 7)

Amaç (devir notundaki kabul ölçütü): kullanıcı **ekrana bakmadan** uygulamayı
açabilmeli; 5 mod arasında **kaydırma, sesli komut ve donanım** ile geçebilmeli;
her geçişte **farklı titreşim ve sesli onay** almalı. Kamera ve mikrofon
kilitlenmemeli, hiçbir hata sessiz kalmamalı.

Her maddeyi gerçek bir Android telefonda, ekrana bakmadan (telefon cepte veya
ekran ters çevrilmiş) dene. Sonucu `[x]` ile işaretle; sorun varsa altına not düş.

Cihaz: ______  Android sürümü: ______  Tarih: ______  Deneyen: ______

## Mod tablosu (beklenen)

| Sıra | Mod | Titreşim | Sesli onay başı |
|---|---|---|---|
| 0 | Serbest Yürüyüş | 1 darbe | "Serbest yürüyüş modu…" |
| 1 | Kayıp Eşya | 2 darbe | "Kayıp eşya modu…" |
| 2 | Para ve Ödeme | 3 darbe | "Para ve ödeme modu…" |
| 3 | Market | 4 darbe | "Market modu…" |
| 4 | Hatırlatıcı | 5 darbe | "Hatırlatıcı modu…" |

Her darbe 0,2 sn, aralar 0,35 sn: darbeler ekrana bakmadan 1, 2, 3, 4, 5 diye
sayılabilmeli. Hata titreşimi (iki çok kısa + bir uzun) mod titreşimlerinden
ayırt edilebilmeli.

- [ ] Telefonun "dokunma geri bildirimi" ayarı kapalıyken de titreşim geliyor.
- [ ] Ön plan servisi çalışırken (bildirim görünüyor) ekran normal süresinde
      kararıyor ve uyarılar sürüyor.
- [ ] Ön plan servisi yokken (bildirimden "Durdur" sonrası) uygulama açıkken
      ekran kararmıyor.

## 1. Açılış

- [ ] Uygulama simgesinden açılınca izin soruları geliyor; reddedilen her izin
      için sorun ve çözüm Türkçe söyleniyor.
- [ ] İzinler verilince "Serbest yürüyüş modu" duyuruluyor.
- [ ] Bildirim çubuğunda "BlindVision sesli rehberlik açık" görünüyor (Android 13+:
      bildirim izni verildiyse).

## 2. Dokunma ve kaydırma ile geçiş (TalkBack kapalı)

- [ ] Kamera ekranına bir kez dokunma: sonraki mod (0 → 1 → 2 → 3 → 4 → 0); titreşim ve
      modun adı geliyor.
- [ ] Sola kaydırma: sonraki mod (0 → 1 → 2 → 3 → 4 → 0). Her geçişte tablodaki titreşim
      ve sesli onay geliyor.
- [ ] Sağa kaydırma: önceki mod (0 → 4 → 3 → 2 → 1 → 0).
- [ ] Yavaş/kısa kaydırma mod değiştirmiyor (yanlışlıkla geçiş yok).
- [ ] İki kez dokunma: aktif modun kısa özeti okunuyor, mod değişmiyor.
- [ ] Üç kez dokunma: fener soruluyor / açılıyor / kapanıyor.
- [ ] Uzun basma: yükselen iki notalı "dinliyorum" sesi **hemen** duyuluyor ve
      dinleme açılıyor; ikinci basışta, bir kez dokununca veya sessizlikte kapanıyor.
- [ ] Sesi duyduktan 3-4 saniye sonra konuşmaya başlayınca da komut anlaşılıyor.
- [ ] Mod değişince moda özgü kısa ses duyuluyor, mod adı gecikmeden söyleniyor.
- [ ] Yürüyüş, Kayıp Eşya, Hatırlatıcı: yukarı kaydırma konumu okuyor, aşağı kaydırma susturuyor / açıyor.
- [ ] Para ve Market: yukarı / aşağı kaydırma alt işlevi değiştirip adını söylüyor, mod değişmiyor.
- [ ] Ses kısma tuşu: kısa basma (bırakınca) dinlemeyi açıyor; basılı tutma konuşmayı, aramayı veya saymayı durduruyor.
- [ ] Hızlı kaydırıp Yürüyüş'e dönünce engel uyarıları birkaç saniye içinde yeniden başlıyor.
- [ ] Hızlı art arda 4 kaydırma: sesler üst üste binmiyor, son modun onayı duyuluyor.

## 3. Sesli komut ile geçiş

Uzun bas, sonra söyle:

- [ ] "Yürüyüş moduna geç" → Serbest Yürüyüş
- [ ] "Kayıp eşya modu" → Kayıp Eşya
- [ ] "Para moduna geç" / "Ödeme modu" → Para ve Ödeme
- [ ] "Market modu" / "Metin modu" / "İlaç modu" → Market
- [ ] "Hatırlatıcı" / "Hatırlatma modu" → Hatırlatıcı
- [ ] Tek kelime yetiyor: "Yürüyüş", "Eşya", "Para", "Ödeme", "Alışveriş", "Markete geç".
- [ ] Gündelik ifadeler: "Para sayma", "paramı say", "yürümek istiyorum", "eşya bul", "yazı oku".
- [ ] "Sonraki mod" / "mod değiştir" sıradaki moda geçiyor.
- [ ] "Önceki mod" sıraya bakmadan en son açık olan moda dönüyor; tekrar söyleyince
      iki mod arasında gidip geliyor. (Sağa kaydırma sırayla gezmeye devam ediyor.)
- [ ] "Beni en yakın markete götür" mod değiştirmiyor, yol tarifi açıyor.
- [ ] Beş komut arka arkaya, her birinin cevabı bitmeden basılarak veriliyor; hepsi anlaşılıyor.
- [ ] "Hangi moddayım?" → "Şu an … modundasın."
- [ ] "Paragraf", "paraşüt" gibi kelimeler para modunu açmıyor.
- [ ] "Çantam nerede", "şişem kayboldu", yalnızca "bardak" → arama başlıyor;
      "anahtarım nerede" → henüz tanıyamadığını söylüyor.
- [ ] Anlaşılmayan komutta hata titreşimi ve "tekrar sorar mısın" geliyor.
- [ ] Komut sonrası mikrofon serbest kalıyor (ikinci komut sorunsuz dinleniyor).

## 4. Donanım ile geçiş

Fiziksel prototip yok; aşağıdakiler telefonun kendi tuşlarıyla denenir.

- [ ] Ses kısma tuşu (veya kulaklık düğmesi): Bas-Konuş.
- [ ] Ses açma tuşu: aktif modun özeti.
- [ ] Ekran kilitliyken ses tuşları **çalışmıyor** (bilinen sınırlama, `platform.md`).
- [ ] Sonraki / önceki mod donanım komutları ve BLE düğme şu an yalnızca otomatik
      testlerde benzetimle doğrulanıyor (`simulateHardwareTrigger`); uygulamada
      benzetim düğmesi yok.

## 5. TalkBack açıkken

Ayarlar → Erişilebilirlik → TalkBack'i aç.

- [ ] Kamera alanına dokununca "BlindVision kamera alanı. Aktif mod: …" ve
      ipucu okunuyor.
- [ ] İki kez dokunma: mod özeti (tek seferde; iki kez çalışmıyor).
- [ ] İki kez dokunup basılı tutma: sesli komut.
- [ ] Eylemler menüsü (TalkBack: üç parmakla dokunma veya yukarı-sağ "L" jesti)
      şunları gösteriyor: Sonraki mod, Önceki mod, Mod özetini oku, Sesli komut,
      Neredeyim, Sustur veya devam et, Feneri aç veya kapat.
- [ ] "Sonraki mod" / "Önceki mod" mod değiştiriyor; titreşim ve sesli onay geliyor.
- [ ] Alt sekmelerdeki 5 mod düğmesi ve "Şimdi Oku", "Sesli Asistan", "Son anonsu
      tekrarla", "Sesi kapat / aç" düğmeleri adlarıyla okunuyor.
- [ ] TalkBack açıkken uygulama kendi sesiyle (TTS) konuşmuyor; mod onayı, özet,
      engel uyarısı ve komut cevapları TalkBack'in sesiyle, TalkBack hızında okunuyor.
      İki ses üst üste binmiyor.
- [ ] Aynı uyarı art arda gelince TalkBack onu yeniden okuyor.
- [ ] Acil uyarı, okunmakta olan mod onayının hemen ardından geliyor mu, yoksa geç mi
      kalıyor? (TalkBack canlı bölgeyi sıraya alır; gecikme varsa not düş.)
- [ ] TalkBack kapatılınca uygulama kendi sesiyle konuşmaya geri dönüyor.

## 6. Görme kalıntısı olan kullanıcı

- [ ] Koyu zemin, neon yeşil vurgu ve mod renkleri güneş altında okunabiliyor.
- [ ] Ayarlar → Ekran → Yazı tipi boyutu **en büyük** iken ana ekranda kesik veya
      üst üste binen yazı yok (otomatik test: 1,3x ve 2x).
- [ ] Acil uyarıda kırmızı çerçeve ve dinlerken sarı çerçeve belirgin.

## 7. Kamera, mikrofon, hatalar

- [ ] Ekran kilitlenip açılınca kamera kendiliğinden geri geliyor.
- [ ] Ekran kilitliyken engel uyarıları sürüyor (ön plan servisi); bildirimden
      "Durdur" deyince "Arka plan rehberliği durduruldu" deniyor.
- [ ] Telefon araması gelince sesler duruyor, bitince "Sesli rehberlik devam ediyor".
- [ ] Kamera başka bir uygulamada açıkken BlindVision'a dönünce sorun söyleniyor.
- [ ] Hata kaydı (uygulama destek klasöründe `logs/app.log`) her hatayı içeriyor;
      sessiz kalan hata yok.

## 8. Kayıp eşya araması

Masaya bir bardak (veya şişe, çanta, kutu) koy, 1–2 metreden dene. COCO
modeli yüklenince kumanda, telefon, kitap da; VLM sunucusu bağlıyken anahtar,
gözlük, şarj aleti, ilaç kutusu, kulaklık da aynı maddelerle denenir.

- [ ] Uzun bas, "bardağımı bul" de: "Bardak arıyorum. Telefonu göğsünün önünde dik
      tut, yavaşça sağa sola çevir." deniyor; başka moddaysan Kayıp Eşya açılıyor.
- [ ] Telefonu yavaşça çevir: bardak birkaç karede görülünce "Bardak görüldü.
      Biraz sola, yaklaşık 1 metre." deniyor; kısa titreşim ve kulaklıkta yönü
      gösteren bip başlıyor.
- [ ] Konuşma seyrek: yön değişince en erken ~2 sn, değişmezse ~5–6 sn'de bir.
      Arada yalnızca bip ve titreşim var.
- [ ] Bardağa yaklaştıkça bip ve titreşim sıklaşıyor (2 m'de ~saniyede 1, kol
      boyunda saniyede 6–7). Kulaklıkta bip bardağın olduğu taraftan geliyor.
- [ ] Bardak ortada ve çok yakınken beklemeden "Bardak tam önünde, bir kol boyu
      mesafede. Elini uzat." deniyor, belirgin uzun titreşim geliyor, arama bitiyor.
- [ ] Bulduktan sonra başka eşyaya kendiliğinden geçmiyor; "aramaya devam et"
      deyince aynı eşyayı yeniden arıyor.
- [ ] Bardağı sağdan kameradan çıkar: "Az önce sağdaydı, telefonu biraz sağa çevir."
- [ ] Arama sürerken "tekrar et" de (ya da üstteki Tekrarla düğmesi): güncel yön
      ve mesafe hemen söyleniyor.
- [ ] Bardak yokken ara, 30 sn bekle: "Bardak görünmedi. Başka bir yerde deneyelim."
      (Modelde olmayan eşyalarda 45 sn.)
- [ ] Arama sürerken "aramayı durdur" de: "Arama durduruldu." Arama yokken: "Şu an
      aranan bir eşya yok."
- [ ] VLM sunucusu yokken "anahtarımı bul": "Bu eşya çevrimdışı listede yok. Yerel
      sunucu veya akıllı tarama bağlantısı sağlandığında arayabilirim."
- [ ] "Mavi kupa nerede?": masada beyaz ve mavi bardak varken mavisine yönlendiriyor.
- [ ] Sunucu bağlıyken bilgisayarın Wi-Fi'ını kes: uygulama donmuyor, bağlantının
      koptuğunu bir kez söylüyor; modeldeki eşyada yerel modelle sürüyor.
- [ ] Karanlık odada VLM araması: "var" demek yerine "Ortam çok karanlık…" uyarısı.
- [ ] Arama sırasında önüne yakın bir engel çıkınca acil uyarı önce söyleniyor,
      arama bip ve titreşimi o anda susuyor.
- [ ] 10 denemelik karma setin sonucunu test kayıt modülüyle tut (hedef: 10'da 8).

## 9. İlaç hatırlatıcı

Gerçek ilaç yerine deneme adı kullan. Alarmı beklememek için birkaç dakika sonra
biten bir aralık söyle (ör. saat 15:03 iken "öğle 14:00 ile 15:06 arası deneme").

- [ ] "Sabah 8 ile 10 arası aspirin": vakit, ilaç ve saat geri okunuyor.
- [ ] "Akşam" → "Hangi ilacı?" soruluyor; ilaç adı söylenince kaydediliyor.
- [ ] "İlaçlarım neler" ve iki kez dokunma: üç vaktin durumu okunuyor.
- [ ] "İlaçlarımı listele" → sabah, öğle, akşam soruluyor; "sabah" deyince ilaçlar
      numarayla okunuyor.
- [ ] Listeden sonra "deneme 8 ile 10 arası": yalnızca o ilacın saati değişiyor.
- [ ] Listeden sonra "ikinciyi sil": yalnızca listelenen vaktin ikinci ilacı siliniyor.
- [ ] "Denemeyi akşama al": ilaç sabahtan çıkıp akşama geçiyor.
- [ ] Aynı vakitte saatleri farklı iki ilaç: alarm her biri için kendi saatinde çalıyor.
- [ ] Aralık bitince "içtim" denmediyse alarm çalıyor: **uygulama açıkken**.
- [ ] Aynısı uygulama son uygulamalardan kaydırılıp kapatılmışken ve ekran kilitliyken.
- [ ] Aynısı telefon yeniden başlatılıp uygulama hiç açılmadan.
- [ ] Telefon sessizdeyken de duyuluyor (alarm ses düzeyi açıksa).
- [ ] Kilitli ekranda bir kez dokunma susturuyor, 10 dakika sonra tekrar çalıyor (toplam 3 kez).
- [ ] Kilitli ekranda 2 saniye basılı tutma içildi olarak kaydediyor ve bunu söylüyor.
- [ ] Alarm çalarken uzun basınca ses kesiliyor, "içtim" anlaşılıyor.
- [ ] "İçtim" dendiyse o gün alarm çalmıyor; ertesi gün yeniden çalıyor.
- [ ] "Sabah ilacımı içtim mi?" yalnızca durumu söylüyor, işaretlemiyor.
- [ ] Yürüyüş modunda alarm çalarken yakın engel uyarısı duyuluyor.

## Otomatik testlerin kapsadıkları

`flutter test` şunları her çalıştırmada doğrular (cihaz gerekmez):

- Ekran okuyucu eylemleri ve Türkçe adları, eylemle mod değişimi, ekran okuyucuda
  tek dokunuşla özet (`test/accessibility_test.dart`).
- Android dokunma hedefi (48 dp), etiketli hedef ve metin kontrastı kuralları.
- 1,3x ve 2x yazı büyütmede 5 modda taşma olmaması.
- Tema renklerinin kontrast oranları (metin 7:1, kenarlık 3:1).
- Mod titreşim örüntüleri, sesli komut eşlemesi, donanım benzetimi
  (`test/mode_feedback_test.dart`, `test/sources_and_cues_test.dart`).

Bunlar **gerçek titreşimi, gerçek TalkBack'i ve kamerayı denemez**; yukarıdaki
elle yapılan maddeler bu yüzden gerekli.
