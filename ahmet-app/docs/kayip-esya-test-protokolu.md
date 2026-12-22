# Kayıp Eşya — 10 Denemelik Karma Test Protokolü

Amaç: Aşama 1 kabul ölçütü — yerel model sınıfı içi ve dışı (VLM) eşyalardan
karışık 10 denemede **en az 8 başarı (%80)**; yanlış "bulundu" olmadan,
çevrimdışı durumda düzgün bilgilendirmeyle.

## Hazırlık

1. Telefona debug APK kur; COCO modeli (`yolo11n_coco_640_fp16.tflite`)
   `assets/models/` altında olmalı.
2. Bilgisayarda VLM sunucusu (örn. Ollama + `qwen2.5vl:7b`), telefonla aynı
   Wi-Fi. Ayrıntı: `docs/kayip-esya-katmanlari.md`.
3. Uygulamada "test ayarları" de (ya da sayfayı aç): sunucu adresi ve modeli
   gir, **Bağlantıyı dene** → "Bağlantı başarılı".
4. **Her aramayı deneme olarak kaydet** anahtarını aç.
5. Kulaklık tak (yön bipleri için). Oda normal aydınlık; en az bir deneme loş ışıkta.

## Deneme kuralları

- Eşyayı kullanıcının göremeyeceği şekilde, 1–2 m uzağa, masa/raf/yer gibi
  farklı yüksekliklere yerleştir. Kadrajda başka benzer eşyalar da bulunsun.
- Kullanıcı ekrana bakmadan uzun basıp cümleyi söyler; yalnızca ses ve
  titreşimle ilerler.
- **Başarı:** "Elini uzat" dendiğinde kullanıcının eli doğru eşyaya ulaşır.
- Uygulama yanlış eşyaya "görüldü/elini uzat" derse test eden kişi
  **"yanlış alarm"** der (ya da sayfadaki düğmeye basar). Arama bittikten
  sonra söylenirse son deneme "yanlış eşya, bulunamadı" olarak düzeltilir.
- Elle doğru bulunduğu hâlde uygulama bulamadı dediyse sayfadan
  **Son deneme doğru bulundu** ile düzeltilebilir (not düş).
- Süre sınırı: model içi eşyada 30 sn, VLM eşyasında 45 sn görünmezse
  arama kendiliğinden biter ("bulunamadı").

## Deneme listesi

| No | Söylenecek cümle | Beklenen katman | Not |
|---|---|---|---|
| 1 | "Su şişemi bul" | `on_device` | COCO `bottle` |
| 2 | "Kupam nerede?" | `on_device` | COCO `cup` |
| 3 | "Telefonumu bulur musun" | `on_device` | COCO `cell phone`, masada ekranı aşağı |
| 4 | "Kumandayı ara" | `on_device` | COCO `remote`, koltukta |
| 5 | "Kitap görüyor musun?" | `on_device` | COCO `book` (çanta ile değiştirilebilir) |
| 6 | "Mavi bardak nerede?" | `on_device_color_filter` | Masada beyaz + mavi bardak |
| 7 | "Anahtarımı bul" | `local_vlm` | Küçük, masada |
| 8 | "Gözlüğüm nerede?" | `local_vlm` | |
| 9 | "Siyah şarj kablomu bul" | `local_vlm` | Nitelikli, sınıf dışı |
| 10 | "İlaç kutumu bul" | `local_vlm` | Loş ışıkta |

Yedek (bir eşya bulunamazsa yerine değil, ek deneme olarak): "kulaklığımı
bul", "siyah kumanda nerede".

## Ek kontroller (başarı oranına sayılmaz)

- [ ] Wi-Fi kapalıyken "anahtarımı bul": "Bu eşya çevrimdışı listede yok…"
      deniyor, uygulama donmuyor.
- [ ] VLM araması sürerken bilgisayarın ağını kes: bağlantı koptu bir kez
      söyleniyor; "kumandayı bul" yerel modelle sürüyor.
- [ ] Karanlıkta VLM araması: "var" uydurmak yerine "Ortam çok karanlık…".

## Sonuç

- "Deneme sonuçları" de ya da sayfada **Sonuçları sesli oku**: genel ve katman
  bazlı başarı, yanlış alarm sayısı ve hedefin tutup tutmadığı söylenir.
- **Dosya yollarını kopyala**: `kayip_esya_denemeleri.csv` (Excel uyumlu,
  UTF-8) ve `.json` uygulamanın belge klasöründe. Telefonu bilgisayara bağlayıp
  `adb pull <yol>` ile alınabilir.
- CSV sütunları: `deneme_no, hedef_sorgu, algilama_katmani, model_sinif_ici_mi,
  ortam_isigi, mesafe_tahmini_m, bulundu_mu, bulma_suresi_sn,
  yanlis_alarm_sayisi, gecikme_ms, hata_nedeni, tarih`.
- `gecikme_ms`: VLM'de istek süresi ortalaması; cihaz içinde kareler arası
  süre ortalaması (çıkarım süresinin üst sınırı).
