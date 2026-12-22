# Kayıp Eşya — Algılama Katmanları

Kayıp Eşya modu üç katmanı tek `ItemDetector` arayüzü arkasında kullanır
(`lib/features/lost_item/`). Hiçbir katman Google bulut servislerine bağlı
değildir; kareler yalnızca ayarlanan sunucuya (varsayılan: yerel ağ) gider.

| Katman | Kayıttaki adı | Ne zaman |
|---|---|---|
| Cihaz içi `yolo11n` (COCO, 80 sınıf) | `on_device` | Eşya modelin listesinde, nitelik yok |
| Cihaz içi + renk süzgeci (HSV) | `on_device_color_filter` | "mavi bardak", "siyah kumanda" |
| Yerel ağdaki VLM (OpenAI uyumlu) | `local_vlm` | Eşya listede yok, renk dışı nitelik var, ya da yerel model 3 sn boyunca emin olamıyor |

Durum: VLM istemcisi, renk süzgeci ve katman yöneticisi yazıldı ve birim
testleri var. Cihaz içi COCO modeli Colab'da dönüştürülüp
`assets/models/yolo11n_coco_640_fp16.tflite` olarak eklenince bağlanacak.
**Telefonda ve gerçek sunucuyla henüz denenmedi.**

## VLM sunucusu ayarı

Adres, model ve anahtar koda gömülmez:

```
flutter run --dart-define=VLM_BASE_URL=http://192.168.1.20:11434 --dart-define=VLM_MODEL=qwen2.5vl:7b
```

- `VLM_API_KEY` yalnızca sunucu istiyorsa verilir (yerel Ollama istemez).
- Uygulama içi ayar dosyası `vlm_config.json` (uygulamanın özel klasörü)
  `--dart-define` değerlerini ezer; test ayarları sayfası bu dosyayı yazacak.
- Adres `.../v1` ile ya da onsuz verilebilir; istemci `/v1/chat/completions`
  ve bağlantı denemesi için `/v1/models` kullanır.
- Aynı istemciyle yalnızca adres/model/anahtar değiştirilerek başka OpenAI
  uyumlu servislere (OpenRouter, NVIDIA NIM…) geçilebilir.

### Bilgisayarda örnek sunucu (Ollama)

```
ollama pull qwen2.5vl:7b
set OLLAMA_HOST=0.0.0.0
ollama serve
```

Telefon ve bilgisayar aynı Wi-Fi ağında olmalı; Windows güvenlik duvarı
11434 portuna izin vermeli. Konum doğruluğu için 7B model önerilir; 2B/3B
modeller daha hızlı ama kutu konumunda daha zayıftır.

### Ağ güvenliği

Android şifresiz `http://` bağlantıyı varsayılan olarak engeller. Yerel sunucu
için yalnızca **debug** derlemesinde izin verildi
(`android/app/src/debug/AndroidManifest.xml`). Release derlemesinde sunucu
`https://` olmalı.

## Halüsinasyon ve kopma önlemleri

- Kare karanlık, bulanık ya da kapalıysa VLM'e hiç sorulmaz; kullanıcıya
  kalite uyarısı söylenir (`FrameQualityAnalyzer`).
- Model `found=false` ya da düşük güven derse, ya da görüntü kalitesini kötü
  bulursa sonuç "yok" sayılır.
- Aynı anda tek istek, en sık 1,2 sn'de bir. İstek 6 sn'de, bağlantı 2 sn'de
  zaman aşımına uğrar.
- Üst üste 2 hata → 15 sn boyunca VLM'e istek atılmaz; eşya modeldeyse yerel
  modelle sürer ve bu bir kez söylenir.
- Sunucu `response_format`'ı tanımazsa istek bir kez onsuz denenir.
- "Bulundu" için iki ayrı tutarlı VLM tespiti şartı arama akışında
  (3. alt modül) uygulanacak.

## İleri çalışma (bloklayıcı değil)

- Tamamen çevrimdışı açık sözlüklü tespit (YOLO-World / YOLOE, metin
  istemli): mobil TFLite dönüşümü ve hızı denenmeli. Başarırsa yeni bir
  `ItemDetector` olarak `HybridItemDetector`'a eklenir; kalan kod değişmez.
