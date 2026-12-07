"""
BlindVision — YOLOv8n-OIV7 (601 sınıf, 416x416) TFLite Dışa Aktarım ve
MiDaS v2.1 Small Monoküler Derinlik Doğrulama Aracı.

Kullanım:
  python export_oiv7_416.py
"""
import json
import os
import shutil
import sys
import numpy as np
import cv2
from ultralytics import YOLO


def export_oiv7(output_dir: str, imgsz: int = 416) -> tuple[str, str]:
    os.makedirs(output_dir, exist_ok=True)
    print(f"[1/3] Ultralytics YOLOv8n-OIV7 (601 sınıf) indiriliyor ve {imgsz}x{imgsz} FP16 TFLite'a dönüştürülüyor...")
    model = YOLO("yolov8n-oiv7.pt")

    # 601 sınıf adını sırasıyla labels_oiv7.txt olarak kaydet
    names_dict = model.names
    ordered_names = [names_dict[i] for i in range(len(names_dict))]
    labels_path = os.path.join(output_dir, "labels_oiv7.txt")
    with open(labels_path, "w", encoding="utf-8") as f:
        f.write("\n".join(ordered_names) + "\n")
    print(f"      Etiket dosyası yazıldı ({len(ordered_names)} sınıf): {labels_path}")

    # Kritik görme engelli sınıflarının varlığını doğrula
    critical_check = [
        "Stairs", "Door", "Table", "Desk", "Countertop", "Chair", "Stool",
        "Shelf", "Cabinetry", "Window", "Street light", "Waste container",
        "Person", "Car", "Bus", "Bicycle", "Dog"
    ]
    present = [c for c in critical_check if c in ordered_names]
    print(f"      Doğrulanan kritik sınıflar ({len(present)}/{len(critical_check)}): {', '.join(present)}")

    # Windows-uyumlu hızlı aktarım: PyTorch -> ONNX -> onnx2tf -> TFLite FP16
    onnx_path = str(model.export(format="onnx", imgsz=imgsz, simplify=True))
    saved_model_dir = os.path.join(os.path.dirname(os.path.abspath(onnx_path)), f"oiv7_{imgsz}_tf")
    print(f"      ONNX -> SavedModel + TFLite FP16 dönüştürülüyor: {onnx_path}")

    import onnx2tf
    import onnx2tf.onnx2tf as o2tf_mod
    import onnx2tf.utils.common_functions as o2tf_common
    # FP16 dönüşümde kullanılmayan örnek kalibrasyon indirmesini atla
    _dummy_calib = lambda *a, **kw: np.zeros((2, 128, 128, 3), dtype=np.float32)
    o2tf_common.download_test_image_data = _dummy_calib
    o2tf_mod.download_test_image_data = _dummy_calib

    onnx2tf.convert(
        input_onnx_file_path=onnx_path,
        output_folder_path=saved_model_dir,
        output_signaturedefs=True,
        non_verbose=True,
    )

    # onnx2tf doğrudan float16.tflite üretir; yoksa SavedModel'den dönüştür
    candidate_fp16 = None
    for root, _, files in os.walk(saved_model_dir):
        for fn in files:
            if fn.endswith("float16.tflite"):
                candidate_fp16 = os.path.join(root, fn)
                break

    target_tflite = os.path.join(output_dir, f"yolov8n_oiv7_{imgsz}.tflite")
    if candidate_fp16 and os.path.exists(candidate_fp16):
        shutil.copy2(candidate_fp16, target_tflite)
    else:
        import tensorflow as tf
        converter = tf.lite.TFLiteConverter.from_saved_model(saved_model_dir)
        converter.optimizations = [tf.lite.Optimize.DEFAULT]
        converter.target_spec.supported_types = [tf.float16]
        tflite_bytes = converter.convert()
        with open(target_tflite, "wb") as f:
            f.write(tflite_bytes)
    print(f"[2/3] TFLite model kopyalandı ({os.path.getsize(target_tflite) / (1024*1024):.2f} MB): {target_tflite}")

    meta = {
        "model": "yolov8n-oiv7",
        "imgsz": [imgsz, imgsz],
        "num_classes": len(ordered_names),
        "critical_classes_present": present,
    }
    with open(os.path.join(output_dir, "oiv7_meta.json"), "w", encoding="utf-8") as f:
        json.dump(meta, f, indent=2, ensure_ascii=False)

    return target_tflite, labels_path


def verify_on_images(tflite_path: str, midas_path: str | None, image_paths: list[str]) -> None:
    print("[3/3] Gerçek test görselleri üzerinde doğrulama çalıştırılıyor...")
    yolo = YOLO(tflite_path, task="detect")

    import tensorflow as tf
    depth_interp = None
    if midas_path and os.path.exists(midas_path):
        depth_interp = tf.lite.Interpreter(model_path=midas_path)
        depth_interp.allocate_tensors()
        in_det = depth_interp.get_input_details()[0]
        out_det = depth_interp.get_output_details()[0]
        print(f"      MiDaS giriş={in_det['shape']} {in_det['dtype']} | çıkış={out_det['shape']} {out_det['dtype']}")

    for img_path in image_paths:
        if not os.path.exists(img_path):
            continue
        print(f"\n--- Görsel: {os.path.basename(img_path)} ---")
        results = yolo.predict(img_path, imgsz=416, conf=0.18, verbose=False)
        for r in results:
            if len(r.boxes) == 0:
                print("  YOLO tespiti: (yok)")
            for box in r.boxes:
                cls_id = int(box.cls[0])
                conf = float(box.conf[0])
                xyxyn = [round(float(v), 2) for v in box.xyxyn[0]]
                print(f"  YOLO -> {r.names[cls_id]} ({conf:.2f}) box={xyxyn}")

        if depth_interp is not None:
            img = cv2.imread(img_path)
            rgb = cv2.cvtColor(cv2.resize(img, (256, 256)), cv2.COLOR_BGR2RGB).astype(np.float32)
            # MiDaS standard ImageNet normalization
            mean = np.array([123.675, 116.28, 103.53], dtype=np.float32)
            std = np.array([58.395, 57.12, 57.375], dtype=np.float32)
            inp = (rgb - mean) / std
            inp = np.expand_dims(inp, axis=0)
            depth_interp.set_tensor(in_det["index"], inp)
            depth_interp.invoke()
            dmap = depth_interp.get_tensor(out_det["index"]).squeeze()
            dmin, dmax = float(dmap.min()), float(dmap.max())
            dnorm = (dmap - dmin) / (dmax - dmin + 1e-6)
            # Orta bant (y: %20..%85) Sol / Orta / Sağ yakınlık (85. yüzdelik)
            roi = dnorm[51:218, :]
            left_p = float(np.percentile(roi[:, :85], 88))
            center_p = float(np.percentile(roi[:, 85:171], 88))
            right_p = float(np.percentile(roi[:, 171:], 88))
            roi_raw = dmap[51:218, :]
            print(
                f"  MiDaS Norm (0..1) -> SOL={left_p:.2f} | ORTA={center_p:.2f} | SAĞ={right_p:.2f} "
                f"| median={float(np.median(roi)):.2f}"
            )
            print(
                f"  MiDaS Raw -> min={dmin:.1f} max={dmax:.1f} range={dmax-dmin:.1f} "
                f"| SOL={float(np.percentile(roi_raw[:, :85], 88)):.1f} "
                f"| ORTA={float(np.percentile(roi_raw[:, 85:171], 88)):.1f} "
                f"| SAĞ={float(np.percentile(roi_raw[:, 171:], 88)):.1f}"
            )


if __name__ == "__main__":
    out_dir = sys.argv[1] if len(sys.argv) > 1 else os.path.join("..", "assets", "models")
    midas = sys.argv[2] if len(sys.argv) > 2 else os.path.join(out_dir, "midas_v21_small_256.tflite")
    test_imgs = sys.argv[3:]
    tflite_file, _ = export_oiv7(out_dir, imgsz=416)
    if test_imgs:
        verify_on_images(tflite_file, midas, test_imgs)
