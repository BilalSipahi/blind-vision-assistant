# Market Modu: telefonda deneme

Masaüstü testleri mantığı sınar; kamera, ışık ve gerçek ambalaj yalnızca telefonda denenebilir. Ürün listesi yoktur: evde ve markette ne varsa onunla deneyin.

## Sesli komutlar

| Ne için | Örnek cümle | Nerede |
|---|---|---|
| Ürün | "Bu ne?", "Markası ne?", "Kaç gram?", "Barkod tara" | Market modu |
| Tarih | "Son kullanma tarihi ne?" | Market modu |
| İçindekiler, alerjen | "İçindekiler neler?", "İçinde süt var mı?", "Alerjen var mı?" | Market modu |
| Serbest soru | "Aroması ne?", "Pişirme süresi kaç dakika?" | Market modu |
| Yazı | "Ne yazıyor?" | Market modu |
| Kayıtta olmayan ürün | "Ürünü kaydet", "Ürünü köy ekmeği olarak kaydet" | Market modu |
| Raf fiyatı | "Fiyat etiketi oku" | Her mod |
| Sepet | "Sepete ekle", "Sepete iki tane ekle", "Sepet toplamı ne kadar?", "Fiyatı 25 lira" (Market modu) | Her mod |
| Liste | "Listeme ekmek ekle", "Listemde ne kaldı?" | Her mod |
| Alerji profili | "Süt alerjim var", "Alerjilerim neler?" | Her mod |
| Sayfalar | "Market ayarları", "Market testi" | Her mod |

## Deneme

1. "Market testi" deyin, deneme kaydını açın, ambalaj tipini seçin.
2. Paketi kameraya tutun. Ürün söylenince tarih, alerjen veya fiyat sorun.
3. Paketin üstüne bakıp cevabı "Doğru" ya da "Yanlış" olarak işaretleyin.
4. Paketi 10 saniye kameradan çekin; sıradaki paket yeni deneme olur.

Her ambalaj tipinden en az 10 deneme anlamlı bir oran verir. Şunları mutlaka deneyin:

- parlak poşet ve teneke, loş raf, bulanık tutuş: tarih **uydurulmamalı**, ne yapılacağı söylenmeli
- uçak modu: önce okutulmuş ürün tanınmalı, yeni ürün için "internete ulaşamadım" denmeli
- alerjen profilindeki bir ürün: uyarı ürün adından önce gelmeli, titreşimi diğerlerinden ayrılmalı
- içindekiler kısmı görünmeyen ürün: "güvenli kabul etmeyin" denmeli
- yan yana iki fiyat etiketi: fiyat söylenmemeli, yaklaşmanız istenmeli

**Tek bir yanlış tarih ya da kaçırılmış alerjen, düşük başarı oranından daha ciddidir.** Böyle bir durumda paketin fotoğrafını saklayın.

## Yazı okuyucu karşılaştırması

"Karşılaştırma için fotoğraf sakla" düğmesi fotoğrafı ve ML Kit'in okuduğunu `ocr_ornekleri` klasörüne yazar. Klasörü bilgisayara alıp `ai_training/ocr_karsilastir.py` başındaki adımları izleyin.
