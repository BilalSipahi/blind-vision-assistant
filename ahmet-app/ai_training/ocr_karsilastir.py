"""ML Kit ile PaddleOCR'ı aynı gerçek ambalaj fotoğraflarında karşılaştırır.

1. Uygulamada "market testi" sayfasını açıp "Karşılaştırma için fotoğraf
   sakla" ile fotoğraf biriktirin.
2. Telefondaki `ocr_ornekleri` klasörünü bilgisayara alın.
3. `ornekler.csv` içindeki `gercek_metin`, `gercek_skt` (GG.AA.YYYY ya da
   AA.YYYY) ve `gercek_fiyat` (12,50) sütunlarını pakete bakarak doldurun.
4. `pip install paddleocr paddlepaddle` (Colab'da da çalışır), sonra:
   python ocr_karsilastir.py ocr_ornekleri

Yalnızca elle doldurulan alanlar puanlanır. Süreler karşılaştırılamaz: ML
Kit'inki telefonda, PaddleOCR'ınki bu bilgisayarda ölçülür.
"""

import argparse
import csv
import re
import sys
import time
import unicodedata
from collections import defaultdict
from pathlib import Path


def normalize(text: str) -> str:
    text = text.replace("I", "ı").replace("İ", "i").lower()
    text = unicodedata.normalize("NFC", text)
    return " ".join(re.sub(r"[^\w%.,/]+", " ", text).split())


def distance(a: str, b: str) -> int:
    previous = list(range(len(b) + 1))
    for i, ca in enumerate(a, 1):
        current = [i]
        for j, cb in enumerate(b, 1):
            current.append(min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (ca != cb)))
        previous = current
    return previous[-1]


def word_recall(read: str, truth: str) -> float:
    """Gerçek kelimelerin kaçı (en çok beşte bir harf hatasıyla) okundu?

    Satır sırasından etkilenmez; iki okuyucu satırları farklı sıralar.
    """
    words = normalize(truth).split()
    pool = normalize(read).split()
    hits = 0
    for word in words:
        match = next((w for w in pool if distance(w, word) <= len(word) // 5), None)
        if match is not None:
            pool.remove(match)
            hits += 1
    return hits / len(words)


def has_date(read: str, truth: str) -> bool:
    parts = [int(p) for p in re.findall(r"\d+", truth)]
    parts[-1] %= 100
    pattern = r"[\s./-]{1,3}".join([rf"0?{p}" for p in parts[:-1]] + [rf"(?:20)?{parts[-1]:02d}"])
    return re.search(rf"(?<!\d){pattern}(?!\d)", read) is not None


def has_price(read: str, truth: str) -> bool:
    lira, kurus = (re.findall(r"\d+", truth) + ["00"])[:2]
    return re.search(rf"(?<!\d){lira}\s?[.,]\s?{kurus:0<2}(?!\d)", read) is not None


def paddle_reader():
    try:
        from paddleocr import PaddleOCR
    except ImportError:
        return None
    ocr = PaddleOCR(
        lang="tr",
        use_doc_orientation_classify=False,
        use_doc_unwarping=False,
        use_textline_orientation=False,
    )
    return lambda path: "\n".join(t for page in ocr.predict(str(path)) for t in page["rec_texts"])


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("klasor", type=Path)
    folder = parser.parse_args().klasor

    with open(folder / "ornekler.csv", encoding="utf-8-sig", newline="") as f:
        rows = [r for r in csv.DictReader(f) if r["gercek_metin"] or r["gercek_skt"] or r["gercek_fiyat"]]
    if not rows:
        print("Doldurulmuş örnek yok: ornekler.csv içine gerçek metin, tarih veya fiyat yazın.")
        return 1

    read = paddle_reader()
    if read is None:
        print("PaddleOCR kurulu değil; yalnızca ML Kit puanlanıyor.\n")

    # (okuyucu, ambalaj) -> ölçü -> değerler
    scores = defaultdict(lambda: defaultdict(list))
    for row in rows:
        texts = {row["motor"]: (row["okunan_metin"], int(row["sure_ms"]))}
        if read is not None:
            start = time.perf_counter()
            text = read(folder / row["dosya"])
            texts["paddleocr"] = (text, round((time.perf_counter() - start) * 1000))
        for engine, (text, ms) in texts.items():
            for group in (row["ambalaj_tipi"], "TOPLAM"):
                s = scores[engine, group]
                s["ms"].append(ms)
                if row["gercek_metin"]:
                    s["kelime"].append(word_recall(text, row["gercek_metin"]))
                if row["gercek_skt"]:
                    s["skt"].append(has_date(text, row["gercek_skt"]))
                if row["gercek_fiyat"]:
                    s["fiyat"].append(has_price(text, row["gercek_fiyat"]))

    def cell(values, percent=True):
        if not values:
            return "-"
        mean = sum(values) / len(values)
        return f"%{mean * 100:.0f} ({len(values)})" if percent else f"{mean:.0f}"

    print(f"{'ambalaj':<14}{'okuyucu':<14}{'kelime':>12}{'skt':>12}{'fiyat':>12}{'ms':>8}")
    for engine, group in sorted(scores, key=lambda k: (k[1] == "TOPLAM", k[1], k[0])):
        s = scores[engine, group]
        print(
            f"{group:<14}{engine:<14}{cell(s['kelime']):>12}{cell(s['skt']):>12}"
            f"{cell(s['fiyat']):>12}{cell(s['ms'], percent=False):>8}"
        )
    return 0


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    sys.exit(main())
