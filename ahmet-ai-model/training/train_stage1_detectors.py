import json
import time
from pathlib import Path
import torch
from ultralytics import YOLO

SCRATCH = Path(r"C:\Users\ameli\.gemini\antigravity\brain\c43c4ac1-b237-405c-b3de-560949702d6c\scratch")
BASE = SCRATCH / "currency_v2"
DATA_YAML = BASE / "yolo_ds" / "data.yaml"
OUT_DIR = BASE / "stage1_models"
OUT_DIR.mkdir(parents=True, exist_ok=True)

def train_detector(model_weight: str, run_name: str, epochs: int, batch: int = 8):
    print(f"\n============================================================", flush=True)
    print(f"TRAINING STAGE-1 DETECTOR: {run_name} ({model_weight}, epochs={epochs})", flush=True)
    print(f"============================================================", flush=True)
    t0 = time.time()
    model = YOLO(model_weight)
    results = model.train(
        data=str(DATA_YAML),
        epochs=epochs,
        imgsz=640,
        batch=batch,
        device=0,
        workers=4,
        amp=True,
        cache=False,
        project=str(OUT_DIR),
        name=run_name,
        exist_ok=True,
        optimizer="AdamW",
        lr0=0.0015,
        lrf=0.05,
        cos_lr=True,
        warmup_epochs=2.0,
        weight_decay=0.0005,
        hsv_h=0.015,
        hsv_s=0.45,
        hsv_v=0.45,
        degrees=12.0,
        translate=0.12,
        scale=0.50,
        fliplr=0.50,
        flipud=0.50,
        mosaic=0.75,
        mixup=0.05,
        erasing=0.18,
        close_mosaic=5,
        plots=False,
        verbose=True,
    )
    elapsed = time.time() - t0
    best_pt = OUT_DIR / run_name / "weights" / "best.pt"
    val_res = YOLO(str(best_pt)).val(data=str(DATA_YAML), imgsz=640, batch=8, device=0, workers=2, plots=False, verbose=False)
    summary = {
        "run_name": run_name,
        "base_weight": model_weight,
        "epochs": epochs,
        "train_sec": round(elapsed, 1),
        "mAP50": round(float(val_res.box.map50) * 100, 2),
        "mAP50_95": round(float(val_res.box.map) * 100, 2),
        "precision": round(float(val_res.box.mp) * 100, 2),
        "recall": round(float(val_res.box.mr) * 100, 2),
        "per_class_ap50": {
            val_res.names[i]: round(float(val_res.box.ap50[i]) * 100, 2)
            for i in range(len(val_res.box.ap50))
        },
        "best_pt": str(best_pt),
    }
    print(
        f">>> {run_name} DONE in {elapsed/60:.1f}m | mAP50={summary['mAP50']}% | mAP50-95={summary['mAP50_95']}% | P={summary['precision']}% | R={summary['recall']}%",
        flush=True,
    )
    print("    Per-class AP50:", summary["per_class_ap50"], flush=True)
    del model
    torch.cuda.empty_cache()
    return summary

def main():
    summaries = []
    # 1. Primary Architecture: YOLO11s (C3k2 + C2PSA spatial attention)
    summaries.append(train_detector("yolo11s.pt", "yolo11s_currency_r1", epochs=22, batch=8))
    # 2. Comparison Architecture: YOLOv8s (C2f baseline on exact same 12-class dataset)
    summaries.append(train_detector("yolov8s.pt", "yolov8s_currency_r1", epochs=16, batch=8))

    (OUT_DIR / "stage1_r1_benchmark.json").write_text(json.dumps(summaries, indent=2), encoding="utf-8")
    print("\n=== STAGE-1 MULTI-ARCHITECTURE COMPARISON ===", flush=True)
    for s in summaries:
        print(f"  {s['run_name']:22s} | mAP50={s['mAP50']:5.2f}% | mAP50-95={s['mAP50_95']:5.2f}% | P={s['precision']:5.2f}% | R={s['recall']:5.2f}%", flush=True)

if __name__ == "__main__":
    main()
