"""
BlindVision-28 — NVIDIA RTX 3050 Ti (4 GB VRAM) Derin YOLO11n Eğitimi ve
Android LiteRT FP16 TFLite Dışa Aktarım Hattı.

Özellikler:
- Yeni nesil YOLO11n (C3k2 + C2PSA mekansal dikkat) mimarisi -> yan açı ve
  iç mekan mobilya/merdiven detaylarında YOLOv8n'den üstün doğruluk
- 28 odaklı Türkçe görme engelli sınıfı (601 sınıfın dağınıklığı yok, çıkış tensörü 18x küçük!)
- Göğüs askısı eğim, yan açı (perspective), düşük ışık ve kısmi örtülme çoğaltmaları
- Cosine LR + son 15 epoch temiz ince ayar (close_mosaic=15)
- Windows-uyumlu ONNX -> onnx2tf -> FP16 TFLite (416x416) otomatik dışa aktarım
"""
from __future__ import annotations

import json
import os
import shutil
import sys
import time

import numpy as np
import torch
from ultralytics import YOLO


def export_best_to_tflite(best_pt: str, out_tflite: str, imgsz: int = 416) -> str:
    print(f"\n[EXPORT] {best_pt} -> ONNX -> TFLite FP16 ({imgsz}x{imgsz})...")
    best_model = YOLO(best_pt)
    onnx_path = str(best_model.export(format="onnx", imgsz=imgsz, simplify=True))
    tf_dir = os.path.join(os.path.dirname(os.path.abspath(onnx_path)), f"bv28_{imgsz}_tf")

    import onnx2tf
    import onnx2tf.onnx2tf as o2tf_mod
    import onnx2tf.utils.common_functions as o2tf_common

    _dummy_calib = lambda *a, **kw: np.zeros((2, 128, 128, 3), dtype=np.float32)
    o2tf_common.download_test_image_data = _dummy_calib
    o2tf_mod.download_test_image_data = _dummy_calib

    onnx2tf.convert(
        input_onnx_file_path=onnx_path,
        output_folder_path=tf_dir,
        output_signaturedefs=True,
        non_verbose=True,
    )

    candidate_fp16 = None
    for root, _, files in os.walk(tf_dir):
        for fn in files:
            if fn.endswith("float16.tflite"):
                candidate_fp16 = os.path.join(root, fn)
                break

    os.makedirs(os.path.dirname(os.path.abspath(out_tflite)), exist_ok=True)
    if candidate_fp16 and os.path.exists(candidate_fp16):
        shutil.copy2(candidate_fp16, out_tflite)
    else:
        import tensorflow as tf
        converter = tf.lite.TFLiteConverter.from_saved_model(tf_dir)
        converter.optimizations = [tf.lite.Optimize.DEFAULT]
        converter.target_spec.supported_types = [tf.float16]
        with open(out_tflite, "wb") as f:
            f.write(converter.convert())

    mb = os.path.getsize(out_tflite) / (1024 * 1024)
    print(f"[EXPORT] Tamamlandı ({mb:.2f} MB): {out_tflite}")
    return out_tflite


def main() -> None:
    if len(sys.argv) < 2:
        print("Kullanım: python train_yolo11_blindvision28.py <blindvision28.yaml> [epochs=60] [out_models_dir]")
        sys.exit(1)

    data_yaml = os.path.abspath(sys.argv[1])
    epochs = int(sys.argv[2]) if len(sys.argv) > 2 else 60
    out_models_dir = (
        os.path.abspath(sys.argv[3])
        if len(sys.argv) > 3
        else os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "assets", "models"))
    )

    has_cuda = torch.cuda.is_available()
    device = 0 if has_cuda else "cpu"
    gpu_name = torch.cuda.get_device_name(0) if has_cuda else "CPU"
    print(f"=== BlindVision-28 YOLO11n Derin Eğitim ===")
    print(f"Cihaz   : {device} ({gpu_name})")
    print(f"Veri    : {data_yaml}")
    print(f"Epoch   : {epochs} | Giriş: 416x416 | AMP FP16: {has_cuda}")

    t0 = time.time()
    work_dir = os.path.dirname(data_yaml)
    model = YOLO("yolo11n.pt")

    results = model.train(
        data=data_yaml,
        epochs=epochs,
        imgsz=416,
        batch=20 if has_cuda else 8,  # RTX 3050 Ti 4 GB VRAM + 32 GB RAM yüksek hız
        amp=has_cuda,
        cache="ram" if has_cuda else False,
        device=device,
        workers=0 if has_cuda else 2,  # Windows RAM önbellekte worker kopyalaması olmadan maksimum hız
        optimizer="AdamW",
        lr0=0.002,
        lrf=0.01,
        cos_lr=True,
        warmup_epochs=3.0,
        patience=18,
        project=os.path.join(work_dir, "runs"),
        name="yolo11n_bv28_416",
        exist_ok=True,
        # Görme engelli saha çoğaltmaları (göğüs askısı eğim, yan açı, düşük ışık, örtülme)
        hsv_h=0.02,
        hsv_s=0.60,
        hsv_v=0.50,
        degrees=14.0,
        translate=0.15,
        scale=0.55,
        perspective=0.0006,
        fliplr=0.5,
        mosaic=1.0,
        mixup=0.12,
        erasing=0.30,
        close_mosaic=15,
        plots=False,
        verbose=True,
    )

    best_pt = os.path.join(str(results.save_dir), "weights", "best.pt")
    if not os.path.exists(best_pt):
        print("HATA: best.pt bulunamadı!", file=sys.stderr)
        sys.exit(2)

    # Doğrulama metrikleri
    val_model = YOLO(best_pt)
    metrics = val_model.val(data=data_yaml, imgsz=416, batch=12 if has_cuda else 8, device=device, plots=False)
    elapsed_min = (time.time() - t0) / 60.0

    # Etiket dosyası ve TFLite dışa aktarım
    ordered_names = [val_model.names[i] for i in range(len(val_model.names))]
    os.makedirs(out_models_dir, exist_ok=True)
    labels_path = os.path.join(out_models_dir, "labels_bv28.txt")
    with open(labels_path, "w", encoding="utf-8") as f:
        f.write("\n".join(ordered_names) + "\n")

    tflite_out = os.path.join(out_models_dir, "yolo11n_bv28_416.tflite")
    export_best_to_tflite(best_pt, tflite_out, imgsz=416)

    meta = {
        "model": "yolo11n-blindvision28",
        "imgsz": [416, 416],
        "num_classes": len(ordered_names),
        "classes": ordered_names,
        "epochs_requested": epochs,
        "train_minutes": round(elapsed_min, 2),
        "mAP50": round(float(metrics.box.map50), 4),
        "mAP50_95": round(float(metrics.box.map), 4),
        "precision": round(float(metrics.box.mp), 4),
        "recall": round(float(metrics.box.mr), 4),
        "tflite_mb": round(os.path.getsize(tflite_out) / (1024 * 1024), 2),
    }
    meta_path = os.path.join(out_models_dir, "bv28_meta.json")
    with open(meta_path, "w", encoding="utf-8") as f:
        json.dump(meta, f, indent=2, ensure_ascii=False)

    print("\n=== EĞİTİM VE DIŞA AKTARIM TAMAMLANDI ===")
    print(json.dumps(meta, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
