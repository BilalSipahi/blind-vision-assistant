# Analiz ve Önceliklendirme (ŞABLON)

Köşeli parantezli yerler gerçek oturumlardan sonra doldurulur. **Oturum yapılmadan hiçbir sayı, alıntı ya da bulgu yazılmaz.**

## 1. Veriyi hazırlama (her oturumdan sonra, aynı gün)

1. Test Modu'nun `test_kayitlari.csv` satırlarını ortak `gorevler.csv` dosyasına ekleyin.
2. Süreleri kronometreyle karşılaştırın. 3 saniyeden fazla fark varsa kronometreyi esas alın.
3. Yalnızca kâğıtta olan `G0A` satırını ekleyin.
4. Anketi `analiz/anket_sablonu.csv` biçimindeki ortak `anket.csv` dosyasına yazın. `gorme` satırına yalnızca `tam` ya da `az` yazılır. Cevaplanmayan SUS maddesine 3 yazılır, notu kâğıtta kalır.
5. Görüşme notunu kodla saklayın.
6. Tabloları üretin:

```
python analiz/analiz.py gorevler.csv anket.csv -o tablolar.md
```

Betik tarih, bilinmeyen kod, çift kayıt ve 1-5 dışı cevap görürse durur. PILOT satırlarını atlar, eksik veriyi doldurmaz, listeler.

**Bu dosyalar depoya eklenmez.** `gorevler.csv`, `anket.csv` ve `tablolar.md` yalnızca ekibin şifreli bilgisayarında durur.

## 2. Önceliklendirme

Önceliği **kaç kişide görüldüğü değil, ne kadar zarar verebileceği** belirler. Tek kişide görülen yanlış alerjen bilgisi P0'dır.

| Öncelik | Soru | Örnek | Ne zaman düzelir? |
|---|---|---|---|
| **P0** | Birine zarar verebilir mi ya da yanlış bilgiye inandırır mı? | Yanlış tutar, tarih, alerjen; yanlış eşyaya "Elini uzat"; hareket hâlinde susma ya da donma; kişisel veri sızması | Sonraki oturumdan önce |
| **P1** | Kullanıcının görevi bitirmesini engelledi mi? | Komut anlaşılmıyor, titreşim ayırt edilmiyor, yön anlaşılmıyor | Teslimden önce |
| **P2** | Görev bitti ama zorladı mı? | Telefonu tutma yorgunluğu, konuşma hızı, cümle uzunluğu | Zaman kalırsa, kalmazsa gelecek çalışma |

Kararsız kalırsanız bir üst önceliği seçin. İki kişi ayrı ayrı sınıflandırıp karşılaştırır; ayrı düşülen yer nedeniyle yazılır.

### İyileştirme tablosu

| No | Öncelik | Bulgu (gözlem, yorum değil) | Görev | Kimlerde | Kanıt: sayı ve söz | Önerilen düzeltme | Durum |
|---|---|---|---|---|---|---|---|
| 1 | [P_] | [ ] | [ ] | [K_] | [ ] | [ ] | [açık / düzeltildi / ertelendi] |

**Yazım kuralı.** "Titreşim kötü" değil: "K2 ve K4, 2D'de 100 TL'yi 200 TL sandı (5 yerine 6 titreşim saydılar)." Bir bulgu ancak hangi görevde, kimde ve ne olduğu yazılıysa tabloya girer.

**P0 düzeltilirse** sonraki katılımcılar farklı bir sürüm denemiş olur. Sürüm değişikliğini ve hangi kodların hangi sürümü denediğini tezde yazın, sonuçları tek grup gibi birleştirmeyin.

## 3. Görüşme notlarını temalara ayırma

Braun ve Clarke'ın (2006) altı aşamasının küçük gruba uyarlanmış hâli:

1. **Tanıma:** İki kişi bütün notları baştan sona okur.
2. **Kodlama:** Her anlamlı cümleye kısa bir etiket verilir ("yön kararsız", "elim yetmedi"). İki kişi ayrı ayrı kodlar.
3. **Gruplama:** Benzer etiketler bir araya getirilir.
4. **Denetleme:** Her tema için destekleyen **ve çelişen** söz aranır. Çelişen söz de yazılır.
5. **Adlandırma:** Tema bir cümleyle anlatılır: "Titreşim, gürültüde sesten daha güvenilir bulundu."
6. **Yazma:** Tema, kişi sayısı ve bir alıntıyla verilir.

| Tema (cümle olarak) | Kimlerde | Destekleyen söz ya da gözlem | Çelişen söz ya da gözlem | İlgili bulgu no |
|---|---|---|---|---|
| [ ] | [K_] | [ ] | [ ] | [ ] |

- Tırnak yalnızca aynen yazılmış ve alıntı izni verilmiş sözlerde kullanılır.
- Tek kişide görülen tema da yazılabilir, ama "bir katılımcı" diye belirtilir.
- Sayılarla sözler çelişirse ikisi de yazılır. Örneğin SUS yüksek ama görüşmede güvensizlik varsa bu, saklanacak değil anlatılacak bir bulgudur.
