# Güvenlik ve KVKK Protokolü (TASLAK)

Kapsam: 5 katılımcı (en az 3'ü tam görme engelli), sessiz oda, telefon ve kulaklık. Gözlük prototipi takılmaz. Onam metni: [1-onam-formu.md](1-onam-formu.md).

## 1. Katılımcı çağırmadan önce

Hepsi "evet" olmadan test günü verilmez.

- [ ] Danışmana soruldu: etik kurul onayı gerekiyor mu, üniversitenin onam şablonu var mı?
- [ ] Gerekiyorsa onay yazısı alındı. Tarih ve sayı: [ ]
- [ ] Üniversitenin KVKK birimi veri sorumlusunu, hukuki dayanağı ve saklama süresini onayladı.
- [ ] Onam formundaki köşeli parantezler dolduruldu.
- [ ] SUS-TR için yazarlardan kullanım izni alındı ve on madde makaleden aynen forma geçirildi.
- [ ] Ekip kendi içinde tam bir pilot oturum yaptı (4. bölümdeki telefonla, aynı odada).
- [ ] Pilotta bulunan P0 sorunların hepsi kapandı.

Pilot oturumun verisi teze katılımcı verisi olarak girmez.

## 2. Kim ne yapar?

| Rol | Görevi | Yapmaması gereken |
|---|---|---|
| Yönetici | Metinleri okur, görevleri verir, soruları cevaplar | İpucu vermek, uygulamayı savunmak |
| Gözlemci | Yalnızca katılımcının güvenliğine bakar | Not tutmak, telefona bakmak |
| Kayıtçı | Süre, hata ve sözleri elle yazar | Katılımcıyla konuşmak |

En az iki kişi gerekir. İki kişiyseniz yönetici not tutar; **gözlemciye hiçbir zaman ikinci bir iş verilmez.**

## 3. Oda ve parkur

- Zemin düz, kuru ve kablosuz. Halı kenarı bantlı, kapılar tam açık ya da tam kapalı.
- Engeller yumuşak ve devrilince zarar vermeyen cinsten: köpük silindir, boş karton kutu, minder. Cam, metal, sivri köşe ve baş hizasında çıkıntı yok.
- Merdiven, rampa ve trafiğe açık alan yok.
- Görev başlamadan katılımcı odayı gözlemciyle bir tur gezer. Eşyaların yerini söylemeyin, sınırları ve boş alanı tanıtın.
- Aranan eşyalar bel ile göğüs hizası arasında, sabit bir yüzeyde durur. Kırılabilir ve sıcak eşya kullanılmaz.
- Kalabalık sesi hoparlörden verilir. Konuşma sesini bastırmaz; katılımcı isterse hemen kapatılır.
- Kulaklık çevre sesini kapatmamalı. Kulağı açık bırakan bir model seçin ve yön sesinin onunla ayırt edildiğini pilotta doğrulayın.
- Su, oturacak yer, ilk yardım çantası ve en yakın sağlık birimi bilgisi hazır: [TELEFON].

## 4. Test telefonu

Ekibin telefonu kullanılır, katılımcınınki kullanılmaz. Uygulama normal kullanımda internete bağlandığı için bu ayarlar şarttır.

| Uygulamanın normal davranışı | Testteki önlem |
|---|---|
| Sesli komut telefonun içinde tanınır. Telefon Türkçeyi kendi içinde tanıyamıyorsa uygulama bunu söyler ve interneti ancak izin verilirse kullanır | Uçak modu açık. Test Modu'nda "Konuşma telefonun içinde tanınıyor" yeşil. Yeşil değilse izin verilip Türkçe çevrimdışı paket yüklenir; uçak modunda ses yine dışarı çıkamaz |
| Açılışta konum izlenir, adres telefonun harita hizmetinden sorulur | Konum izni kapalı |
| Tanınmayan barkod Open Food Facts'e sorulur | Uçak modu açık. Test ürünleri bir gün önce okutulup telefona kaydedilir |
| ML Kit, Google'a kullanım ölçümü gönderir (görüntü göndermez) | Uçak modu açık. Katılımcıya ait bilgi içermez |
| Kayıtlar, alerji profili ve ilaçlar Google yedeklemesine girmez | Yine de telefonda Google hesabı yok, yedekleme kapalı |
| Akıllı tarama, görüntüyü ağdaki bilgisayara gönderir | Kullanılmaz. Görevler telefonun kendi tanıdığı eşyalardan seçilir |

Her oturumdan önce:

- [ ] Uçak modu açık, Wi-Fi kapalı. Tarayıcıda bir sayfa açmayı deneyin, açılmamalı.
- [ ] Konum izni kapalı, kamera ve mikrofon izni açık.
- [ ] "Yardım" komutu uçak modunda anlaşılıyor ve cevabı sesli geliyor.
- [ ] "Test ayarları" sayfasındaki akıllı tarama sunucu adresi boş.
- [ ] Alerji profilinde yalnızca uydurma test alerjisi var, ilaç listesi boş.
- [ ] Market test sayfasındaki "Karşılaştırma için fotoğraf sakla" düğmesine basılmayacak.
- [ ] "Test modu" denince açılan sayfada iki hazırlık maddesi de yeşil, kod seçili.
- [ ] Şarj en az yüzde 80, ses seviyesi ayarlı, ekran kaydı kapalı.

## 5. Gözlemcinin kuralları

- Yarım adım geride, bastonun **karşı** tarafında, bir kol mesafesinde durun.
- Başlamadan nasıl yardım istediğini sorun: "Gerekirse kolunuza dokunabilir miyim?"
- Düşme ya da çarpma tehlikesi dışında izinsiz dokunmayın, yön söylemeyin. Tehlikede önce "Dur" deyin, gerekiyorsa tutun.
- Bastonu, köpeği ya da telefonu katılımcının elinden almayın.
- Bastonu kullanıp kullanmamak her görevde katılımcının kararıdır.

## 6. Testi durdurma

**Hemen durdurun:**
- Katılımcı "dur" dedi. Sebep sormayın.
- Düşme, çarpma, baş dönmesi, mide bulantısı, belirgin sıkıntı ya da panik.
- Uygulama hareket sırasında dondu, sustu ya da tehlikeli bir yöne yönlendirdi.
- Test telefonunun internete bağlandığı fark edildi.

**Mola önerin:** katılımcı aynı görevde üç kez başarısız oldu, 5 dakikadır sonuç yok ya da yorgunluğunu söyledi. Görevi atlamak her zaman bir seçenektir ve kaybedilmiş veri değildir; "tamamlanmadı" diye yazılır.

Durdurulan oturuma ancak katılımcı kendisi isterse devam edilir.

## 7. Uygulama yanlış bilgi verirse

Yanlış para tutarı, tarih ya da alerjen bilgisi **kritik hatadır**.

1. Kayıtçı uygulamanın söylediğini ve doğrusunu yazar.
2. Görev bitince yönetici doğrusunu katılımcıya söyler. Daha sonraya bırakmaz.
3. Hata P0 olarak işlenir. Aynı hata ikinci bir katılımcıda da çıkarsa o görev, düzeltilene kadar testten çıkarılır.
4. Oturum sonunda şunu söyleyin: "Bu bir deneme sürümü. Evde para, tarih ya da alerji konusunda ona güvenmeyin."

Ürünler kapalı pakette kalır, yenmez ve katılımcıya verilmez.

## 8. Veriler

| Veri | Nerede | Kim görür | Ne zaman silinir |
|---|---|---|---|
| İmzalı form (ad var, kod yok) | Kilitli dolap, [YER] | [KİŞİ] | [SİLME TARİHİ] |
| Kodlu süre ve hata kayıtları | Ekibin şifreli bilgisayarı | Ekip, danışman | [SİLME TARİHİ] |
| Kodlu anket ve notlar | Aynı bilgisayar. Kâğıt notlar aktarılınca yok edilir | Ekip, danışman | [SİLME TARİHİ] |
| Fotoğraf, video, ses kaydı | **Toplanmaz** | - | - |

**Kod, adla neden eşleşmemeli?** Beş kişilik bir çalışmada adı silmek yetmez; kod bir listeyle ya da tarihle ada bağlanabiliyorsa veri anonim değildir. Bu yüzden:

- Kodlar kurayla dağıtılır, geliş sırasını göstermez.
- Ad-kod listesi tutulmaz. Katılımcıya kodu söylenir; silme isteğinde kodu o bildirir.
- Dışa aktarılan kayıtta tarih ve saat bulunmaz, "oturum başından beri geçen saniye" yazar. Yoksa imza tarihi kodu ele verir.
- Dosyanın kaydedilme tarihi de ipucudur. Oturum dosyalarını ayrı ayrı saklamayın; her oturumdan sonra tek bir ortak tabloya ekleyip oturum dosyasını silin.
- Tezde yaş, meslek ve görme kaybının nedeni kişi bazında yazılmaz. Alıntılar yalnızca ikinci izni verenlerden yapılır.

Her oturumdan sonra:

- [ ] `kullanici_testi` klasörü kabloyla bilgisayara alındı ve açılabildiği görüldü (yeri: Test Modu, "Kayıt klasörünü kopyala").
- [ ] Telefonda uygulamanın verileri silindi (Ayarlar, Uygulamalar, Depolama, Verileri temizle). Ürün kayıtları da silineceği için sonraki oturumdan önce yeniden okutulacak.
- [ ] Notlarda ad, telefon ya da tanıtıcı bir ayrıntı kalmadı.
- [ ] İmzalı form ayrı yerine kondu.

## 9. Olay kaydı

Düşme, çarpma, rahatsızlanma ya da veri sızıntısı şüphesinde aynı gün doldurulup danışmana iletilir. Ad yazılmaz.

- Ne oldu, hangi görevde:
- Katılımcı nasıl, ne istedi:
- O an ne yapıldı:
- Tekrarlamaması için ne değişecek:
- Danışmana haber verildi mi, ne zaman:

## 10. Uygulamanın teste hazırlığı

Bu protokol yazılırken bulunan altı eksik giderildi:

1. Konuşma yalnızca telefonda tanınıyor. İnternet ancak açık izinle kullanılıyor: uygulama sesin internete gideceğini söylüyor, bu cümle duyulduktan sonraki uzun basma izin sayılıyor. İzin telefonda kalıcıdır; her katılımcıdan önce "internetli konuşmayı kapat" deyin.
2. Alerji profili, sepet, deneme kayıtları ve günlük Google yedeklemesinin dışında.
3. Test Modu tarih yerine oturum başından beri geçen saniyeyi yazıyor.
4. Para modunda gizli mod var: kulaklık yokken tutar hoparlörden söylenmiyor, titreşimle bildiriliyor (Görev 2D). Varsayılan olarak kapalı.
5. Market modunun giriş cümlesi yaptığı işi anlatıyor.
6. "Gramajı ne kadar?", "Adı ne?", "Süt var mı?", "Yiyebilir miyim?", "Tekrar ara", "Paraları say" ve "Hepsi ne kadar?" doğru yere gidiyor.

**Yalnızca telefonda anlaşılacaklar, pilotta deneyin:**

- [ ] Telefon Türkçeyi kendi içinde tanıyor mu? Android 11 ve altında bu özellik yok.
- [ ] Titreşim kodlarındaki uzun ve kısa darbe elde ayırt ediliyor mu?
- [ ] Yürüyüş, Kayıp Eşya, Para ve Market arasında on kez geçin: uygulama donmuyor, Yürüyüş'e dönünce engel uyarısı geri geliyor.
- [ ] Kayıp Eşya'da merdivene yaklaşın. Bu modda merdiveni yalnızca derinlik ölçümü görür; uyarı gelmezse görev odasında merdiven olmadığından emin olun.
- [ ] Kulaklık çıkarılınca söylenmekte olan tutar hoparlörden duyuluyor mu?
- [ ] Kayıt klasörü kabloyla bilgisayarda görünüyor mu?

Market ve kayıp eşya sayfalarındaki eski deneme kayıtları hâlâ tarih yazar. **Katılımcı oturumunda ikisi de kapalı kalmalı**, yalnızca Test Modu kullanılmalı.

## Dayanaklar

- 6698 sayılı Kanun, madde 6/3-a (sağlık verisinde açık rıza), 10 (aydınlatma), 11 (haklar), 28 (istisnalar): <https://www.mevzuat.gov.tr/MevzuatMetin/1.5.6698.pdf>
- Aydınlatma ile açık rızanın ayrılması: Aydınlatma Yükümlülüğü Tebliği, madde 5: <https://www.kvkk.gov.tr/Icerik/4132/aydinlatma-yukumlulugunun-yerine-getirilmesinde-uyulacak-usul-ve-esaslar-hakkinda-teblig>
- Kurul'un 18.02.2026 tarihli ve 2026/347 sayılı ilke kararı (ikincil kaynaktan okundu, resmî metinden teyit edilmeli): <https://www.alomaliye.com/2026/03/24/kvkkdan-yeni-ilke-karari-acik-riza-metni-ile-aydinlatma-metni-artik-ayri-duzenlenmeli/>
- Şahidin yalnızca görme engelli kişinin isteğiyle aranması: 6098 sayılı Türk Borçlar Kanunu, madde 15/3 (ikincil kaynaktan okundu): <https://av-saimincekas.com/kanun/turk-borclar-kanunu/madde-15-tbk/>

Kanun, görme engelinin sağlık verisi olup olmadığını açıkça söylemiyor. Biz temkinli davranıp öyle kabul ettik; son sözü üniversitenin KVKK birimi söyler.
