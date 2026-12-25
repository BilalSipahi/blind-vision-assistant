"""
Fotoğraftaki Türk Lirası paraları sayar, toplar ve Excel'e yazar (kamera gerekmez).

    python fotodan_excel.py masa.jpg
    python fotodan_excel.py fotograflar_klasoru --excel sonuc.xlsx

Her fotoğraf için Excel'e bir satır eklenir; işaretli görüntü "sonuclar" klasörüne kaydedilir.
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

import cv2

from camera import IMAGE_EXTENSIONS, read_image
from classifier import MoneyClassifier
from config import DEFAULT_EXCEL_FILE, DENOM_BY_CODE
from excel_logger import ExcelMoneyLogger
from ui import draw_detected_money
from yolo_detector import YoloMoneyDetector


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Fotoğraftaki TL paraları sayıp Excel'e yazar.")
    ap.add_argument("yol", nargs="+", type=Path, help="Fotoğraf veya klasör")
    ap.add_argument("--excel", default=DEFAULT_EXCEL_FILE)
    ap.add_argument("--sonuc", type=Path, default=Path("sonuclar"), help="İşaretli görüntü klasörü")
    a = ap.parse_args(argv)

    fotolar: list[Path] = []
    for y in a.yol:
        fotolar += sorted(p for p in y.iterdir() if p.suffix.lower() in IMAGE_EXTENSIONS) if y.is_dir() else [y]
    if not fotolar:
        print("Fotoğraf bulunamadı.")
        return 1

    motor = YoloMoneyDetector()
    if not motor.is_ready:
        print("Modeller yüklenemedi:", "; ".join(motor.load_errors))
        return 1
    kayit = ExcelMoneyLogger(excel_path=a.excel)
    a.sonuc.mkdir(parents=True, exist_ok=True)
    hata = False
    for p in fotolar:
        img = read_image(p)
        if img is None:
            print(f"{p.name}: fotoğraf okunamadı")
            hata = True
            continue
        motor.reset_temporal()
        paralar, notlar = motor.detect(img)
        adet, toplam = MoneyClassifier().summarize(paralar, notlar)
        dokum = ", ".join(f"{n} x {DENOM_BY_CODE[k].label}" for k, n in adet.items() if n) or "para bulunamadı"
        print(f"{p.name}: {toplam:.2f} TL  ({dokum})")
        cizim = draw_detected_money(img, paralar, notlar)
        cv2.imencode(".jpg", cizim)[1].tofile(str(a.sonuc / f"{p.stem}_sonuc.jpg"))
        if paralar or notlar:
            kayit.log(counts=adet, total_tl=toplam)
    if not kayit.try_flush():
        print(f"UYARI: {kayit.last_error} Dosyayı kapatıp tekrar deneyin (yedek: {kayit.backup_csv_path.name}).")
        return 1
    print(f"Excel: {kayit.excel_path.resolve()}")
    return 1 if hata else 0


if __name__ == "__main__":
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")
    sys.exit(main())
