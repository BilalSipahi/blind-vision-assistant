"""
Export trained yaya_gecidi_best.pt to FP16 TFLite (416x416) and verify tensor shapes
and inference on a real crosswalk validation image + a negative road image.
"""

from __future__ import annotations

import argparse
import json
import shutil
from pathlib import Path

import numpy as np
from PIL import Image
from ultralytics import YOLO


def verify_tflite(tflite_path: Path, sample_pos: Path, sample_neg: Path) -> dict:
    try:
        import tensorflow as tf
        interpreter = tf.lite.Interpreter(model_path=str(tflite_path))
    except Exception:
        from ai_edge_litert.interpreter import Interpreter
        interpreter = Interpreter(model_path=str(tflite_path))

    interpreter.allocate_tensors()
    in_det = interpreter.get_input_details()[0]
    out_det = interpreter.get_output_details()[0]

    in_shape = [int(x) for x in in_det["shape"]]
    out_shape = [int(x) for x in out_det["shape"]]
    size = in_shape[1]

    def run_max_conf(img_path: Path) -> float:
        img = Image.open(img_path).convert("RGB").resize((size, size))
        arr = (np.asarray(img, dtype=np.float32) / 255.0)[None, ...]
        interpreter.set_tensor(in_det["index"], arr)
        interpreter.invoke()
        out = interpreter.get_tensor(out_det["index"])[0]
        # YOLO single-class output is [5, N] (or [N, 5]); channel 4 is class-0 confidence
        if out.shape[0] == 5:
            return float(out[4, :].max())
        return float(out[:, 4].max())

    pos_conf = run_max_conf(sample_pos)
    neg_conf = run_max_conf(sample_neg)
    return {
        "input_shape": in_shape,
        "input_dtype": str(in_det["dtype"]),
        "output_shape": out_shape,
        "output_dtype": str(out_det["dtype"]),
        "sample_pos_image": sample_pos.name,
        "sample_pos_max_conf": round(pos_conf, 4),
        "sample_neg_image": sample_neg.name,
        "sample_neg_max_conf": round(neg_conf, 4),
    }


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--pt", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--imgsz", type=int, default=416)
    parser.add_argument("--val-dir", type=Path, required=True)
    parser.add_argument("--neg-dir", type=Path, required=True)
    parser.add_argument("--neg-list", type=Path, required=True)
    args = parser.parse_args()

    model = YOLO(str(args.pt))
    # Export SavedModel via Ultralytics, then convert to FP16 TFLite using TFLITE_BUILTINS
    # for maximum compatibility with Android tensorflow-lite 2.14.0.
    exported = Path(str(model.export(format="saved_model", imgsz=args.imgsz)))
    saved_model_dir = exported if exported.is_dir() else exported.parent

    import tensorflow as tf
    converter = tf.lite.TFLiteConverter.from_saved_model(str(saved_model_dir))
    converter.optimizations = [tf.lite.Optimize.DEFAULT]
    converter.target_spec.supported_types = [tf.float16]
    converter.target_spec.supported_ops = [tf.lite.OpsSet.TFLITE_BUILTINS]
    tflite_bytes = converter.convert()

    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_bytes(tflite_bytes)

    # Pick a positive val image that has a crosswalk box and a blind negative image
    sample_pos = sorted(args.val_dir.glob("*.jpg"))[0]
    neg_name = args.neg_list.read_text(encoding="utf-8").splitlines()[0].strip()
    sample_neg = args.neg_dir / neg_name

    info = verify_tflite(args.out, sample_pos, sample_neg)
    info["tflite_size_mb"] = round(args.out.stat().st_size / (1024 * 1024), 2)
    print("\n=== TFLITE VERIFICATION ===")
    print(json.dumps(info, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
