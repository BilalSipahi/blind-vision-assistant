"""
7 Sınıflı Banknot + 'not_money' (Para Değil) Veri Toplama ve Hard-Negative Mining Aracı.

Kullanım örnekleri:
  # 1) Canlı kamera ile hızlı veri toplama (0: not_money, 1-6: 5..200 TL, A: Otomatik Hard-Negative)
  python collect_training_data.py --source 0

  # 2) Telefonunuzla çektiğiniz fotoğraf klasörünü küçültüp (320x320) veri setine aktarma
  python collect_training_data.py --import-dir C:\\fotolar\\para_degil --label not_money
  python collect_training_data.py --import-dir C:\\fotolar\\50tl --label 50TL

Çıktı klasör yapısı (Ultralytics YOLO-cls standardı):
  dataset_banknote_cls/
    train/  -> 5TL, 10TL, 20TL, 50TL, 100TL, 200TL, not_money
    val/    -> 5TL, 10TL, 20TL, 50TL, 100TL, 200TL, not_money
"""

from __future__ import annotations

import argparse
import hashlib
import random
import sys
import time
from pathlib import Path
from typing import Dict, List, Optional, Tuple

import cv2
import numpy as np

from camera import FrameStream, IMAGE_EXTENSIONS, parse_camera_source
from yolo_detector import (
    BANKNOTE_CLS_CODES_7,
    NOT_MONEY_CODE,
    YoloMoneyDetector,
    _crop_banknote_context,
)

BASE_DIR = Path(__file__).resolve().parent
DEFAULT_DATASET_DIR = BASE_DIR / "dataset_banknote_cls"

KEY_TO_CLASS: Dict[int, str] = {
    ord("0"): NOT_MONEY_CODE,
    ord("1"): "5TL",
    ord("2"): "10TL",
    ord("3"): "20TL",
    ord("4"): "50TL",
    ord("5"): "100TL",
    ord("6"): "200TL",
}


def ensure_dataset_dirs(dataset_dir: Path) -> None:
    for split in ("train", "val"):
        for cls_name in BANKNOTE_CLS_CODES_7:
            (dataset_dir / split / cls_name).mkdir(parents=True, exist_ok=True)


def count_dataset_samples(dataset_dir: Path) -> Dict[str, Tuple[int, int]]:
    counts: Dict[str, Tuple[int, int]] = {}
    for cls_name in BANKNOTE_CLS_CODES_7:
        tr = len(list((dataset_dir / "train" / cls_name).glob("*.jpg")))
        va = len(list((dataset_dir / "val" / cls_name).glob("*.jpg")))
        counts[cls_name] = (tr, va)
    return counts


def choose_split(dataset_dir: Path, cls_name: str, val_ratio: float = 0.2) -> str:
    tr = len(list((dataset_dir / "train" / cls_name).glob("*.jpg")))
    va = len(list((dataset_dir / "val" / cls_name).glob("*.jpg")))
    total = tr + va
    if total == 0:
        return "train"
    return "val" if (va / float(total + 1)) < val_ratio else "train"


def save_crop(
    dataset_dir: Path,
    cls_name: str,
    crop_bgr: np.ndarray,
    img_size: int = 320,
    val_ratio: float = 0.2,
    tag: str = "cam",
) -> Path:
    split = choose_split(dataset_dir, cls_name, val_ratio=val_ratio)
    resized = cv2.resize(crop_bgr, (img_size, img_size), interpolation=cv2.INTER_AREA)
    stamp = int(time.time() * 1000)
    rand_hex = f"{random.randint(0, 0xFFFF):04x}"
    out_path = dataset_dir / split / cls_name / f"{cls_name}_{tag}_{stamp}_{rand_hex}.jpg"
    cv2.imwrite(str(out_path), resized, [int(cv2.IMWRITE_JPEG_QUALITY), 88])
    return out_path


def center_square_crop(frame_bgr: np.ndarray, frac: float = 0.65) -> np.ndarray:
    h, w = frame_bgr.shape[:2]
    side = max(64, int(round(min(h, w) * frac)))
    x0 = max(0, (w - side) // 2)
    y0 = max(0, (h - side) // 2)
    return frame_bgr[y0 : y0 + side, x0 : x0 + side]


def import_folder(
    import_dir: Path,
    label: str,
    dataset_dir: Path,
    img_size: int = 320,
    val_ratio: float = 0.2,
) -> int:
    if label not in BANKNOTE_CLS_CODES_7:
        print(f"[HATA] Gecersiz etiket: {label}. Gecerli siniflar: {', '.join(BANKNOTE_CLS_CODES_7)}")
        return 1
    if not import_dir.exists():
        print(f"[HATA] Klasor bulunamadi: {import_dir}")
        return 1

    ensure_dataset_dirs(dataset_dir)
    files = [p for p in sorted(import_dir.rglob("*")) if p.is_file() and p.suffix.lower() in IMAGE_EXTENSIONS]
    if not files:
        print(f"[UYARI] Klasorde desteklenen goruntu bulunamadi: {import_dir}")
        return 1

    added = 0
    for p in files:
        img = cv2.imread(str(p))
        if img is None or img.size == 0:
            continue
        # Tekrarlanan kopyalari ayni dosya adina indirgemek icin kisa hash
        h_hex = hashlib.md5(p.read_bytes()).hexdigest()[:8]
        split = choose_split(dataset_dir, label, val_ratio=val_ratio)
        resized = cv2.resize(img, (img_size, img_size), interpolation=cv2.INTER_AREA)
        out_path = dataset_dir / split / label / f"{label}_imp_{h_hex}.jpg"
        cv2.imwrite(str(out_path), resized, [int(cv2.IMWRITE_JPEG_QUALITY), 88])
        added += 1

    counts = count_dataset_samples(dataset_dir)
    tr, va = counts[label]
    print(f"[TAMAM] {added} goruntu '{label}' sinifina eklendi (train={tr}, val={va}) -> {dataset_dir}")
    return 0


def run_live_collector(
    source_str: str,
    dataset_dir: Path,
    img_size: int = 320,
    val_ratio: float = 0.2,
    rotate_deg: int = 0,
) -> int:
    ensure_dataset_dirs(dataset_dir)
    source = parse_camera_source(source_str)
    stream = FrameStream(source=source, width=1280, height=720, rotate_deg=rotate_deg)
    ok, msg = stream.open()
    print(f"[Kamera] {msg}")
    if not ok:
        return 1

    # Hard-negative yakalamak icin Aşama-1 banknot modelini dusuk esikle (0.14) hazirla
    yolo = YoloMoneyDetector(banknote_conf=0.14, confirm_frames=1)
    auto_neg = False
    last_auto_ts = 0.0
    flash_msg = ""
    flash_until = 0.0

    win = "Veri Toplayici (0:ParaDegil | 1-6:5..200TL | A:OtoNegatif | Q:Cikis)"
    cv2.namedWindow(win, cv2.WINDOW_NORMAL)

    print("\n[Tus Takimi]")
    print("  0: not_money (el, masa, telefon, kart, kapak, kitap vb.)")
    print("  1: 5TL | 2: 10TL | 3: 20TL | 4: 50TL | 5: 100TL | 6: 200TL")
    print("  A: Otomatik Hard-Negative Modu (masada PARA YOKKEN acin — sahte kutulari otomatik kaydeder!)")
    print("  Q / ESC: Cikis\n")

    try:
        while True:
            ok, frame = stream.read()
            if not ok or frame is None:
                time.sleep(0.02)
                continue

            now = time.monotonic()
            vis = frame.copy()
            h, w = vis.shape[:2]

            # Merkez hedef karesini çiz
            side = max(64, int(round(min(h, w) * 0.65)))
            cx0, cy0 = (w - side) // 2, (h - side) // 2
            cv2.rectangle(vis, (cx0, cy0), (cx0 + side, cy0 + side), (80, 230, 255), 2)

            # Aşama-1 ham kutularını göster (özellikle hard-negative yakalamak için çok yararlı)
            s1_boxes: List[Tuple[float, float, float, float, float, str]] = []
            if yolo._banknote_runner is not None:
                s1_boxes = yolo._banknote_runner.predict(frame, conf_thr=0.14, iou_thr=0.45)
                for x1, y1, x2, y2, conf, raw_lbl in s1_boxes:
                    cv2.rectangle(vis, (int(x1), int(y1)), (int(x2), int(y2)), (70, 120, 255), 2)
                    cv2.putText(
                        vis,
                        f"S1:{raw_lbl} %{int(conf * 100)}",
                        (int(x1), max(18, int(y1) - 6)),
                        cv2.FONT_HERSHEY_SIMPLEX,
                        0.55,
                        (70, 120, 255),
                        2,
                        cv2.LINE_AA,
                    )

            # Otomatik Hard-Negative Mining (saniyede en fazla 2 kırpma)
            if auto_neg and (now - last_auto_ts) >= 0.50:
                last_auto_ts = now
                if s1_boxes:
                    x1, y1, x2, y2, _, _ = s1_boxes[0]
                    crop = _crop_banknote_context(frame, x1, y1, x2, y2, scale=1.28, square=True)
                    save_crop(dataset_dir, NOT_MONEY_CODE, crop, img_size=img_size, val_ratio=val_ratio, tag="hardneg")
                    flash_msg = "HARD-NEGATIVE kaydedildi (sahte S1 kutusu)"
                else:
                    crop = center_square_crop(frame, frac=random.uniform(0.45, 0.72))
                    save_crop(dataset_dir, NOT_MONEY_CODE, crop, img_size=img_size, val_ratio=val_ratio, tag="bg")
                    flash_msg = "Arka plan (not_money) kaydedildi"
                flash_until = now + 0.9

            # Üst bilgi şeridi
            counts = count_dataset_samples(dataset_dir)
            summary = " | ".join(f"{k}:{v[0]+v[1]}" for k, v in counts.items())
            cv2.rectangle(vis, (0, 0), (w, 56), (20, 24, 32), -1)
            cv2.putText(vis, summary, (12, 22), cv2.FONT_HERSHEY_SIMPLEX, 0.48, (235, 242, 250), 1, cv2.LINE_AA)
            mode_txt = "OTO HARD-NEGATIVE ACIK (Masada para olmamali!)" if auto_neg else "0:ParaDegil  1:5TL  2:10TL  3:20TL  4:50TL  5:100TL  6:200TL  A:OtoNegatif"
            mode_col = (80, 110, 255) if auto_neg else (130, 235, 175)
            cv2.putText(vis, mode_txt, (12, 46), cv2.FONT_HERSHEY_SIMPLEX, 0.46, mode_col, 1, cv2.LINE_AA)

            if now < flash_until and flash_msg:
                cv2.rectangle(vis, (14, 66), (w - 14, 102), (40, 175, 95), -1)
                cv2.putText(vis, flash_msg, (24, 91), cv2.FONT_HERSHEY_SIMPLEX, 0.62, (255, 255, 255), 2, cv2.LINE_AA)

            cv2.imshow(win, vis)
            key = cv2.waitKey(1) & 0xFF
            if key in (ord("q"), ord("Q"), 27):
                break
            elif key in (ord("a"), ord("A")):
                auto_neg = not auto_neg
                flash_msg = f"Otomatik Hard-Negative: {'ACIK' if auto_neg else 'KAPALI'}"
                flash_until = now + 1.5
            elif key in KEY_TO_CLASS:
                cls_name = KEY_TO_CLASS[key]
                # Banknot öğretiliyorsa ve S1 kutusu varsa kutuyu, yoksa merkez kareyi kaydet
                if s1_boxes:
                    x1, y1, x2, y2, _, _ = s1_boxes[0]
                    crop = _crop_banknote_context(frame, x1, y1, x2, y2, scale=1.28, square=True)
                else:
                    crop = center_square_crop(frame, frac=0.65)
                out_p = save_crop(dataset_dir, cls_name, crop, img_size=img_size, val_ratio=val_ratio)
                flash_msg = f"KAYDEDILDI: {cls_name} -> {out_p.parent.parent.name}/{cls_name}"
                flash_until = now + 1.2
                print(f"[Kayit] {out_p}")
    finally:
        stream.close()
        cv2.destroyAllWindows()

    return 0


def build_arg_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description="7 sinifli (not_money dahil) banknot siniflandirici veri toplama araci.")
    p.add_argument("--dataset", default=str(DEFAULT_DATASET_DIR), help="Veri seti kok klasoru (varsayilan: dataset_banknote_cls)")
    p.add_argument("--source", default="0", help="Canli kamera indeksi veya IP Webcam URL")
    p.add_argument("--rotate", type=int, choices=[0, 90, 180, 270], default=0, help="Kare dondurme acisi")
    p.add_argument("--img-size", type=int, default=320, help="Kaydedilecek kirpma boyutu (px, varsayilan: 320)")
    p.add_argument("--val-ratio", type=float, default=0.2, help="Dogrulama (val) orani (varsayilan: 0.2)")
    p.add_argument("--import-dir", default=None, help="Hazir fotograf klasorunden toplu ice aktar")
    p.add_argument("--label", default=None, help="--import-dir icin sinif etiketi (5TL, 10TL, ..., not_money)")
    return p


def main(argv: Optional[List[str]] = None) -> int:
    args = build_arg_parser().parse_args(argv)
    dataset_dir = Path(args.dataset)
    if args.import_dir:
        if not args.label:
            print("[HATA] --import-dir ile birlikte --label belirtmelisiniz (orn: --label not_money).")
            return 1
        return import_folder(Path(args.import_dir), args.label, dataset_dir, args.img_size, args.val_ratio)
    return run_live_collector(args.source, dataset_dir, args.img_size, args.val_ratio, args.rotate)


if __name__ == "__main__":
    sys.exit(main())
