"""
Google Colab (BlindVision_BV40_v3_UltraHeavy_Colab.ipynb) çıktısı olan
`blindvision_bv40_v3_deliverables.zip` paketini yerel projeye (`ahmet-app` 416x416 FP16 TFLite
ve `android-app` 640x640 FP16 TFLite) dönüştürüp doğrulayan tek-komut aktarım aracı.
"""
from __future__ import annotations

import json
import shutil
import sys
import zipfile
from pathlib import Path

import numpy as np
import tensorflow as tf
import onnx2tf
import onnx2tf.onnx2tf as o2tf_mod
import onnx2tf.utils.common_functions as o2tf_common

_dummy = lambda *a, **kw: np.zeros((2, 128, 128, 3), dtype=np.float32)
o2tf_common.download_test_image_data = _dummy
o2tf_mod.download_test_image_data = _dummy

REPO_ROOT = Path(__file__).resolve().parent.parent
AHMET_MODELS = REPO_ROOT / "ahmet-app" / "assets" / "models"
ANDROID_ASSETS = REPO_ROOT / "android-app" / "app" / "src" / "main" / "assets"


def convert_onnx_to_fp16_tflite(onnx_path: Path, out_tflite: Path, work_dir: Path) -> None:
    if work_dir.exists():
        shutil.rmtree(work_dir)
    onnx2tf.convert(
        input_onnx_file_path=str(onnx_path),
        output_folder_path=str(work_dir),
        output_signaturedefs=True,
        non_verbose=True,
    )
    f16_candidates = list(work_dir.glob("*float16.tflite"))
    if not f16_candidates:
        raise RuntimeError(f"FP16 TFLite üretilemedi: {onnx_path}")
    out_tflite.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(f16_candidates[0], out_tflite)

    interp = tf.lite.Interpreter(model_path=str(out_tflite), num_threads=4)
    interp.allocate_tensors()
    in_d, out_d = interp.get_input_details()[0], interp.get_output_details()[0]
    dummy = np.zeros(in_d["shape"], dtype=np.float32)
    interp.set_tensor(in_d["index"], dummy)
    interp.invoke()
    out_arr = interp.get_tensor(out_d["index"])
    print(f"[DOĞRULANDI] {out_tflite} ({out_tflite.stat().st_size/1e6:.2f} MB) | in={in_d['shape']} -> out={out_arr.shape}")


def main() -> None:
    zip_arg = Path(sys.argv[1]) if len(sys.argv) > 1 else Path.home() / "Downloads" / "blindvision_bv40_v3_deliverables.zip"
    if not zip_arg.exists():
        raise FileNotFoundError(f"ZIP paketi bulunamadı: {zip_arg}")

    stage_dir = REPO_ROOT / "ai-pipeline" / "_colab_import_tmp"
    if stage_dir.exists():
        shutil.rmtree(stage_dir)
    stage_dir.mkdir(parents=True, exist_ok=True)

    print(f"[1/4] ZIP açılıyor: {zip_arg}")
    with zipfile.ZipFile(zip_arg, "r") as zf:
        zf.extractall(stage_dir)

    onnx_416 = stage_dir / "yolo11s_bv40_416.onnx"
    onnx_640 = stage_dir / "yolo11s_bv40_640.onnx"
    labels_txt = stage_dir / "labels_bv40.txt"
    meta_json = stage_dir / "bv40_meta.json"

    print("[2/4] ahmet-app için 416x416 FP16 LiteRT (.tflite) dönüştürülüyor ve doğrulanıyor...")
    ahmet_tflite = AHMET_MODELS / "yolo11s_bv40_416.tflite"
    convert_onnx_to_fp16_tflite(onnx_416, ahmet_tflite, stage_dir / "tf_416")
    shutil.copy2(labels_txt, AHMET_MODELS / "labels_bv40.txt")
    meta = json.loads(meta_json.read_text(encoding="utf-8"))
    meta["tflite_mb"] = round(ahmet_tflite.stat().st_size / 1e6, 2)
    (AHMET_MODELS / "bv40_meta.json").write_text(json.dumps(meta, indent=2, ensure_ascii=False), encoding="utf-8")

    print("[3/4] android-app için 640x640 FP16 TFLite + Türkçe labels.txt yerleştiriliyor...")
    android_tflite = ANDROID_ASSETS / "yolov8n_float16.tflite"
    convert_onnx_to_fp16_tflite(onnx_640, android_tflite, stage_dir / "tf_640")
    shutil.copy2(labels_txt, ANDROID_ASSETS / "labels.txt")

    if (stage_dir / "yolo11s_bv40_v3_best.pt").exists():
        shutil.copy2(stage_dir / "yolo11s_bv40_v3_best.pt", REPO_ROOT / "yolo11s_bv40_v3_best.pt")

    shutil.rmtree(stage_dir, ignore_errors=True)
    print(f"[4/4] TAMAMLANDI! Yeni model mAP50 (416): {meta.get('mAP50', 0)*100:.2f}% | mAP50 (640): {meta.get('mAP50_640', 0)*100:.2f}%")


if __name__ == "__main__":
    main()
