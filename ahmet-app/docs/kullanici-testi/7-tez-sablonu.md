# Tez Bölümü: Bulgular ve Değerlendirme (ŞABLON)

Köşeli parantezler gerçek veriyle doldurulur, italik notlar silinir. Tablolar `analiz/analiz.py` çıktısından aynen alınır.

## Yazım kuralları

| Yazmayın | Yazın | Neden |
|---|---|---|
| "Kullanıcıların %80'i başardı" | "Beş katılımcıdan dördü (4/5) başardı" | Yüzde tek başına büyük grup izlenimi verir |
| "Ortalama süre 42,3 sn" | "Ortanca 38 sn (en düşük 21, en yüksek 95)" | Tek bir uç değer ortalamayı kaydırır |
| "Anlamlı fark bulundu", p-değeri | "Gruplar karşılaştırılmadı" | 3-5 kişiyle sınanamaz |
| "Sistem kullanılabilir bulundu" | "Bu katılımcılarda SUS puanları X ile Y arasındaydı" | Genelleme yapılamaz |
| "Görme engelliler titreşimi tercih ediyor" | "Üç katılımcı gürültüde titreşimi tercih ettiğini söyledi" | Katılımcı bütün grubu temsil etmez |
| "Hiç hata yapmadı" | "Denenen [n] durumda kritik hata görülmedi" | Görülmemesi, olmayacağı anlamına gelmez |

---

## X.1 Yöntem

### X.1.1 Katılımcılar

Çalışmaya [n] kişi katıldı; [n] kişi tam görme engelli, [n] kişi az gören olduğunu belirtti. Katılımcılara [nasıl] ulaşıldı. Katılımcılar K1-K[n] kodlarıyla anılmaktadır. Kişilerin tanınmasını önlemek için yaş, meslek ve görme kaybının nedeni toplanmamıştır. [n] katılımcı ekran okuyucu, [n] katılımcı beyaz baston kullandığını belirtti. *Bir kulağı az duyan varsa kod vermeden belirtin.*

### X.1.2 Etik ve güvenlik

Çalışma [KURUL ADI] tarafından [tarih, sayı] ile onaylanmıştır. Aydınlatılmış onam formu katılımcılara önceden erişilebilir dosya olarak gönderilmiş ve test günü sesli okunmuştur. Aydınlatma metni ile açık rıza ayrı alınmıştır. Ses, görüntü ve fotoğraf kaydı yapılmamış, testler uçak modundaki bir telefonla yürütülmüştür. Yürüme içeren görevlerde yalnızca güvenlikten sorumlu bir gözlemci bulunmuştur. [Durdurulan oturum ya da olay varsa sayısı ve nedeni; yoksa "Durdurulan oturum ya da yaralanma olmamıştır."]

### X.1.3 Ortam ve donanım

Testler [yer] içinde, [telefon modeli, Android sürümü] ve [kulaklık modeli] ile yapıldı. Uygulamanın [commit numarası] sürümü kullanıldı. *Oturumlar arasında sürüm değiştiyse hangi kodların hangisini denediğini yazın.* Gözlük prototipi bu çalışmada denenmedi.

### X.1.4 Görevler ve ölçümler

Katılımcılar uygulamada gezinme (Görev 0), eşya bulma (Görev 1), para tanıma (Görev 2) ve ürün bilgisi alma (Görev 3) görevlerini yaptı. Yorgunluk ve alışma etkisinin tek göreve yüklenmemesi için Görev 1-3'ün sırası katılımcılar arasında değiştirildi. Katılımcılara komut değil hedef söylendi.

Her görevde tamamlanma durumu (yardımsız, yardımla, tamamlanamadı), süre, yardım, yeniden deneme, kritik hata ve güvenli ret sayıldı. Kritik hata, uygulamanın yanlış tutar, tarih, alerjen ya da ürün bildirmesi veya yanlış eşyaya yönlendirmesidir. Güvenli ret, uygulamanın emin olmadığını söyleyip bilgi vermemesidir ve hata sayılmamıştır. Süreler kronometreyle ölçülmüş, uygulamanın anonim test kaydıyla doğrulanmıştır.

Kullanılabilirlik, Sistem Kullanılabilirlik Ölçeği'nin (Brooke, 1996) Türkçe uyarlamasıyla (SUS-TR; Demirkol ve Şeneler, 2018) görüşmeden önce ölçüldü. Algı soruları bu çalışma için yazılmıştır, doğrulanmış bir ölçek değildir ve tek tek raporlanmıştır.

### X.1.5 Analiz

Küçük örneklem nedeniyle çıkarımsal istatistik yapılmamış; ortanca, en düşük, en yüksek ve bireysel değerler verilmiştir. Görüşme notları tematik analizle (Braun ve Clarke, 2006) iki araştırmacı tarafından ayrı ayrı kodlanmıştır.

## X.2 Bulgular

### X.2.1 Görev başarısı ve süre

*Tablo 1 ve Tablo 2.*

[En yüksek ve en düşük tamamlanan görev, kaç kişide.] [Tamamlanamayan her görev için ne olduğu, bir cümle.]

### X.2.2 Kritik hatalar ve güvenli retler

*Bu bölüm sıfır hata çıksa da yazılır.*

Denenen [n] durumda [n] kritik hata görüldü. [Her biri: ne söyledi, doğrusu neydi, katılımcı fark etti mi?] Uygulama [n] durumda bilgi vermeyip nedenini söyledi. [Katılımcı bunu nasıl karşıladı?]

### X.2.3 Kullanılabilirlik ve algı

*Tablo 3 ve Tablo 4.*

SUS puanlarının ortancası [ ] (en düşük [ ], en yüksek [ ]) oldu. [En çok ayrışan algı sorusu ve olası nedeni.] [Güven puanı ile kritik hatalar birlikte ne gösteriyor?]

### X.2.4 Yorgunluk

*Tablo 5.*

[Yorgunluk oturum boyunca nasıl değişti, hangi katılımcıda farklıydı?]

### X.2.5 Temalar

**[Tema, cümle olarak.]** [n] katılımcı [ne söyledi ya da ne yaptı]. "[Alıntı]" (K[ ]). [Çelişen gözlem.]

## X.3 İyileştirmeler

*Analiz belgesindeki P0/P1/P2 tablosu. Düzeltilenlerin yanına commit numarası yazılır.*

Belirlenen [n] sorundan [n] tanesi P0, [n] tanesi P1, [n] tanesi P2 olarak sınıflandırıldı. P0 sorunlarının [n] tanesi düzeltildi. [Düzeltilen P0 yeniden denendi mi? Denenmediyse açıkça yazın.]

## X.4 Tartışma

[Mekansal ses işe yaradı mı, hangi koşulda yaramadı?] [Az konuşma tercihi bulgularla destekleniyor mu?] [Beklenmeyen bulgu.] [Benzer çalışmalarla karşılaştırma; yalnızca okuduğunuz kaynaklarla.]

## X.5 Sınırlılıklar

- Örneklem [n] kişidir. Bulgular bu katılımcıları betimler, görme engellilerin tümüne genellenemez. Beş kişilik gruplar bir uygulamadaki sorunların önemli bir bölümünü kaçırabilir (Faulkner, 2003).
- Testler sessiz ve düzenlenmiş bir odada yapıldı. Kalabalık, hoparlörden verilen sesle benzetildi; gerçek market ve sokak koşulları denenmedi.
- Her katılımcı uygulamayı tek oturumda, yaklaşık 10 dakikalık tanıtımdan sonra kullandı. Uzun süreli kullanım ve öğrenme ölçülmedi.
- Uygulamayı geliştiren ekip testi de yürüttü. Katılımcılar olumsuz görüşlerini yumuşatmış olabilir.
- SUS-TR üniversite öğrencileriyle sınanmıştır; bu çalışmada görme engellilere sesli okunarak uygulanmıştır.
- Testler uçak modunda yapıldığı için yerel sunucuyla çalışan akıllı tarama değerlendirilmedi. Eşya arama yalnızca çanta, şişe, bardak ve kutuyla denendi; uygulamanın tanıdığı öteki eşyalar sınanmadı.
- Görev 2C'de katılımcı para üstünü kendisi hesaplayabildiği için sonuç, uygulamanın yanında kişinin hesabını da ölçer.
- [Oturumlarda ortaya çıkan diğer sınırlılıklar.]

## X.6 Sonuç

[Üç cümle: ne işe yaradı, ne yaramadı, sırada ne var.]

## Kaynaklar

*Listeye yalnızca okuduğunuz kaynakları alın; biçimi üniversitenizin kılavuzuna göre düzenleyin.*

- Braun, V., & Clarke, V. (2006). Using thematic analysis in psychology. *Qualitative Research in Psychology, 3*(2), 77-101. <https://uwe-repository.worktribe.com/OutputFile/1043066>
- Brooke, J. (1996). SUS: A "quick and dirty" usability scale. <https://hell.meiert.org/core/pdf/sus.pdf>
- Demirkol, D., & Şeneler, Ç. (2018). A Turkish Translation of the System Usability Scale: The SUS-TR. *Uşak Üniversitesi Sosyal Bilimler Dergisi, 11*(3), 237-253. <https://dergipark.org.tr/tr/pub/usaksosbil/article/480920>
- Faulkner, L. (2003). Beyond the five-user assumption: Benefits of increased sample sizes in usability testing. *Behavior Research Methods, Instruments, & Computers, 35*(3), 379-383. <https://doi.org/10.3758/BF03195514>
