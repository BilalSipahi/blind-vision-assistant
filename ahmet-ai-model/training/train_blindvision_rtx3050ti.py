"""
BlindVision — NVIDIA RTX 3050 Ti (4 GB VRAM) Özel İnce Ayar (Fine-Tuning) Scripti.

Kendi çektiğiniz merdiven, kapı, masa, koridor, tırabzan, direk veya çukur
fotoğraflarıyla (YOLO etiketi formatında) YOLOv8n-OIV7 üzerine ince ayar yapar
ve çıktıyı doğrudan Android uygulamasına uyumlu 416x416 FP16 TFLite'a çevirir.

Kullanım:
  1. `blindvision_dataset.yaml` içindeki train/val klasör yollarını ayarlayın.
  2. `python train_blindvision_rtx3050ti.py`
  3. Oluşan `best_float16.tflite` dosyasını `assets/models/yolov8n_oiv7_416.tflite` yerine kopyalayın.
"""
import os
import shutil
import torch
from ultralytics import YOLO


def main() -> None:
    device = 0 if torch.cuda.is_available() else "cpu"
    print(f"Eğitim cihazı: {device} ({torch.cuda.get_device_name(0) if device == 0 else 'CPU'})")

    # 601 sınıflı Open Images V7 ağırlıklarından başlayarak transfer öğrenme (çok hızlı yakınsar)
    model = YOLO("yolov8n-oiv7.pt")

    results = model.train(
        data="blindvision_dataset.yaml",
        epochs=50,
        imgsz=416,
        batch=8,          # RTX 3050 Ti 4 GB VRAM için güvenli batch boyutu
        amp=True,         # FP16 karışık hassasiyet (2x hızlı eğitim, yarı VRAM)
        workers=2,
        patience=15,
        device=device,
        project="runs/blindvision",
        name="rtx3050ti_v1",
        hsv_h=0.015,
        hsv_s=0.5,
        hsv_v=0.4,        # Düşük ışık / koridor aydınlatma dayanıklılığı
        degrees=8.0,      # Göğüs askısı hafif eğim dayanıklılığı
        scale=0.4,
        fliplr=0.5,
    )

    best_pt = os.path.join(str(results.save_dir), "weights", "best.pt")
    if not os.path.exists(best_pt):
        print("HATA: best.pt bulunamadı.")
        return

    print(f"En iyi ağırlıklar ONNX -> TFLite FP16 (416x416) formatına dönüştürülüyor: {best_pt}")
    best_model = YOLO(best_pt)
    onnx_path = str(best_model.export(format="onnx", imgsz=416, simplify=True))
    saved_model_dir = os.path.join(os.path.dirname(os.path.abspath(onnx_path)), "custom_416_tf")

    import numpy as np
    import onnx2tf
    import onnx2tf.onnx2tf as o2tf_mod
    import onnx2tf.utils.common_functions as o2tf_common

    _dummy_calib = lambda *a, **kw: np.zeros((2, 128, 128, 3), dtype=np.float32)
    o2tf_common.download_test_image_data = _dummy_calib
    o2tf_mod.download_test_image_data = _dummy_calib

    onnx2tf.convert(
        input_onnx_file_path=onnx_path,
        output_folder_path=saved_model_dir,
        output_signaturedefs=True,
        non_verbose=True,
    )

    candidate_fp16 = None
    for root, _, files in os.walk(saved_model_dir):
        for fn in files:
            if fn.endswith("float16.tflite"):
                candidate_fp16 = os.path.join(root, fn)
                break

    target = os.path.join("..", "assets", "models", "yolov8n_custom_416.tflite")
    if candidate_fp16 and os.path.exists(candidate_fp16):
        shutil.copy2(candidate_fp16, target)
    else:
        import tensorflow as tf
        converter = tf.lite.TFLiteConverter.from_saved_model(saved_model_dir)
        converter.optimizations = [tf.lite.Optimize.DEFAULT]
        converter.target_spec.supported_types = [tf.float16]
        tflite_bytes = converter.convert()
        with open(target, "wb") as f:
            f.write(tflite_bytes)
    print(f"Hazır özel model kaydedildi: {target}")


if __name__ == "__main__":
    main()
