"""
BlindVision-30 v2 (Tur 1) — NVIDIA RTX 3050 Ti GPU Üzerinde YOLO11s (416x416) Eğitimi.

Özellikler:
- YOLO11s derin sinir ağı (9.4M parametre — yan açı mobilya, merdiven dokusu ve
  uzak kırmızı/yeşil yaya ışıklarında YOLO11n'den belirgin biçimde üstün)
- 30 sınıf: Temiz `merdiven` (Ladder YOK!), `yaya_kirmizi` (28), `yaya_yesil` (29)
- Renk-korumalı çoğaltma (`hsv_h=0.008` -> kırmızı yaya ışığı asla yeşile/sarıya kaymaz;
  `flipud=0.0` -> üst kırmızı / alt yeşil lens sırası ve zemin yerçekimi korunur!)
- RTX 3050 Ti (4 GB VRAM) + 32 GB RAM için `batch=12`, `cache="ram"`, `amp=True`
"""
from __future__ import annotations

import json
import os
import sys
import time

import torch
from ultralytics import YOLO


def main() -> None:
    if len(sys.argv) < 2:
        print("Kullanım: python train_yolo11s_bv30_v2.py <blindvision30_v2.yaml> [epochs=42]")
        sys.exit(1)

    data_yaml = os.path.abspath(sys.argv[1])
    epochs = int(sys.argv[2]) if len(sys.argv) > 2 else 42
    work_dir = os.path.dirname(data_yaml)

    has_cuda = torch.cuda.is_available()
    device = 0 if has_cuda else "cpu"
    gpu_name = torch.cuda.get_device_name(0) if has_cuda else "CPU"
    print("=== BlindVision-30 v2 (Tur 1) — YOLO11s Derin Eğitim ===", flush=True)
    print(f"Cihaz   : {device} ({gpu_name})", flush=True)
    print(f"Veri    : {data_yaml}", flush=True)
    print(f"Epoch   : {epochs} | Mimari: YOLO11s | Giriş: 416x416 | AMP: {has_cuda}", flush=True)

    t0 = time.time()
    model = YOLO("yolo11s.pt")

    results = model.train(
        data=data_yaml,
        epochs=epochs,
        imgsz=416,
        batch=12 if has_cuda else 6,
        amp=has_cuda,
        cache="ram" if has_cuda else False,
        device=device,
        workers=0 if has_cuda else 2,
        optimizer="AdamW",
        lr0=0.0015,
        lrf=0.01,
        cos_lr=True,
        warmup_epochs=3.0,
        patience=14,
        project=os.path.join(work_dir, "runs"),
        name="yolo11s_bv30_r1",
        exist_ok=True,
        # Renk-korumalı & yerçekimi-uyumlu görme engelli çoğaltmaları
        hsv_h=0.008,       # Kırmızı/yeşil yaya ışığı renk tonu korunur!
        hsv_s=0.45,
        hsv_v=0.45,
        degrees=10.0,
        translate=0.12,
        scale=0.50,
        perspective=0.0005,
        fliplr=0.5,
        flipud=0.0,        # Üst lens kırmızı / alt lens yeşil ve yerçekimi korunur!
        mosaic=1.0,
        mixup=0.08,
        erasing=0.22,
        close_mosaic=10,
        plots=False,
        verbose=True,
    )

    best_pt = os.path.join(str(results.save_dir), "weights", "best.pt")
    if not os.path.exists(best_pt):
        print("HATA: Tur 1 best.pt bulunamadı!", file=sys.stderr)
        sys.exit(2)

    val_model = YOLO(best_pt)
    metrics = val_model.val(data=data_yaml, imgsz=416, batch=12 if has_cuda else 6, device=device, plots=False)
    elapsed_min = (time.time() - t0) / 60.0

    r1_summary = {
        "stage": "round1_yolo11s_bv30",
        "best_pt": best_pt,
        "epochs": epochs,
        "train_minutes": round(elapsed_min, 2),
        "mAP50": round(float(metrics.box.map50), 4),
        "mAP50_95": round(float(metrics.box.map), 4),
        "precision": round(float(metrics.box.mp), 4),
        "recall": round(float(metrics.box.mr), 4),
    }
    out_json = os.path.join(work_dir, "round1_summary.json")
    with open(out_json, "w", encoding="utf-8") as f:
        json.dump(r1_summary, f, indent=2, ensure_ascii=False)

    print("\n=== TUR 1 EĞİTİM TAMAMLANDI ===", flush=True)
    print(json.dumps(r1_summary, indent=2, ensure_ascii=False), flush=True)


if __name__ == "__main__":
    main()
