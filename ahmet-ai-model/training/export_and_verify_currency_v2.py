import json
import shutil
import time
from pathlib import Path
import cv2
import numpy as np
import torch
import torch.nn as nn
import timm
from ultralytics import YOLO
import onnx2tf
import tensorflow as tf

SCRATCH = Path(r"C:\Users\ameli\.gemini\antigravity\brain\c43c4ac1-b237-405c-b3de-560949702d6c\scratch")
BASE = SCRATCH / "currency_v2"
RAW = BASE / "raw_sources"
S1_DIR = BASE / "stage1_models"
S2_DIR = BASE / "stage2_models"
EXPORT_DIR = BASE / "exported_tflite"
EXPORT_DIR.mkdir(parents=True, exist_ok=True)
UPLOADS = Path(r"C:\Users\ameli\.gemini\antigravity\brain\c43c4ac1-b237-405c-b3de-560949702d6c\.user_uploaded")

CLASSES_12 = [
    "coin_5", "coin_10", "coin_25", "coin_50", "coin_100", "coin_500",
    "banknote_5", "banknote_10", "banknote_20", "banknote_50", "banknote_100", "banknote_200",
]
CLASSES_13 = CLASSES_12 + ["NOT_MONEY"]

class NormalizedBackbone(nn.Module):
    def __init__(self, arch_name: str, num_classes: int = 13, drop_rate: float = 0.0):
        super().__init__()
        self.register_buffer("mean", torch.tensor([0.485, 0.456, 0.406]).view(1, 3, 1, 1))
        self.register_buffer("std", torch.tensor([0.229, 0.224, 0.225]).view(1, 3, 1, 1))
        self.backbone = timm.create_model(arch_name, pretrained=False, num_classes=num_classes, drop_rate=drop_rate)

    def forward(self, x):
        return self.backbone((x - self.mean) / self.std)

def imread_u(p: Path):
    data = np.fromfile(str(p), dtype=np.uint8)
    return cv2.imdecode(data, cv2.IMREAD_COLOR) if data.size > 0 else None

def crop_letterbox_224(img_bgr: np.ndarray, box, pad_ratio=0.08):
    H, W = img_bgr.shape[:2]
    x0, y0, x1, y1 = [int(round(v)) for v in box]
    bw, bh = max(1, x1 - x0), max(1, y1 - y0)
    px, py = int(bw * pad_ratio), int(bh * pad_ratio)
    crop = img_bgr[max(0, y0 - py):min(H, y1 + py), max(0, x0 - px):min(W, x1 + px)]
    if crop.size == 0:
        return None
    ch, cw = crop.shape[:2]
    side = max(ch, cw)
    sq = np.full((side, side, 3), 114, dtype=np.uint8)
    oy, ox = (side - ch) // 2, (side - cw) // 2
    sq[oy:oy + ch, ox:ox + cw] = crop
    return cv2.resize(sq, (224, 224), interpolation=cv2.INTER_AREA)

def bimetallic_yellow_delta(img_bgr: np.ndarray, box) -> float:
    H, W = img_bgr.shape[:2]
    x0, y0, x1, y1 = max(0, int(round(box[0]))), max(0, int(round(box[1]))), min(W, int(round(box[2]))), min(H, int(round(box[3])))
    if x1 - x0 < 28 or y1 - y0 < 28:
        return 0.0
    crop = cv2.resize(img_bgr[y0:y1, x0:x1], (64, 64), interpolation=cv2.INTER_AREA).astype(np.float32)
    yy, xx = np.mgrid[0:64, 0:64]
    r = np.sqrt((xx - 31.5) ** 2 + (yy - 31.5) ** 2) / 32.0
    yellow = 0.5 * (crop[:, :, 2] + crop[:, :, 1]) - crop[:, :, 0]
    inner, outer = yellow[r <= 0.48], yellow[(r >= 0.68) & (r <= 0.90)]
    return float(inner.mean() - outer.mean()) if inner.size >= 10 and outer.size >= 10 else 0.0

def export_models():
    import onnx2tf.onnx2tf as o2tf_mod
    import onnx2tf.utils.common_functions as o2tf_common
    _dummy_calib = lambda *a, **kw: np.zeros((2, 128, 128, 3), dtype=np.float32)
    o2tf_common.download_test_image_data = _dummy_calib
    o2tf_mod.download_test_image_data = _dummy_calib

    s1_pt = S1_DIR / "yolo11s_currency_r2" / "weights" / "best.pt"
    s2_pt = S2_DIR / "mobilenetv3_large_r2_best.pt"

    print("=== 1. Exporting Stage-1 YOLO11s R2 -> ONNX -> FP16 TFLite ===", flush=True)
    s1_onnx = s1_pt.with_suffix(".onnx")
    if not s1_onnx.exists():
        s1_onnx = Path(YOLO(str(s1_pt)).export(format="onnx", imgsz=640, opset=17, simplify=True))
    tf_s1_dir = EXPORT_DIR / "tf_s1_saved"
    if tf_s1_dir.exists():
        shutil.rmtree(tf_s1_dir)
    onnx2tf.convert(
        input_onnx_file_path=str(s1_onnx),
        output_folder_path=str(tf_s1_dir),
        output_signaturedefs=True,
        non_verbose=True,
    )
    s1_fp16 = list(tf_s1_dir.glob("*float16.tflite"))[0]
    s1_tflite = EXPORT_DIR / "tr_currency_yolo11s_640.tflite"
    shutil.copy2(s1_fp16, s1_tflite)
    print(f"  Stage-1 FP16 TFLite OK: {s1_tflite.name} ({s1_tflite.stat().st_size/1e6:.2f} MB)", flush=True)

    print("\n=== 2. Exporting Stage-2 MobileNetV3-Large R2 -> ONNX -> FP16 TFLite ===", flush=True)
    ckpt = torch.load(s2_pt, map_location="cpu", weights_only=False)
    ver_cpu = NormalizedBackbone(ckpt["arch"], num_classes=13, drop_rate=0.0).eval()
    ver_cpu.load_state_dict(ckpt["state_dict"])
    s2_onnx = EXPORT_DIR / "tr_currency_verifier_224.onnx"
    torch.onnx.export(
        ver_cpu, torch.randn(1, 3, 224, 224), str(s2_onnx),
        input_names=["images"], output_names=["logits"],
        opset_version=17, dynamo=False,
    )
    tf_s2_dir = EXPORT_DIR / "tf_s2_saved"
    if tf_s2_dir.exists():
        shutil.rmtree(tf_s2_dir)
    onnx2tf.convert(
        input_onnx_file_path=str(s2_onnx),
        output_folder_path=str(tf_s2_dir),
        output_signaturedefs=True,
        non_verbose=True,
    )
    s2_fp16 = list(tf_s2_dir.glob("*float16.tflite"))[0]
    s2_tflite = EXPORT_DIR / "tr_currency_verifier_224.tflite"
    shutil.copy2(s2_fp16, s2_tflite)
    print(f"  Stage-2 FP16 TFLite OK: {s2_tflite.name} ({s2_tflite.stat().st_size/1e6:.2f} MB)", flush=True)
    return s1_tflite, s2_tflite

def verify_tflite_end_to_end(s1_tflite: Path, s2_tflite: Path):
    print("\n=== 3. EXACT ANDROID TFLITE END-TO-END VERIFICATION ===", flush=True)
    interp_s1 = tf.lite.Interpreter(model_path=str(s1_tflite), num_threads=4)
    interp_s1.allocate_tensors()
    s1_in, s1_out = interp_s1.get_input_details()[0], interp_s1.get_output_details()[0]
    print(f"  Stage-1 IO: in={s1_in['shape']} {s1_in['dtype']} -> out={s1_out['shape']} {s1_out['dtype']}", flush=True)

    interp_s2 = tf.lite.Interpreter(model_path=str(s2_tflite), num_threads=4)
    interp_s2.allocate_tensors()
    s2_in, s2_out = interp_s2.get_input_details()[0], interp_s2.get_output_details()[0]
    print(f"  Stage-2 IO: in={s2_in['shape']} {s2_in['dtype']} -> out={s2_out['shape']} {s2_out['dtype']}", flush=True)

    def infer_s2_probs(crop_bgr):
        rgb = cv2.cvtColor(crop_bgr, cv2.COLOR_BGR2RGB).astype(np.float32) / 255.0
        inp = np.transpose(rgb, (2, 0, 1))[None, ...] if s2_in["shape"][1] == 3 else rgb[None, ...]
        interp_s2.set_tensor(s2_in["index"], inp)
        interp_s2.invoke()
        logits = interp_s2.get_tensor(s2_out["index"])[0]
        e = np.exp(logits - np.max(logits))
        return e / np.sum(e)

    def infer_hybrid_tflite(img_bgr, conf_thr=0.28):
        H, W = img_bgr.shape[:2]
        sc = min(640.0 / W, 640.0 / H)
        nw, nh = int(round(W * sc)), int(round(H * sc))
        px, py = (640 - nw) // 2, (640 - nh) // 2
        lb = np.full((640, 640, 3), 114, dtype=np.uint8)
        lb[py:py + nh, px:px + nw] = cv2.resize(img_bgr, (nw, nh), interpolation=cv2.INTER_AREA)
        rgb = cv2.cvtColor(lb, cv2.COLOR_BGR2RGB).astype(np.float32) / 255.0
        inp = np.transpose(rgb, (2, 0, 1))[None, ...] if s1_in["shape"][1] == 3 else rgb[None, ...]
        interp_s1.set_tensor(s1_in["index"], inp)
        interp_s1.invoke()
        raw = interp_s1.get_tensor(s1_out["index"])[0]
        if raw.shape[0] == 16:
            raw = raw.T
        scores = raw[:, 4:]
        cids = np.argmax(scores, axis=1)
        confs = scores[np.arange(len(scores)), cids]
        keep = confs >= conf_thr
        if not np.any(keep):
            return [], []
        boxes_xywh = raw[keep, :4].copy()
        if boxes_xywh[:, 2].max() <= 2.0:
            boxes_xywh *= 640.0
        cids, confs = cids[keep], confs[keep]
        x0 = np.clip((boxes_xywh[:, 0] - boxes_xywh[:, 2] * 0.5 - px) / sc, 0, W)
        y0 = np.clip((boxes_xywh[:, 1] - boxes_xywh[:, 3] * 0.5 - py) / sc, 0, H)
        x1 = np.clip((boxes_xywh[:, 0] + boxes_xywh[:, 2] * 0.5 - px) / sc, 0, W)
        y1 = np.clip((boxes_xywh[:, 1] + boxes_xywh[:, 3] * 0.5 - py) / sc, 0, H)

        order = np.argsort(-confs)
        selected = []
        while len(order) > 0:
            i = order[0]
            selected.append(i)
            if len(order) == 1:
                break
            rest = order[1:]
            ix0, iy0 = np.maximum(x0[i], x0[rest]), np.maximum(y0[i], y0[rest])
            ix1, iy1 = np.minimum(x1[i], x1[rest]), np.minimum(y1[i], y1[rest])
            inter = np.maximum(0, ix1 - ix0) * np.maximum(0, iy1 - iy0)
            a_i = max(1.0, (x1[i] - x0[i]) * (y1[i] - y0[i]))
            a_r = np.maximum(1.0, (x1[rest] - x0[rest]) * (y1[rest] - y0[rest]))
            order = rest[(inter / (a_i + a_r - inter + 1e-6)) <= 0.48]

        raw_out = [(CLASSES_12[int(cids[i])], round(float(confs[i]), 3)) for i in selected[:12]]
        final = []
        for i in selected[:12]:
            box = [float(x0[i]), float(y0[i]), float(x1[i]), float(y1[i])]
            det_cid, det_conf = int(cids[i]), float(confs[i])
            crop = crop_letterbox_224(img_bgr, box, 0.08)
            if crop is None:
                continue
            probs = infer_s2_probs(crop)
            p_bg = float(probs[12])
            if p_bg >= 0.42:
                continue
            fused = probs[:12] * 0.55
            fused[det_cid] += det_conf * 0.45
            best_cid = int(np.argmax(fused))
            p_best = float(probs[best_cid])
            best_fused = float(fused[best_cid])

            # Guard 1: Don't flip Stage-1 confident 1TL to 5TL on obverse glare unless Stage-2 is overwhelming (>=0.95)
            if det_cid == 4 and best_cid == 5 and det_conf >= 0.72 and p_best < 0.95:
                best_cid = 4
                p_best = float(probs[4])
                best_fused = float(fused[4])

            bw, bh = box[2] - box[0], box[3] - box[1]
            aspect = bw / max(1.0, bh)
            # Guard 2: Banknote anti-hallucination
            if best_cid >= 6:
                if p_bg >= 0.25 or (p_best < 0.40 and det_conf < 0.75):
                    continue
                if 0.78 <= aspect <= 1.28 and float(probs[:6].max()) >= 0.30:
                    best_cid = int(np.argmax(probs[:6]))
                    p_best = float(probs[best_cid])
                    best_fused = float(fused[best_cid])

            if best_fused < 0.44 or (p_best < 0.30 and det_conf < 0.68):
                continue

            # Guard 3: Stage-3 Bimetallic Ring Physics
            dy = 0.0
            if best_cid < 6 and 0.72 <= aspect <= 1.38:
                dy = bimetallic_yellow_delta(img_bgr, box)
                if best_cid in (2, 4) and p_best < 0.80 and dy >= 5.5 and float(probs[3]) >= 0.12:
                    best_cid = 3
                elif best_cid == 3 and p_best < 0.80 and dy <= -5.0 and float(probs[4]) >= 0.12:
                    best_cid = 4

            final.append({
                "label": CLASSES_12[best_cid],
                "det": round(det_conf, 3),
                "ver": round(p_best, 3),
                "bg": round(p_bg, 3),
                "dY": round(dy, 1),
            })
        return raw_out, final

    user_ss = [
        ("SS1 (2x 1TL + edge 50kr)", UPLOADS / "media_1797247304526_961c10c2.jpg"),
        ("SS2 (closeup 90deg 50kr, NO 20TL!)", UPLOADS / "media_1797247304531_00c6f7bb.jpg"),
        ("SS3 (black mouse+earbuds, ZERO money!)", UPLOADS / "media_1797247304536_a5cbfd67.jpg"),
        ("SS4 (2x bright 1TL + 1x 50kr = 2.50 TL)", UPLOADS / "media_1797247304542_bb05fdb2.jpg"),
    ]
    print("\n  >>> EXACT TFLITE RESULTS ON USER'S 4 REAL UNSEEN SCREENSHOTS:", flush=True)
    for title, p in user_ss:
        im = imread_u(p)
        H, W = im.shape[:2]
        cam = im[int(H * 0.08):int(H * 0.80), :]
        raw_d, hyb_d = infer_hybrid_tflite(cam)
        print(f"    {title}\n      RAW S1 : {raw_d}\n      HYB 3S : {hyb_d}", flush=True)

    # 107 UNSEEN random internet photos
    holdout = sorted((SCRATCH / "bv30_v2" / "random_internet_holdout").glob("*.jpg"))
    raw_fp, hyb_fp = 0, 0
    for p in holdout:
        im = imread_u(p)
        if im is None:
            continue
        r, h = infer_hybrid_tflite(im, conf_thr=0.30)
        if len(r) > 0: raw_fp += 1
        if len(h) > 0: hyb_fp += 1
    print(f"\n  >>> TFLITE UNSEEN RANDOM INTERNET NON-MONEY (107 photos): RAW_FP={raw_fp}/107 ({raw_fp/len(holdout)*100:.2f}%) -> 3-STAGE_FP={hyb_fp}/107 ({hyb_fp/len(holdout)*100:.2f}%)", flush=True)

    # 180 UNSEEN real hand-held banknotes (ozgurshn/test)
    oz_root = list((RAW / "github" / "ozgurshn_TurkishBanknoteDataset").glob("TurkishBanknoteDataset*"))[0]
    oz_ok, oz_tot = 0, 0
    for denom in ("5", "10", "20", "50", "100", "200"):
        gt = f"banknote_{denom}"
        for p in sorted((oz_root / "test" / denom).glob("*.jpg")):
            im = imread_u(p)
            if im is None:
                continue
            oz_tot += 1
            _, h = infer_hybrid_tflite(im, conf_thr=0.22)
            if any(d["label"] == gt for d in h):
                oz_ok += 1
    print(f"  >>> TFLITE UNSEEN REAL HAND-HELD BANKNOTES (ozgurshn/test): {oz_ok}/{oz_tot} ({oz_ok/max(1,oz_tot)*100:.2f}%)", flush=True)

    # Wild multi-coin photos
    wild_coins = (
        list((RAW / "github" / "mehmetakifdurann_turkish_coin_counter").rglob("coins*.jpg"))
        + list((RAW / "github" / "mehmetakifdurann_turkish_coin_counter").rglob("coins*.png"))
        + list((RAW / "github" / "iremgeciit_coin-detection-opencv").rglob("images/coins.jpg"))
    )
    print("  >>> TFLITE REAL WILD MULTI-COIN PHOTOS:", flush=True)
    for p in wild_coins:
        im = imread_u(p)
        if im is not None:
            _, h = infer_hybrid_tflite(im)
            print(f"    {p.parent.name}/{p.name}: {[d['label'] for d in h]}", flush=True)

if __name__ == "__main__":
    s1_t, s2_t = export_models()
    verify_tflite_end_to_end(s1_t, s2_t)
