"""
2. Aşama Madeni Para Yüksek Çözünürlüklü Kırpma Sınıflandırıcısı (YOLOv11n-cls — 7 Sınıf)
Veri Toplama ve Eğitim Aracı: `5kr, 10kr, 25kr, 50kr, 1TL, 5TL, not_coin`.

Neden 2 Aşamalı?
- Aşama-1 YOLO (`tr_coins_yolov8.onnx`) paranın yerini bulur; bu Aşama-2 modeli ise
  orijinal yüksek çözünürlüklü kamera karesinden sıkıca kırpılan madeni parayı
  mesafeden %100 bağımsız olarak (hem yazı hem tura yüzü, demir 5 TL ve para-dışı
  kapak/düğme reddi dahil) sınıflandırır.

Kullanım:
  # 1) Canlı kameradan madeni para kırpmaları topla (0:not_coin, 1:5kr, 2:10kr, 3:25kr, 4:50kr, 5:1TL, 6:5TL)
  python train_coin_cls.py --collect --source 0

  # 2) Hazır klasörden kırpma aktar
  python train_coin_cls.py --import-dir C:\\fotolar\\5tl_demir --label 5TL

  # 3) Veri seti durumunu kontrol et
  python train_coin_cls.py --check-only

  # 4) 7 sınıflı YOLOv11n-cls modelini eğit ve models/tr_coins_cls_yolo11.tflite olarak kur
  python train_coin_cls.py --epochs 35 --imgsz 224 --install
"""

from __future__ import annotations

import argparse
import hashlib
import json
import random
import shutil
import sys
import time
from pathlib import Path
from typing import Dict, List, Optional, Tuple

import cv2
import numpy as np

from camera import FrameStream, IMAGE_EXTENSIONS, parse_camera_source
from yolo_detector import (
    COIN_CLS_CODES_7,
    DEFAULT_COIN_CLS_LABELS,
    DEFAULT_COIN_CLS_TFLITE,
    NOT_COIN_CODE,
    YoloMoneyDetector,
    _crop_banknote_context,
)

BASE_DIR = Path(__file__).resolve().parent
DEFAULT_DATASET_DIR = BASE_DIR / "dataset_coin_cls"
DEFAULT_RUNS_DIR = BASE_DIR / "runs_coin_cls"

KEY_TO_COIN_CLASS: Dict[int, str] = {
    ord("0"): NOT_COIN_CODE,
    ord("1"): "5kr",
    ord("2"): "10kr",
    ord("3"): "25kr",
    ord("4"): "50kr",
    ord("5"): "1TL",
    ord("6"): "5TL",
}


def ensure_dirs(dataset_dir: Path) -> None:
    for split in ("train", "val"):
        for cls_name in COIN_CLS_CODES_7:
            (dataset_dir / split / cls_name).mkdir(parents=True, exist_ok=True)


def dataset_stats(dataset_dir: Path) -> Dict[str, Tuple[int, int]]:
    out: Dict[str, Tuple[int, int]] = {}
    for cls_name in COIN_CLS_CODES_7:
        tr_d = dataset_dir / "train" / cls_name
        va_d = dataset_dir / "val" / cls_name
        tr_n = len([p for p in tr_d.glob("*") if p.is_file()]) if tr_d.exists() else 0
        va_n = len([p for p in va_d.glob("*") if p.is_file()]) if va_d.exists() else 0
        out[cls_name] = (tr_n, va_n)
    return out


def print_stats(stats: Dict[str, Tuple[int, int]]) -> None:
    print("\n=== Madeni Para 2. Asama Veri Seti (7 Sinif) ===")
    tot_tr = tot_va = 0
    for cls_name, (tr_n, va_n) in stats.items():
        tot_tr += tr_n
        tot_va += va_n
        print(f"  {cls_name:<10} | train: {tr_n:>4} | val: {va_n:>4}")
    print(f"  {'TOPLAM':<10} | train: {tot_tr:>4} | val: {tot_va:>4}\n")


def pick_split(dataset_dir: Path, cls_name: str, val_ratio: float = 0.2) -> str:
    tr = len(list((dataset_dir / "train" / cls_name).glob("*.jpg")))
    va = len(list((dataset_dir / "val" / cls_name).glob("*.jpg")))
    total = tr + va
    if total == 0:
        return "train"
    return "val" if (va / float(total + 1)) < val_ratio else "train"


def save_coin_crop(
    dataset_dir: Path,
    cls_name: str,
    crop_bgr: np.ndarray,
    img_size: int = 224,
    val_ratio: float = 0.2,
    tag: str = "cam",
) -> Path:
    split = pick_split(dataset_dir, cls_name, val_ratio=val_ratio)
    resized = cv2.resize(crop_bgr, (img_size, img_size), interpolation=cv2.INTER_AREA)
    stamp = int(time.time() * 1000)
    rand_hex = f"{random.randint(0, 0xFFFF):04x}"
    out_p = dataset_dir / split / cls_name / f"{cls_name}_{tag}_{stamp}_{rand_hex}.jpg"
    cv2.imwrite(str(out_p), resized, [int(cv2.IMWRITE_JPEG_QUALITY), 90])
    return out_p


def import_coin_folder(import_dir: Path, label: str, dataset_dir: Path, img_size: int, val_ratio: float) -> int:
    if label not in COIN_CLS_CODES_7:
        print(f"[HATA] Gecersiz etiket: {label}. Gecerli siniflar: {', '.join(COIN_CLS_CODES_7)}")
        return 1
    if not import_dir.exists():
        print(f"[HATA] Klasor bulunamadi: {import_dir}")
        return 1

    ensure_dirs(dataset_dir)
    files = [p for p in sorted(import_dir.rglob("*")) if p.is_file() and p.suffix.lower() in IMAGE_EXTENSIONS]
    added = 0
    for p in files:
        img = cv2.imread(str(p))
        if img is None or img.size == 0:
            continue
        h_hex = hashlib.md5(p.read_bytes()).hexdigest()[:8]
        split = pick_split(dataset_dir, label, val_ratio=val_ratio)
        resized = cv2.resize(img, (img_size, img_size), interpolation=cv2.INTER_AREA)
        out_p = dataset_dir / split / label / f"{label}_imp_{h_hex}.jpg"
        cv2.imwrite(str(out_p), resized, [int(cv2.IMWRITE_JPEG_QUALITY), 90])
        added += 1

    st = dataset_stats(dataset_dir)
    print(f"[TAMAM] {added} kirpma '{label}' sinifina eklendi (train={st[label][0]}, val={st[label][1]})")
    return 0


def run_collector(source_str: str, dataset_dir: Path, img_size: int, val_ratio: float, rotate_deg: int) -> int:
    ensure_dirs(dataset_dir)
    stream = FrameStream(source=parse_camera_source(source_str), width=1280, height=720, rotate_deg=rotate_deg)
    ok, msg = stream.open()
    print(f"[Kamera] {msg}")
    if not ok:
        return 1

    # Aşama-1 madeni para konum bulucuyu orta eşikle (0.30) aç -> yüksek çözünürlüklü kutu kırp!
    yolo = YoloMoneyDetector(coin_conf=0.30, confirm_frames=1)
    flash_msg = ""
    flash_until = 0.0
    win = "Madeni Para 2. Asama Veri Toplayici (0:ParaDegil 1:5kr 2:10kr 3:25kr 4:50kr 5:1TL 6:5TL Q:Cikis)"
    cv2.namedWindow(win, cv2.WINDOW_NORMAL)

    print("\n[Tus Takimi] Parayi farkli mesafe (yakin + uzak) ve acilarda gosterip ilgili tusa basin:")
    print("  0: not_coin (kapak, dugme, yuzuk, parmak, masa dokusu)")
    print("  1: 5kr | 2: 10kr | 3: 25kr | 4: 50kr | 5: 1TL | 6: 5TL (Demir) | Q: Cikis\n")

    try:
        while True:
            ok, frame = stream.read()
            if not ok or frame is None:
                time.sleep(0.02)
                continue

            now = time.monotonic()
            vis = frame.copy()
            h, w = vis.shape[:2]

            # Aşama-1 ham madeni para kutusu bul
            s1_boxes: List[Tuple[float, float, float, float, float, str]] = []
            if yolo._coin_onnx is not None:
                s1_boxes = yolo._coin_onnx.predict(frame, conf_thr=0.30, iou_thr=0.45)
                s1_boxes.sort(key=lambda b: b[4], reverse=True)
                for idx, (x1, y1, x2, y2, conf, raw_lbl) in enumerate(s1_boxes):
                    col = (80, 255, 130) if idx == 0 else (90, 180, 255)
                    cv2.rectangle(vis, (int(x1), int(y1)), (int(x2), int(y2)), col, 2)
                    cv2.putText(
                        vis,
                        f"S1:{raw_lbl} {int(x2-x1)}px",
                        (int(x1), max(18, int(y1) - 6)),
                        cv2.FONT_HERSHEY_SIMPLEX,
                        0.5,
                        col,
                        1,
                        cv2.LINE_AA,
                    )

            # Merkez hedef karesi (S1 kutu bulamazsa yedek)
            side = max(72, int(round(min(h, w) * 0.24)))
            cx0, cy0 = (w - side) // 2, (h - side) // 2
            cv2.rectangle(vis, (cx0, cy0), (cx0 + side, cy0 + side), (200, 210, 220), 1)

            st = dataset_stats(dataset_dir)
            summary = " | ".join(f"{k}:{v[0]+v[1]}" for k, v in st.items())
            cv2.rectangle(vis, (0, 0), (w, 52), (20, 24, 32), -1)
            cv2.putText(vis, summary, (12, 21), cv2.FONT_HERSHEY_SIMPLEX, 0.48, (235, 242, 250), 1, cv2.LINE_AA)
            cv2.putText(
                vis,
                "0:not_coin  1:5kr  2:10kr  3:25kr  4:50kr  5:1TL  6:5TL (Yakin + uzak farkli mesafelerde kaydedin)",
                (12, 43),
                cv2.FONT_HERSHEY_SIMPLEX,
                0.44,
                (130, 235, 175),
                1,
                cv2.LINE_AA,
            )

            if now < flash_until and flash_msg:
                cv2.rectangle(vis, (14, 60), (w - 14, 94), (40, 175, 95), -1)
                cv2.putText(vis, flash_msg, (24, 83), cv2.FONT_HERSHEY_SIMPLEX, 0.58, (255, 255, 255), 2, cv2.LINE_AA)

            cv2.imshow(win, vis)
            key = cv2.waitKey(1) & 0xFF
            if key in (ord("q"), ord("Q"), 27):
                break
            elif key in KEY_TO_COIN_CLASS:
                cls_name = KEY_TO_COIN_CLASS[key]
                if s1_boxes:
                    x1, y1, x2, y2, _, _ = s1_boxes[0]
                    crop = _crop_banknote_context(frame, x1, y1, x2, y2, scale=1.20, square=True)
                else:
                    crop = frame[cy0 : cy0 + side, cx0 : cx0 + side]
                out_p = save_coin_crop(dataset_dir, cls_name, crop, img_size=img_size, val_ratio=val_ratio)
                flash_msg = f"KAYDEDILDI: {cls_name} -> {out_p.parent.parent.name}/{cls_name}"
                flash_until = now + 1.1
                print(f"[Kayit] {out_p}")
    finally:
        stream.close()
        cv2.destroyAllWindows()

    return 0


def train_coin_classifier(
    dataset_dir: Path,
    base_weights: str,
    epochs: int,
    imgsz: int,
    batch: int,
    min_per_class: int,
    install_model: bool,
) -> int:
    stats = dataset_stats(dataset_dir)
    print_stats(stats)
    missing = [k for k, (tr, va) in stats.items() if tr < min_per_class or va < max(2, min_per_class // 5)]
    if missing:
        print(f"[HATA] Eksik veri olan siniflar: {', '.join(missing)}")
        print(f"       Her sinifta en az {min_per_class} train ve {max(2, min_per_class // 5)} val goruntusu gerekir.")
        print("       Once 'python train_coin_cls.py --collect --source 0' ile ornek toplayin.")
        return 1

    import torch
    from ultralytics import YOLO

    device = "0" if torch.cuda.is_available() else "cpu"
    print(f"[Egitim] Cihaz: {device} | Taban: {base_weights} | Epochs: {epochs} | Boyut: {imgsz}x{imgsz}")

    model = YOLO(base_weights)
    results = model.train(
        data=str(dataset_dir),
        epochs=epochs,
        imgsz=imgsz,
        batch=batch,
        device=device,
        project=str(DEFAULT_RUNS_DIR),
        name="coin_7cls",
        exist_ok=True,
        # Tam 360 derece donme + isik degisimi (madeni para her acida olabilir!)
        degrees=180.0,
        fliplr=0.5,
        flipud=0.5,
        hsv_h=0.015,
        hsv_s=0.35,
        hsv_v=0.35,
        erasing=0.15,
        patience=10,
        verbose=True,
    )

    best_pt = Path(results.save_dir) / "weights" / "best.pt"
    if not best_pt.exists():
        print(f"[HATA] Egitilmis model bulunamadi: {best_pt}")
        return 1

    trained = YOLO(str(best_pt))
    val_m = trained.val(data=str(dataset_dir), imgsz=imgsz, device=device)
    names_map = trained.names
    ordered_labels = [names_map[i] for i in sorted(names_map.keys())]
    print(f"\n[Sonuc] Madeni Para Top-1 Dogruluk: %{val_m.top1 * 100:.2f} | Siniflar: {ordered_labels}")

    try:
        exported = trained.export(format="tflite", imgsz=imgsz)
        exp_p = Path(str(exported))
        if exp_p.is_dir():
            cands = sorted(exp_p.glob("*float32.tflite")) or sorted(exp_p.glob("*.tflite"))
            tflite_path = cands[0] if cands else None
        else:
            tflite_path = exp_p if exp_p.exists() else None
    except Exception as exc:
        print(f"[UYARI] TFLite export basarisiz: {exc}")
        print("        Ipucu: pip install onnx2tf tensorflow")
        return 0

    if tflite_path is None:
        print(f"[Bilgi] PyTorch modeli hazir: {best_pt}")
        return 0

    print(f"[Export] Yeni madeni para Aşama-2 modeli: {tflite_path} ({tflite_path.stat().st_size / 1e6:.2f} MB)")
    if install_model:
        shutil.copy2(tflite_path, DEFAULT_COIN_CLS_TFLITE)
        DEFAULT_COIN_CLS_LABELS.write_text(json.dumps(ordered_labels, indent=2, ensure_ascii=False), encoding="utf-8")
        print(f"[KURULDU] Aktif model: {DEFAULT_COIN_CLS_TFLITE}")
        print(f"[KURULDU] Etiketler  : {DEFAULT_COIN_CLS_LABELS}")
    else:
        print(f"[Bilgi] Kurmak icin '--install' ile calistirin veya dosyayi {DEFAULT_COIN_CLS_TFLITE} konumuna kopyalayin.")
    return 0


def build_arg_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description="2. asama madeni para kirpma siniflandiricisi (YOLOv11n-cls) veri toplama ve egitim araci.")
    p.add_argument("--dataset", default=str(DEFAULT_DATASET_DIR), help="Veri seti klasoru (varsayilan: dataset_coin_cls)")
    p.add_argument("--collect", action="store_true", help="Canli kameradan madeni para kirpmalari topla")
    p.add_argument("--source", default="0", help="Kamera indeksi veya IP Webcam URL")
    p.add_argument("--rotate", type=int, choices=[0, 90, 180, 270], default=0, help="Kare dondurme acisi")
    p.add_argument("--import-dir", default=None, help="Hazir kirpma klasorunu veri setine aktar")
    p.add_argument("--label", default=None, help="--import-dir icin etiket (5kr, 10kr, 25kr, 50kr, 1TL, 5TL, not_coin)")
    p.add_argument("--weights", default="yolo11n-cls.pt", help="Baslangic agirliklari")
    p.add_argument("--epochs", type=int, default=35, help="Epoch sayisi (varsayilan: 35)")
    p.add_argument("--imgsz", type=int, default=224, help="Giris boyutu (varsayilan: 224)")
    p.add_argument("--batch", type=int, default=16, help="Batch boyutu (varsayilan: 16)")
    p.add_argument("--val-ratio", type=float, default=0.2, help="Dogrulama orani (varsayilan: 0.2)")
    p.add_argument("--min-per-class", type=int, default=10, help="Sinif basina minimum goruntu")
    p.add_argument("--install", action="store_true", help="Egitilen TFLite modelini models/ icine otomatik kur")
    p.add_argument("--check-only", action="store_true", help="Sadece veri seti durumunu yazdir")
    return p


def main(argv: Optional[List[str]] = None) -> int:
    args = build_arg_parser().parse_args(argv)
    dataset_dir = Path(args.dataset)
    if args.import_dir:
        if not args.label:
            print("[HATA] --import-dir ile --label zorunludur (orn: --label 5TL).")
            return 1
        return import_coin_folder(Path(args.import_dir), args.label, dataset_dir, args.imgsz, args.val_ratio)
    if args.collect:
        return run_collector(args.source, dataset_dir, args.imgsz, args.val_ratio, args.rotate)
    if args.check_only:
        st = dataset_stats(dataset_dir)
        print_stats(st)
        ok = all(tr >= args.min_per_class and va >= max(2, args.min_per_class // 5) for tr, va in st.values())
        print("DURUM:", "EGITIME HAZIR" if ok else "EKSIK VERI VAR")
        return 0 if ok else 1
    return train_coin_classifier(
        dataset_dir=dataset_dir,
        base_weights=args.weights,
        epochs=args.epochs,
        imgsz=args.imgsz,
        batch=args.batch,
        min_per_class=args.min_per_class,
        install_model=args.install,
    )


if __name__ == "__main__":
    sys.exit(main())
