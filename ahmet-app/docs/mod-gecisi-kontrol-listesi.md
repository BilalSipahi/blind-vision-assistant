# Mod geçişi ve erişilebilirlik — doğrulama kontrol listesi (Aşama 0, Adım 7)

Amaç (devir notundaki kabul ölçütü): kullanıcı **ekrana bakmadan** uygulamayı
açabilmeli; 4 mod arasında **kaydırma, sesli komut ve donanım** ile geçebilmeli;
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

Her darbe 0,2 sn, aralar 0,35 sn: darbeler ekrana bakmadan 1, 2, 3, 4 diye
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

## 2. Kaydırma ile geçiş (TalkBack kapalı)

- [ ] Sola kaydırma: sonraki mod (0 → 1 → 2 → 3 → 0). Her geçişte tablodaki titreşim
      ve sesli onay geliyor.
- [ ] Sağa kaydırma: önceki mod (0 → 3 → 2 → 1 → 0).
- [ ] Yavaş/kısa kaydırma mod değiştirmiyor (yanlışlıkla geçiş yok).
- [ ] İki kez dokunma: aktif modun kısa özeti okunuyor.
- [ ] Üç kez dokunma: fener soruluyor / açılıyor / kapanıyor.
- [ ] Uzun basma: dinleme açılıyor; ikinci basışta veya sessizlikte kapanıyor.
- [ ] Yukarı kaydırma: konum okunuyor. Aşağı kaydırma: sustur / devam.
- [ ] Hızlı art arda 4 kaydırma: sesler üst üste binmiyor, son modun onayı duyuluyor.

## 3. Sesli komut ile geçiş

Uzun bas, sonra söyle:

- [ ] "Yürüyüş moduna geç" → Serbest Yürüyüş
- [ ] "Kayıp eşya modu" → Kayıp Eşya
- [ ] "Para moduna geç" / "Ödeme modu" → Para ve Ödeme
- [ ] "Market modu" / "Metin modu" / "İlaç modu" → Market
- [ ] Tek kelime yetiyor: "Para", "Ödeme", "Alışveriş", "Markete geç".
- [ ] "Beni en yakın markete götür" mod değiştirmiyor, yol tarifi açıyor.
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
- [ ] Alt sekmelerdeki 4 mod düğmesi ve "Şimdi Oku", "Sesli Asistan", "Son anonsu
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

Masaya bir bardak (veya şişe, çanta, kutu) koy, 1–2 metreden dene.

- [ ] Uzun bas, "bardağımı bul" de: "Bardak arıyorum. Telefonu göğsünün önünde dik
      tut, yavaşça sağa sola çevir." deniyor; başka moddaysan Kayıp Eşya açılıyor.
- [ ] Telefonu yavaşça çevir: bardak görününce "Bardak görüldü. Solda, biraz
      aşağıda, … metre." deniyor; kısa titreşimler başlıyor.
- [ ] Bardağa yaklaştıkça titreşimler sıklaşıyor (uzakta ~saniyede 1, çok yakında
      saniyede 5–6).
- [ ] Bardak ortada ve çok yakınken "Bardak tam önünde, çok yakın. Elini uzat."
      deniyor ve arama bitiyor (titreşim duruyor).
- [ ] Bardağı kameradan çıkar: "Bardak kayboldu. Telefonu yavaşça geri çevir."
- [ ] Bardak yokken ara, 30 sn bekle: "Bardak görünmedi. Başka bir yerde deneyelim."
- [ ] Arama sürerken "aramayı durdur" de: "Arama durduruldu." Arama yokken: "Şu an
      aranan bir eşya yok."
- [ ] "Anahtarımı bul": henüz tanıyamadığını ve neleri bulabildiğini söylüyor.
- [ ] Arama sırasında önüne yakın bir engel çıkınca acil uyarı önce söyleniyor,
      arama titreşimi o anda susuyor.
- [ ] Her eşya için 10 denemede kaçında bulduğunu not al: çanta __ şişe __
      bardak __ kutu __ (hedef: 10'da 8).

## Otomatik testlerin kapsadıkları

`flutter test` şunları her çalıştırmada doğrular (cihaz gerekmez):

- Ekran okuyucu eylemleri ve Türkçe adları, eylemle mod değişimi, ekran okuyucuda
  tek dokunuşla özet (`test/accessibility_test.dart`).
- Android dokunma hedefi (48 dp), etiketli hedef ve metin kontrastı kuralları.
- 1,3x ve 2x yazı büyütmede 4 modda taşma olmaması.
- Tema renklerinin kontrast oranları (metin 7:1, kenarlık 3:1).
- Mod titreşim örüntüleri, sesli komut eşlemesi, donanım benzetimi
  (`test/mode_feedback_test.dart`, `test/sources_and_cues_test.dart`).

Bunlar **gerçek titreşimi, gerçek TalkBack'i ve kamerayı denemez**; yukarıdaki
elle yapılan maddeler bu yüzden gerekli.
