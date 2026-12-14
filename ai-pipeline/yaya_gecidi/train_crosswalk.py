"""
Train a dedicated single-class 'yaya_gecidi' (crosswalk) YOLO11n model on RTX 3050 Ti (4 GB VRAM),
calibrate confidence threshold against unseen road negatives, and export to FP16 TFLite.
"""

from __future__ import annotations

import argparse
import json
import shutil
from pathlib import Path

import torch
from ultralytics import YOLO


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--data", type=Path, required=True, help="Path to yaya_gecidi.yaml")
    parser.add_argument("--blind-neg-dir", type=Path, required=True, help="Path to binary_testset_1770/Images")
    parser.add_argument("--blind-neg-list", type=Path, required=True, help="Path to blind_negatives.txt")
    parser.add_argument("--project", type=Path, required=True, help="Training runs output directory")
    parser.add_argument("--export-dir", type=Path, required=True, help="Where to copy final .tflite & report")
    parser.add_argument("--epochs", type=int, default=30)
    parser.add_argument("--imgsz", type=int, default=416)
    parser.add_argument("--batch", type=int, default=16)
    parser.add_argument("--workers", type=int, default=2)
    parser.add_argument("--model", type=str, default="yolo11n.pt")
    parser.add_argument("--skip-export", action="store_true")
    args = parser.parse_args()

    device = 0 if torch.cuda.is_available() else "cpu"
    print(f"Using device: {device} ({torch.cuda.get_device_name(0) if torch.cuda.is_available() else 'CPU'})")

    model = YOLO(args.model)
    train_results = model.train(
        data=str(args.data),
        epochs=args.epochs,
        imgsz=args.imgsz,
        batch=args.batch,
        device=device,
        workers=args.workers,
        amp=True,
        patience=8,
        project=str(args.project),
        name="yaya_gecidi_yolo11n",
        exist_ok=True,
        # Robust outdoor road & pedestrian-angle augmentations
        hsv_h=0.015,
        hsv_s=0.5,
        hsv_v=0.45,
        degrees=8.0,
        translate=0.12,
        scale=0.5,
        perspective=0.0005,
        fliplr=0.5,
        mosaic=0.8,
        close_mosaic=6,
        seed=42,
    )

    best_pt = Path(train_results.save_dir) / "weights" / "best.pt"
    print(f"\nBest checkpoint: {best_pt}")

    args.export_dir.mkdir(parents=True, exist_ok=True)
    saved_pt = args.export_dir / "yaya_gecidi_best.pt"
    shutil.copy2(best_pt, saved_pt)

    best_model = YOLO(str(best_pt))
    val_metrics = best_model.val(data=str(args.data), imgsz=args.imgsz, device=device, plots=False)

    # Evaluate false positive rate on unseen road-without-crosswalk images across thresholds
    blind_names = [
        line.strip()
        for line in args.blind_neg_list.read_text(encoding="utf-8").splitlines()
        if line.strip()
    ]
    blind_paths = [str(args.blind_neg_dir / n) for n in blind_names if (args.blind_neg_dir / n).exists()][:300]

    fp_by_threshold: dict[str, dict[str, float | int]] = {}
    if blind_paths:
        preds = best_model.predict(
            source=blind_paths,
            imgsz=args.imgsz,
            conf=0.25,
            device=device,
            verbose=False,
            stream=True,
        )
        max_confs: list[float] = []
        for r in preds:
            if r.boxes is not None and len(r.boxes) > 0:
                max_confs.append(float(r.boxes.conf.max().item()))
            else:
                max_confs.append(0.0)

        for thr in (0.35, 0.45, 0.50, 0.55, 0.60, 0.65):
            fps = sum(1 for c in max_confs if c >= thr)
            fp_by_threshold[f"{thr:.2f}"] = {
                "false_positives": fps,
                "total": len(max_confs),
                "fp_rate_pct": round(100.0 * fps / max(1, len(max_confs)), 2),
            }

    report: dict = {
        "model_base": args.model,
        "imgsz": args.imgsz,
        "epochs": args.epochs,
        "classes": ["yaya_gecidi"],
        "val_metrics": {
            "mAP50": round(float(val_metrics.box.map50), 4),
            "mAP50_95": round(float(val_metrics.box.map), 4),
            "precision": round(float(val_metrics.box.mp), 4),
            "recall": round(float(val_metrics.box.mr), 4),
        },
        "blind_negative_test": fp_by_threshold,
        "best_pt_path": str(saved_pt),
    }

    report_path = args.export_dir / "training_report.json"
    report_path.write_text(json.dumps(report, indent=2, ensure_ascii=False), encoding="utf-8")

    if not args.skip_export:
        exported_path = best_model.export(format="tflite", imgsz=args.imgsz, half=True)
        exported_file = Path(str(exported_path))
        if exported_file.is_dir():
            candidates = list(exported_file.glob("*float16*.tflite")) or list(exported_file.glob("*.tflite"))
            exported_file = candidates[0]

        target_tflite = args.export_dir / "yaya_gecidi_416.tflite"
        shutil.copy2(exported_file, target_tflite)
        report["tflite_path"] = str(target_tflite)
        report["tflite_size_mb"] = round(target_tflite.stat().st_size / (1024 * 1024), 2)
        report_path.write_text(json.dumps(report, indent=2, ensure_ascii=False), encoding="utf-8")

    print("\n=== TRAINING REPORT ===")
    print(json.dumps(report, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
