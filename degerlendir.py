"""
Gerçek fotoğraflarla doğruluk ölçümü (internetten indirilen veri setleri).

veri/madeni  : github.com/ynsgkturk/CoinDetectionProject  (val, YOLO etiketli, 300 foto)
veri/banknot : github.com/ozgurshn/TurkishBanknoteDataset (test, 6 sınıf x 30 foto)

Kullanım:
    python degerlendir.py              # hızlı örneklem
    python degerlendir.py --tam        # tüm fotoğraflar
"""

from __future__ import annotations

import argparse
import sys
import time
from collections import Counter
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

VERI = Path(__file__).resolve().parent / "veri"
ETIKET = {0: "5kr", 1: "10kr", 2: "25kr", 3: "50kr", 4: "1TL"}
_motor = None


def _baslat() -> None:
    global _motor
    import cv2
    from hizlandir import tam_hiz
    from yolo_detector import YoloMoneyDetector

    tam_hiz()
    cv2.setNumThreads(1)
    _motor = YoloMoneyDetector()


def _isle(is_: tuple[str, str, dict]) -> tuple[str, str, dict, dict]:
    from camera import read_image

    tur, yol, gercek = is_
    _motor.reset_temporal()
    paralar, notlar = _motor.detect(read_image(yol))
    bulunan = Counter("m" + c.code for c in paralar) + Counter("b" + n.code for n in notlar)
    return tur, yol, gercek, dict(bulunan)


def isleri_topla(tam: bool) -> list:
    isler = []
    for p in sorted((VERI / "madeni/images").glob("*.jpg")):
        et = VERI / "madeni/labels" / (p.stem + ".txt")
        if et.exists():
            say = Counter("m" + ETIKET[int(s.split()[0])] for s in et.read_text().splitlines() if s.strip())
            isler.append(("madeni", str(p), dict(say)))
    isler = isler if tam else isler[::5]
    for d in sorted((VERI / "banknot").iterdir()):
        fotolar = sorted(d.glob("*.jpg"))
        isler += [("banknot", str(p), {f"b{d.name}TL": 1}) for p in (fotolar if tam else fotolar[::3])]
    return isler


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--tam", action="store_true", help="Tüm fotoğrafları kullan")
    ap.add_argument("--isci", type=int, default=3, help="Paralel süreç sayısı")
    ap.add_argument("--hatalar", action="store_true", help="Yanlış sonuçları listele")
    a = ap.parse_args()
    isler = isleri_topla(a.tam)
    if not isler:
        print("veri/ klasöründe fotoğraf yok.")
        return 1
    t0 = time.time()
    with ProcessPoolExecutor(a.isci, initializer=_baslat) as ex:
        sonuc = list(ex.map(_isle, isler, chunksize=4))

    for tur in ("madeni", "banknot"):
        alt = [s for s in sonuc if s[0] == tur]
        if not alt:
            continue
        tam_dogru = sum(g == b for _, _, g, b in alt)
        print(f"\n[{tur}] {len(alt)} foto | tüm sayımı tam doğru: {tam_dogru} (%{100 * tam_dogru / len(alt):.1f})")
        G, B, D = Counter(), Counter(), Counter()
        for _, _, g, b in alt:
            G.update(g); B.update(b); D.update(Counter(g) & Counter(b))
        for k in sorted(set(G) | set(B), key=lambda k: (k[0], len(k), k)):
            ad = ("madeni " if k[0] == "m" else "banknot ") + k[1:]
            print(f"   {ad:14s} gerçek={G[k]:4d} bulunan={B[k]:4d} doğru={D[k]:4d}")
        print(f"   duyarlılık=%{100 * sum(D.values()) / sum(G.values()):.1f}  kesinlik=%{100 * sum(D.values()) / max(1, sum(B.values())):.1f}")
        if a.hatalar:
            for _, y, g, b in alt:
                if g != b:
                    print("   HATA", Path(y).parent.name + "/" + Path(y).name, "gerçek", g, "bulunan", b)
    print(f"\nSüre: {time.time() - t0:.0f} sn")
    return 0


if __name__ == "__main__":
    sys.exit(main())
