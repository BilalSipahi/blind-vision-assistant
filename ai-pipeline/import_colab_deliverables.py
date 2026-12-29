"""
Google Colab (BlindVision_BV40_v5_80Plus_Colab.ipynb) çıktısı olan
`blindvision_bv40_v5_deliverables.zip` paketini kalite kapısından (Quality Gate) geçirerek
yerel projeye (`ahmet-app` 512x512/416x416 FP16 TFLite ve `android-app` 640x640 FP16 TFLite)
dönüştürüp doğrulayan tek-komut aktarım aracı.
"""
from __future__ import annotations

import argparse
import json
import shutil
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


def _norm_metric(val: float | int | None) -> float:
    """Metriği [0.0, 1.0] aralığına normalize eder (örn. 81.4 -> 0.814)."""
    if val is None:
        return 0.0
    f = float(val)
    return f / 100.0 if f > 1.5 else f


def convert_onnx_to_fp16_tflite(onnx_path: Path, out_tflite: Path, work_dir: Path) -> tuple[list[int], tuple[int, ...]]:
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
    dummy = np.full(in_d["shape"], 114.0 / 255.0, dtype=np.float32)
    interp.set_tensor(in_d["index"], dummy)
    interp.invoke()
    out_arr = interp.get_tensor(out_d["index"])
    if not np.all(np.isfinite(out_arr)):
        raise RuntimeError(f"TFLite çıktısında NaN/Inf tespit edildi: {out_tflite}")
    in_shape = [int(x) for x in in_d["shape"]]
    print(f"[DOĞRULANDI] {out_tflite} ({out_tflite.stat().st_size/1e6:.2f} MB) | in={in_shape} -> out={out_arr.shape}")
    return in_shape, out_arr.shape


def resolve_default_zip() -> Path:
    dl = Path.home() / "Downloads"
    for name in ("blindvision_bv40_v7_deliverables.zip", "blindvision_bv40_v6_deliverables.zip", "blindvision_bv40_v5_deliverables.zip", "blindvision_bv40_v3_deliverables.zip"):
        cand = dl / name
        if cand.exists():
            return cand
    return dl / "blindvision_bv40_v5_deliverables.zip"


def check_quality_gate(new_meta: dict, force: bool = False) -> None:
    new_map640 = _norm_metric(new_meta.get("mAP50_640") or new_meta.get("map50_640"))
    prev_meta_path = AHMET_MODELS / "bv40_meta.json"
    prev_map640 = 0.0
    if prev_meta_path.exists():
        try:
            prev_meta = json.loads(prev_meta_path.read_text(encoding="utf-8"))
            prev_map640 = _norm_metric(prev_meta.get("mAP50_640") or prev_meta.get("map50_640"))
        except Exception:
            prev_map640 = 0.0

    per_cls = new_meta.get("per_class_ap50", {})
    zero_classes = [k for k, v in per_cls.items() if _norm_metric(v) <= 0.001]

    print(
        f"[KALİTE KAPISI] Mevcut mAP50(640)={prev_map640*100:.2f}% -> "
        f"Yeni mAP50(640)={new_map640*100:.2f}% | Sıfır AP sınıf sayısı={len(zero_classes)}"
    )
    if not force:
        if prev_map640 > 0 and new_map640 <= prev_map640:
            raise RuntimeError(
                f"KALİTE KAPISI REDDETTİ: Yeni model ({new_map640*100:.2f}%) mevcut modelden "
                f"({prev_map640*100:.2f}%) daha yüksek değil! Mevcut uygulama dosyaları korundu. "
                f"(Zorla aktarmak için --force kullanın.)"
            )
        if zero_classes:
            raise RuntimeError(
                f"KALİTE KAPISI REDDETTİ: Şu sınıflarda AP50 = %0 tespit edildi: {zero_classes}. "
                f"(Zorla aktarmak için --force kullanın.)"
            )


def main() -> None:
    parser = argparse.ArgumentParser(description="Colab BV40 çıktılarını doğrula ve FP16 TFLite olarak aktar.")
    parser.add_argument("zip_path", nargs="?", type=Path, default=None, help="Deliverables ZIP dosya yolu")
    parser.add_argument("--ahmet-imgsz", type=int, choices=[416, 512, 640], default=512, help="ahmet-app hedef giriş çözünürlüğü (varsayılan: 512)")
    parser.add_argument("--force", action="store_true", help="Kalite kapısı kontrolünü atla")
    args = parser.parse_args()

    zip_arg = args.zip_path or resolve_default_zip()
    if not zip_arg.exists():
        raise FileNotFoundError(f"ZIP paketi bulunamadı: {zip_arg}")

    stage_dir = REPO_ROOT / "ai-pipeline" / "_colab_import_tmp"
    if stage_dir.exists():
        shutil.rmtree(stage_dir)
    stage_dir.mkdir(parents=True, exist_ok=True)

    print(f"[1/5] ZIP açılıyor: {zip_arg}")
    with zipfile.ZipFile(zip_arg, "r") as zf:
        zf.extractall(stage_dir)

    meta_json = stage_dir / "bv40_meta.json"
    labels_txt = stage_dir / "labels_bv40.txt"
    meta = json.loads(meta_json.read_text(encoding="utf-8"))

    print("[2/5] Kalite kapısı (Quality Gate) kontrol ediliyor...")
    check_quality_gate(meta, force=args.force)

    # ahmet-app ONNX seçimi (öncelik: istenen çözünürlük -> 512 -> 416 -> 640)
    ahmet_onnx_candidates = [
        stage_dir / f"yolo11s_bv40_{args.ahmet_imgsz}.onnx",
        stage_dir / "yolo11s_bv40_512.onnx",
        stage_dir / "yolo11s_bv40_416.onnx",
        stage_dir / "yolo11s_bv40_640.onnx",
    ]
    onnx_ahmet = next((p for p in ahmet_onnx_candidates if p.exists()), None)
    if onnx_ahmet is None:
        raise FileNotFoundError("ZIP içinde ahmet-app için uygun ONNX modeli bulunamadı!")

    onnx_640 = stage_dir / "yolo11s_bv40_640.onnx"
    if not onnx_640.exists():
        onnx_640 = onnx_ahmet

    print(f"[3/5] ahmet-app için ({onnx_ahmet.name}) FP16 LiteRT (.tflite) dönüştürülüyor ve doğrulanıyor...")
    ahmet_tflite = AHMET_MODELS / "yolo11s_bv40_416.tflite"
    in_shape_ahmet, _ = convert_onnx_to_fp16_tflite(onnx_ahmet, ahmet_tflite, stage_dir / "tf_ahmet")
    shutil.copy2(labels_txt, AHMET_MODELS / "labels_bv40.txt")

    actual_dim = in_shape_ahmet[1] if in_shape_ahmet[-1] == 3 else in_shape_ahmet[2]
    meta["imgsz"] = [actual_dim, actual_dim]
    meta["tflite_mb"] = round(ahmet_tflite.stat().st_size / 1e6, 2)
    meta["mAP50_640"] = round(_norm_metric(meta.get("mAP50_640") or meta.get("map50_640")), 4)
    if "mAP50_512" in meta or "map50_512" in meta:
        meta["mAP50_512"] = round(_norm_metric(meta.get("mAP50_512") or meta.get("map50_512")), 4)
    if "mAP50" in meta or "map50_416" in meta:
        meta["mAP50"] = round(_norm_metric(meta.get("mAP50") or meta.get("map50_416")), 4)
    (AHMET_MODELS / "bv40_meta.json").write_text(json.dumps(meta, indent=2, ensure_ascii=False), encoding="utf-8")

    print("[4/5] android-app için 640x640 FP16 TFLite + Türkçe labels.txt yerleştiriliyor...")
    android_tflite = ANDROID_ASSETS / "yolov8n_float16.tflite"
    convert_onnx_to_fp16_tflite(onnx_640, android_tflite, stage_dir / "tf_640")
    shutil.copy2(labels_txt, ANDROID_ASSETS / "labels.txt")

    for pt_name, dst_name in [
        ("yolo11s_bv40_v7_best.pt", "yolo11s_bv40_v7_best.pt"),
        ("yolo11s_bv40_v6_best.pt", "yolo11s_bv40_v6_best.pt"),
        ("yolo11s_bv40_v5_best.pt", "yolo11s_bv40_v5_best.pt"),
        ("best.pt", "yolo11s_bv40_v7_best.pt"),
        ("yolo11s_bv40_v3_best.pt", "yolo11s_bv40_v3_best.pt"),
    ]:
        if (stage_dir / pt_name).exists():
            shutil.copy2(stage_dir / pt_name, REPO_ROOT / dst_name)
            print(f"[YEDEK] En iyi PyTorch ağırlığı kaydedildi: {REPO_ROOT / dst_name}")
            break

    shutil.rmtree(stage_dir, ignore_errors=True)
    map_512_or_416 = _norm_metric(meta.get("mAP50_512") or meta.get("mAP50")) * 100.0
    map_640 = _norm_metric(meta.get("mAP50_640")) * 100.0
    print(f"[5/5] TAMAMLANDI! Yeni model mAP50 ({actual_dim}px): {map_512_or_416:.2f}% | mAP50 (640px): {map_640:.2f}%")


if __name__ == "__main__":
    main()
