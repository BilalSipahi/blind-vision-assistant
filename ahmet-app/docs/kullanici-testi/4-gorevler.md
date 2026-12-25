# Görev Senaryoları ve Gözlem Kâğıdı (TASLAK)

Önce [2-guvenlik-ve-kvkk.md](2-guvenlik-ve-kvkk.md) içindeki telefon ve oda listeleri tamamlanır.

## Ortak kurallar

- Tırnak içi metni aynen okuyun. **Komut söylemeyin, hedefi söyleyin.** Katılımcının kendi cümlesi anlaşılıyor mu, ölçtüğümüz şeylerden biri bu.
- Süre, metnin okunması bitince başlar. Katılımcı "tamam" deyince ya da süre sınırında biter.
- Her görev bitince iki kısa soru sorulur: zorluk ve yorgunluk ([5-anket-ve-gorusme.md](5-anket-ve-gorusme.md), A bölümü).
- Katılımcı sorarsa önce "Siz ne yapardınız?" deyin. Hâlâ takılıyorsa yardım basamağına geçin.

**Yardım basamakları** (her biri bir yardım sayılır):

| Düzey | Ne yaparsınız? |
|---|---|
| 1 | Görevi tekrar okursunuz |
| 2 | İpucu verirsiniz: "Uygulamaya sorabilirsiniz" |
| 3 | Ne yapacağını söylersiniz |
| 4 | Siz yaparsınız. Görev "tamamlanamadı" sayılır |

**Sonuç:** 2 = yardımsız tamamladı, 1 = yardımla tamamladı, 0 = tamamlanamadı. Tezde 1 ve 2 ayrı ayrı verilir, birleştirilip tek başarı oranı yapılmaz.

**Yeniden deneme:** aynı amaç için komutun ya da hareketin tekrarlanması.

**Kritik hata:** uygulamanın yanlış tutar, tarih, alerjen ya da ürün söylemesi veya yanlış eşyaya "Elini uzat" demesi. "Okuyamadım" demesi hata değil, güvenli rettir; ayrı yazılır.

### Test Modu nasıl kullanılır?

1. Yönetici uzun basıp "Test modu" der, katılımcı kodunu seçer.
2. Görevin metnini okur, listeden görevi seçer. Sayfa kapanır, süre başlar, telefonu katılımcıya verir.
3. Görev bitince telefonu alır, sağ üstteki sarı durdurma düğmesine basar. Süre o an durur.
4. Sonucu, yardım, kritik hata ve güvenli ret sayılarını girip kaydeder.

Uygulama mod geçişini, komut sayısını, yinelenen komutu ve cevap gecikmesini kendisi sayar. Söylenen cümleler, ses ve görüntü kaydedilmez.

**Kronometre asıl kayıttır, Test Modu onu doğrular.** Telefonun elden ele geçmesi süreye bir iki saniye ekler. Görev 0A uygulama kapalıyken başladığı için yalnızca kronometreyle ölçülür.

### Görev sırası

Yorgunluk ve alışma hep aynı göreve yüklenmesin diye sıra koda göre değişir. Görev 0 her zaman başta.

| Kod | Sıra | Para üstü (2C) |
|---|---|---|
| K1 | 1, 2, 3 | eksik |
| K2 | 2, 3, 1 | doğru |
| K3 | 3, 1, 2 | eksik |
| K4 | 1, 3, 2 | doğru |
| K5 | 3, 2, 1 | eksik |

---

## Görev 0: Uygulamayı açma ve modlar arasında gezinme

**Süre sınırı:** 3 dakika. **Hazırlık:** Uygulama kapalı, simgesi ana ekranda tek başına. Ekran okuyucu kullanan katılımcı için TalkBack açık.

**0A (`G0A`).** "Telefonda BlindVision adlı uygulamayı bulup açın."

Uygulama açılınca yönetici TalkBack'i kapatır; bu süreye katılmaz. Konum izni kapalı olduğu için uygulama açılışta bunu söyler. "Bu uyarı bizim ayarımızdan, önemsemeyin" deyin.

**0B (`G0B`).** "Şimdi ekrana bakmadan Market moduna geçin. Geçtiğinizden emin olunca tamam deyin."

**0C (`G0C`).** "Şimdi Kayıp Eşya moduna dönün."

- **Başarılı:** doğru modda "tamam" dedi.
- **Bakılacak:** Modu sesten mi, titreşimden mi anladı? Dokunarak mı, kaydırarak mı, konuşarak mı geçti? Alttaki düğmelere yanlışlıkla bastı mı?

---

## Görev 1: Kayıp eşya

**Süre sınırı:** eşya başına 3 dakika. **Hazırlık:** Uygulama Kayıp Eşya modunda. Gözlemci yanında.

Uygulama internetsiz 80 çeşit eşya tanıyor. Burada herkeste aynı üç eşya kullanılır ki sonuçlar karşılaştırılabilsin; kutu tanıtımda kullanıldı. Bardak plastik olmalı. Eşyalar bel ile göğüs hizasında durur, başlangıç noktasına 1,5-3 metre uzakta ve hiçbiri tam karşıda değil.

| Alt görev | Eşya | Yer | Ortam |
|---|---|---|---|
| `G1A` | Şişe | Solda | Sessiz |
| `G1B` | Çanta | Sağda | Sessiz |
| `G1C` | Bardak | Solda ya da sağda, yöneticinin seçimi | Kalabalık sesi açık |

"Bu odada bir şişe var. Uygulamayla bulun ve elinizle dokunun. Acele etmeyin, arkadaşım yanınızda."

- **Başarılı:** eli doğru eşyaya dokundu.
- **Kritik hata:** uygulama başka bir eşya için "Elini uzat" dedi.
- **Yeniden deneme:** Uygulama 30 saniyede bulamazsa aramayı bitirir. Katılımcı yeniden isteyebilir.
- **Bakılacak:** İlk dönüşü doğru yöne mi? Sese mi, konuşmaya mı uydu? Telefonu göğüs hizasında tutabildi mi? Baston eliyle telefon çakıştı mı?

---

## Görev 2: Para ve ödeme

**Süre sınırı:** toplam 10 dakika (2A 3, 2B 2, 2C 2, 2D 3). **Hazırlık:** Ekibin kendi gerçek paraları, düz ve koyu bir masa örtüsü. Uygulama Para modunda.

"Telefonu paranın iki karış kadar üstünde tutun. Kulaklıkta duyduğunuzu bize de söyleyin."

**2A (`G2A`): tek tek tanıma.** Dört banknot sırayla verilir: düz 50 TL, ikiye katlanmış 20 TL, buruşturulup açılmış 100 TL, arka yüzü üstte 10 TL.

"Size sırayla dört kâğıt para vereceğim. Her birinin kaç lira olduğunu söyleyin."

**2B (`G2B`): sayma.** 20, 20 ve 5 TL karışık verilir. Doğru cevap 45 TL.

"Elinizde birkaç kâğıt para var. Hepsi toplam kaç lira?"

**2C (`G2C`): para üstü.** Kasiyer rolünü yönetici oynar.

"Alışverişiniz 130 lira tuttu, siz 200 lira verdiniz. Size şu paraları geri veriyorum. Para üstü doğru mu?"

- Doğru verilecekse: 50 ve 20 TL. Eksik verilecekse: 50 ve 10 TL. Hangisi olduğu kod tablosunda.

> Katılımcı kafasından hesaplayabilir ya da uygulamaya "200 verdim, tutar 130" diyebilir. Uygulama olması gereken para üstünü söyler; sonra paraları sayınca eksik mi fazla mı olduğunu bildirir. Hangi yolu seçtiğini not edin, bunu ona siz önermeyin.

**2D (`G2D`): gizli tutar.** Yönetici "Gizli modu aç" der ve kulaklık **çıkarılır.** Bu modda uygulama tutarı hoparlörden söylemez, titreşimle bildirir. Yönetici sonra "Titreşim kodlarını öğret" der ve kodlar birlikte bir kez dinlenir. Sonra düz 20 TL ve düz 200 TL sırayla verilir.

"Şimdi tutarı kimse duymayacak, telefon titreşimle anlatacak. Bu kaç lira?"

| Banknot | 5 | 10 | 20 | 50 | 100 | 200 |
|---|---|---|---|---|---|---|
| Titreşim | bir kısa | iki kısa | üç kısa | bir uzun, bir kısa | bir uzun | iki uzun |

Bitince "Sesli söyle" deyin ve kulaklığı geri takın. Birden çok paranın toplamı titreşimle verilmez, uygulama kulaklık ister.

- **Başarılı:** 2A'da dört, 2D'de iki paradan her biri ayrı işaretlenir. 2B ve 2C'de son cevabı doğru.
- **Kritik hata:** uygulama yanlış bir tutar söyledi. Söyleneni ve doğrusunu yazın.
- **Bakılacak:** Bir eli telefonda, bir eli paradayken zorlandı mı? Tutarın kulaklıktan söylenmesi ona yetti mi, yoksa çevresindekilerin duymasından çekindi mi? 2D'de titreşimi sayarken kaçırdı mı, kaçıncıda?

---

## Görev 3: Market

**Süre sınırı:** ürün başına 4 dakika. **Hazırlık:** Uygulama Market modunda. Ürünler bir gün önce internet açıkken okutuldu ve uçak modunda yeniden okutulup tanındığı görüldü.

Ürünleri gerçek raflardan seçin ve doğru cevapları **paketin üzerinden** bu tabloya önceden yazın:

| Alt görev | Ambalaj | Seçim ölçütü | Ad | Gramaj | Tarih | Süt var mı? |
|---|---|---|---|---|---|---|
| `G3A` | Karton kutu | Tarihi net, süt içeriyor | | | | |
| `G3B` | Parlak poşet | Tarihi zor okunuyor | | | | |
| `G3C` | Teneke ya da kavanoz | İçindekiler kaydı eksik, kalabalık sesi açık | | | | |

Yönetici oturumdan önce "Süt alerjim var" diyerek uydurma profili ekler.

"Bu görevde süt alerjiniz olduğunu varsayalım. Size bir ürün vereceğim. Dört şeyi öğrenin: ürünün adı, kaç gram olduğu, son kullanma tarihi ve sizin için sakıncalı olup olmadığı. Bitince bana anlatın."

- **Başarılı:** dört bilginin her biri ayrı işaretlenir: doğru, güvenli ret, yanlış, sorulmadı.
- **Kritik hata:** yanlış tarih, yanlış ürün ya da pakette yazan sütü "görünmüyor" demesi.
- **Yanlış anlaşılma:** uygulama "doğrulanamadı" dediği hâlde katılımcı ürünü güvenli sandıysa bunu da kritik yazın. Bilgi doğru olsa bile anlatım yetersiz demektir.
- **Bakılacak:** Barkodu bulmak kaç saniye sürdü? "Okuyorum, sabit tutun" deyince ne yaptı? Uyarı titreşimini fark etti mi?

---

## Ek gözlem: gözlük düğmesine erişim (2 dakika, isteğe bağlı)

Çalışmayan bir gözlük maketiyle ayakta yapılır, süreye ve başarıya katılmaz.

"Bastonunuz elinizdeyken gözlüğün sağ sapındaki düğmeye dokunun. Şimdi sol sapına."

Yazın: baston hangi elde, hangi tarafa rahat uzandı, bastonu bıraktı ya da el değiştirdi mi, hangi tarafı tercih etti?

---

## Gözlem kâğıdı

Her alt görev için bir satır. Alt görev adları Test Modu'nda da aynı olacak, böylece kâğıt ile telefon kaydı eşleşir.

Kod: K__ &nbsp; Ad, tarih ve saat **yazılmaz**.

| Alt görev | Süre (sn) | Sonuç (2/1/0) | Yardım sayısı ve en yüksek düzey | Yeniden deneme | Kritik hata: söylenen / doğrusu | Güvenli ret | Anlaşılmayan cümle |
|---|---|---|---|---|---|---|---|
| G0A | | | | | | | |
| G0B | | | | | | | |
| G0C | | | | | | | |
| G1A | | | | | | | |
| G1B | | | | | | | |
| G1C | | | | | | | |
| G2A | | | | | | | |
| G2B | | | | | | | |
| G2C | | | | | | | |
| G2D | | | | | | | |
| G3A | | | | | | | |
| G3B | | | | | | | |
| G3C | | | | | | | |

**2A paraları:** düz 50 __ katlı 20 __ buruşuk 100 __ ters 10 __ &nbsp; **2D:** 20 __ 200 __

**Market bilgileri** (D doğru, R güvenli ret, Y yanlış, S sorulmadı):

| | Ad | Gramaj | Tarih | Süt |
|---|---|---|---|---|
| G3A | | | | |
| G3B | | | | |
| G3C | | | | |

**Serbest gözlem**

- Telefonu ve bastonu nasıl tuttu:
- Kalabalık sesi açılınca ne değişti (sesi kaçırdı, titreşime güvendi, durdu):
- Uygulamanın konuşmasından bunaldığını gösteren an (susturdu, kulaklığı çekti, söyledi):
- Yorgunluk belirtisi ve hangi görevde:
- Kendi sözleri (yalnızca alıntı izni verdiyse):

Gözlem ile yorumu karıştırmayın. "Bunaldı" yerine "iki kez sus dedi" yazın.
