import json
import math
import random
import shutil
import time
from pathlib import Path
import cv2
import numpy as np
import torch
import torch.nn as nn
from torch.utils.data import DataLoader, WeightedRandomSampler
from torchvision import datasets, transforms
import timm
from ultralytics import YOLO
import tensorflow as tf

random.seed(2026)
np.random.seed(2026)

SCRATCH = Path(r"C:\Users\ameli\.gemini\antigravity\brain\c43c4ac1-b237-405c-b3de-560949702d6c\scratch")
BASE = SCRATCH / "currency_v2"
RAW = BASE / "raw_sources"
YOLO_DS = BASE / "yolo_ds"
CLS_DS = BASE / "cls_ds"
S1_DIR = BASE / "stage1_models"
S2_DIR = BASE / "stage2_models"
EXPORT_V3 = BASE / "exported_tflite_v3"
EXPORT_V3.mkdir(parents=True, exist_ok=True)
UPLOADS = Path(r"C:\Users\ameli\.gemini\antigravity\brain\c43c4ac1-b237-405c-b3de-560949702d6c\.user_uploaded")

CLASSES_12 = [
    "coin_5", "coin_10", "coin_25", "coin_50", "coin_100", "coin_500",
    "banknote_5", "banknote_10", "banknote_20", "banknote_50", "banknote_100", "banknote_200",
]
CLASSES_13 = CLASSES_12 + ["NOT_MONEY"]
CLASS_TO_ID = {c: i for i, c in enumerate(CLASSES_12)}
COIN_CLASSES = CLASSES_12[:6]

# Reuse clean template/rendering helpers from build_currency_v2_dataset
import sys
sys.path.insert(0, str(SCRATCH))
from build_currency_v2_dataset import (
    load_templates, build_procedural_bg_bank, augment_coin_photometric,
    warp_sprite_3d, composite_with_shadow, apply_camera_video_effects,
    boxes_overlap_too_much, imread_unicode, imwrite_jpg,
)

class FixedOrderImageFolder(datasets.ImageFolder):
    def find_classes(self, directory):
        return CLASSES_13, {c: i for i, c in enumerate(CLASSES_13)}

class RandomDistanceDegrade:
    """Simulates far-away small coin capture: downscales to 22..68px then bilinear upscales back to 224px!"""
    def __init__(self, p=0.45):
        self.p = p

    def __call__(self, pil_img):
        if random.random() >= self.p:
            return pil_img
        arr = np.array(pil_img)
        small = random.choice([24, 30, 36, 44, 54, 68])
        tiny = cv2.resize(arr, (small, small), interpolation=cv2.INTER_AREA)
        if random.random() < 0.4:
            tiny = cv2.GaussianBlur(tiny, (3, 3), random.uniform(0.3, 0.8))
        up = cv2.resize(tiny, (224, 224), interpolation=cv2.INTER_LINEAR)
        from PIL import Image
        return Image.fromarray(up)

class NormalizedBackbone(nn.Module):
    def __init__(self, arch_name: str, num_classes: int = 13, drop_rate: float = 0.2):
        super().__init__()
        self.register_buffer("mean", torch.tensor([0.485, 0.456, 0.406]).view(1, 3, 1, 1))
        self.register_buffer("std", torch.tensor([0.229, 0.224, 0.225]).view(1, 3, 1, 1))
        self.backbone = timm.create_model(arch_name, pretrained=False, num_classes=num_classes, drop_rate=drop_rate)

    def forward(self, x):
        return self.backbone((x - self.mean) / self.std)

def save_distance_crop(img_bgr: np.ndarray, box, cls_name: str, out_path: Path):
    H, W = img_bgr.shape[:2]
    x0, y0, x1, y1 = [int(round(v)) for v in box]
    bw, bh = max(1, x1 - x0), max(1, y1 - y0)
    px, py = int(bw * 0.08), int(bh * 0.08)
    crop = img_bgr[max(0, y0 - py):min(H, y1 + py), max(0, x0 - px):min(W, x1 + px)]
    if crop.size == 0:
        return False
    ch, cw = crop.shape[:2]
    side = max(ch, cw)
    sq = np.full((side, side, 3), 114, dtype=np.uint8)
    oy, ox = (side - ch) // 2, (side - cw) // 2
    sq[oy:oy + ch, ox:ox + cw] = crop
    sq = cv2.resize(sq, (224, 224), interpolation=cv2.INTER_LINEAR)
    imwrite_jpg(out_path, sq, quality=random.randint(75, 92))
    return True

def generate_scale_decoupled_v3_data():
    """
    Eliminates the distance-based 'small box = 10 kr' shortcut!
    Every single coin class (5kr, 10kr, 25kr, 50kr, 1TL, 5TL) is rendered across
    the EXACT SAME pixel-size spectrum: tiny far-away (24..64px) -> medium (65..135px) -> giant macro (140..340px)!
    """
    print("=== Step 1: Generating Scale-Decoupled Distance-Proof Coin Data (v3) ===", flush=True)
    t0 = time.time()
    templates = load_templates()
    # Keep coin_500 strictly circulation coins (remove collector commemorative coins if any)
    proc_bank = build_procedural_bg_bank(90)
    bg_train_paths = list((SCRATCH / "bv30_v2" / "images" / "train").glob("*.jpg"))
    bg_val_paths = list((SCRATCH / "bv30_v2" / "images" / "val").glob("*.jpg"))
    random.shuffle(bg_train_paths); random.shuffle(bg_val_paths)
    real_tr = [cv2.resize(im, (640, 640)) for p in bg_train_paths[:260] if (im := imread_unicode(p, cv2.IMREAD_COLOR)) is not None]
    real_va = [cv2.resize(im, (640, 640)) for p in bg_val_paths[:90] if (im := imread_unicode(p, cv2.IMREAD_COLOR)) is not None]

    def sample_bg(split):
        if random.random() < 0.48:
            im = random.choice(proc_bank).copy()
            if random.random() < 0.5:
                im = cv2.flip(im, random.choice([0, 1, -1]))
            im = cv2.convertScaleAbs(im, alpha=random.uniform(0.84, 1.18), beta=random.uniform(-16, 16))
        else:
            im = random.choice(real_tr if split == "train" else real_va).copy()
        if random.random() < 0.45:
            im = im[:, 80:560].copy()
        return im

    cls_crop_idx = {"train": {c: 0 for c in COIN_CLASSES}, "val": {c: 0 for c in COIN_CLASSES}}

    for split, n_imgs in (("train", 2400), ("val", 300)):
        for i in range(n_imgs):
            bg = sample_bg(split)
            H, W = bg.shape[:2]
            min_dim = min(H, W)

            # Sample distance bucket COMPLETELY INDEPENDENTLY of coin denomination!
            # 42% FAR AWAY (24..64px — directly cures 50 kr read as 10 kr from distance!)
            # 33% MEDIUM (65..135px)
            # 25% CLOSE-UP GIANT (140..320px — including giant 10kr & 5kr so big != 1TL!)
            bucket = random.choices(["far", "mid", "macro"], weights=[0.42, 0.33, 0.25])[0]
            if bucket == "far":
                n_coins = random.randint(1, 3)
                d_min, d_max = 26, 66
            elif bucket == "mid":
                n_coins = random.randint(1, 3)
                d_min, d_max = 67, 138
            else:
                n_coins = 1 if random.random() < 0.78 else 2
                d_min, d_max = 140, min(310, int(min_dim * 0.62))

            annos, placed = [], []
            for _ in range(n_coins):
                # Oversample 50kr, 10kr, 25kr, 1TL, 5kr (the distance-confused classes!)
                cls = random.choices(COIN_CLASSES, weights=[0.13, 0.19, 0.17, 0.25, 0.16, 0.10])[0]
                tpl = random.choice(templates[cls])
                aug = augment_coin_photometric(tpl)
                # CRITICAL: diam_px is sampled strictly from [d_min, d_max] INDEPENDENT of COIN_DIAM_MM!
                diam_px = random.randint(d_min, max(d_min + 2, d_max))
                sprite = warp_sprite_3d(aug, diam_px, diam_px, random.uniform(0, 360), random.uniform(0.02, 0.18))
                for _t in range(10):
                    m = min(diam_px // 2 + 4, min_dim // 4)
                    cx = random.randint(m, max(m, W - m))
                    cy = random.randint(m, max(m, H - m))
                    cand = (cx - sprite.shape[1] // 2, cy - sprite.shape[0] // 2, cx + sprite.shape[1] // 2, cy + sprite.shape[0] // 2)
                    if not any(boxes_overlap_too_much(cand, pb, 0.10) for pb in placed):
                        box = composite_with_shadow(bg, sprite, cx, cy)
                        if box is not None:
                            annos.append((cls, box)); placed.append(box)
                        break

            if not annos:
                continue
            bg = apply_camera_video_effects(bg)
            stem = f"v3_dist_{i:05d}"
            imwrite_jpg(YOLO_DS / "images" / split / f"{stem}.jpg", bg, quality=random.randint(74, 92))
            lines = []
            for cls_name, (x0, y0, x1, y1) in annos:
                bw, bh = (x1 - x0) / W, (y1 - y0) / H
                if bw >= 0.025 and bh >= 0.025:
                    lines.append(f"{CLASS_TO_ID[cls_name]} {((x0+x1)*0.5)/W:.6f} {((y0+y1)*0.5)/H:.6f} {bw:.6f} {bh:.6f}")
            (YOLO_DS / "labels" / split / f"{stem}.txt").write_text("\n".join(lines), encoding="utf-8")

            # Also save these exact real-distance low-res crops straight into Stage-2 cls_ds!
            for cls_name, box in annos:
                cidx = cls_crop_idx[split][cls_name]
                if cidx < (700 if split == "train" else 110):
                    out_p = CLS_DS / split / cls_name / f"v3dist_{cidx:05d}.jpg"
                    if save_distance_crop(bg, box, cls_name, out_p):
                        cls_crop_idx[split][cls_name] += 1

    print(f"  Generated 2400 train + 300 val scale-decoupled images in {time.time()-t0:.1f}s!", flush=True)
    print(f"  Added Stage-2 distance crops (train): {cls_crop_idx['train']}", flush=True)

def train_stage2_v3():
    print("\n=== Step 2: Training Stage-2 Distance-Proof MobileNetV3-Large v3 (6 epochs) ===", flush=True)
    device = torch.device("cuda" if torch.cuda.is_available() else "cpu")
    r2_ckpt = torch.load(S2_DIR / "mobilenetv3_large_r2_best.pt", map_location=device, weights_only=False)
    model = NormalizedBackbone(r2_ckpt["arch"], num_classes=13, drop_rate=0.2).to(device)
    model.load_state_dict(r2_ckpt["state_dict"])

    train_tf = transforms.Compose([
        transforms.Resize((224, 224)),
        RandomDistanceDegrade(p=0.45),  # Far-away 24..68px blur simulation!
        transforms.RandomApply([transforms.ColorJitter(brightness=0.35, contrast=0.35, saturation=0.30, hue=0.04)], p=0.75),
        transforms.RandomHorizontalFlip(p=0.3),
        transforms.RandomVerticalFlip(p=0.3),
        transforms.RandomRotation(degrees=180, fill=(114, 114, 114)),
        transforms.ToTensor(),
        transforms.RandomErasing(p=0.14, scale=(0.02, 0.10), value=0.5),
    ])
    val_tf = transforms.Compose([transforms.Resize((224, 224)), transforms.ToTensor()])
    train_ds = FixedOrderImageFolder(str(CLS_DS / "train"), transform=train_tf)
    val_ds = FixedOrderImageFolder(str(CLS_DS / "val"), transform=val_tf)

    targets = np.array(train_ds.targets)
    cls_counts = np.bincount(targets, minlength=13).astype(np.float64)
    cls_weights = 1.0 / np.maximum(1.0, cls_counts)
    cls_weights[12] *= 2.0  # NOT_MONEY
    cls_weights[3] *= 1.35  # 50 kr
    cls_weights[1] *= 1.20  # 10 kr
    sampler = WeightedRandomSampler(weights=torch.from_numpy(cls_weights[targets]).double(), num_samples=len(train_ds), replacement=True)

    train_loader = DataLoader(train_ds, batch_size=48, sampler=sampler, num_workers=2, pin_memory=True, drop_last=True)
    val_loader = DataLoader(val_ds, batch_size=48, shuffle=False, num_workers=2, pin_memory=True)

    criterion = nn.CrossEntropyLoss(label_smoothing=0.05)
    optimizer = torch.optim.AdamW(model.parameters(), lr=1.5e-4, weight_decay=1e-2)
    scheduler = torch.optim.lr_scheduler.CosineAnnealingLR(optimizer, T_max=6, eta_min=1e-5)
    scaler = torch.amp.GradScaler("cuda")

    best_score = -1.0
    v3_path = S2_DIR / "mobilenetv3_large_v3_best.pt"
    t0 = time.time()
    for ep in range(1, 7):
        model.train()
        tr_ok, tr_tot = 0, 0
        for imgs, labels in train_loader:
            imgs, labels = imgs.to(device, non_blocking=True), labels.to(device, non_blocking=True)
            optimizer.zero_grad(set_to_none=True)
            with torch.amp.autocast("cuda"):
                logits = model(imgs)
                loss = criterion(logits, labels)
            scaler.scale(loss).backward()
            scaler.step(optimizer)
            scaler.update()
            tr_ok += int((logits.argmax(1) == labels).sum().item()); tr_tot += imgs.size(0)
        scheduler.step()

        model.eval()
        v_ok, v_tot, c_ok, c_tot, nm_ok, nm_tot = 0, 0, 0, 0, 0, 0
        with torch.no_grad():
            for imgs, labels in val_loader:
                imgs, labels = imgs.to(device, non_blocking=True), labels.to(device, non_blocking=True)
                preds = model(imgs).argmax(1)
                v_ok += int((preds == labels).sum().item()); v_tot += labels.size(0)
                m_c = labels < 6; c_ok += int((preds[m_c] == labels[m_c]).sum().item()); c_tot += int(m_c.sum().item())
                m_nm = labels == 12; nm_ok += int((preds[m_nm] == 12).sum().item()); nm_tot += int(m_nm.sum().item())
        va, ca, nma = v_ok / v_tot, c_ok / c_tot, nm_ok / nm_tot
        sc = 0.45 * va + 0.35 * ca + 0.20 * nma
        print(f"  S2-v3 Ep {ep}/6 ({time.time()-t0:5.1f}s) | tr={tr_ok/tr_tot*100:.2f}% | val={va*100:.2f}% (coins={ca*100:.2f}%, NOT_MONEY={nma*100:.2f}%)", flush=True)
        if sc > best_score:
            best_score = sc
            torch.save({"arch": r2_ckpt["arch"], "classes": CLASSES_13, "state_dict": model.state_dict()}, v3_path)

    del model
    torch.cuda.empty_cache()
    return v3_path

def train_stage1_v3():
    print("\n=== Step 3: Training Stage-1 Scale-Invariant YOLO11s Currency v3 (10 epochs) ===", flush=True)
    r2_pt = S1_DIR / "yolo11s_currency_r2" / "weights" / "best.pt"
    model = YOLO(str(r2_pt))
    model.train(
        data=str(YOLO_DS / "data.yaml"),
        epochs=10,
        imgsz=640,
        batch=8,
        device=0,
        workers=4,
        amp=True,
        project=str(S1_DIR),
        name="yolo11s_currency_v3",
        exist_ok=True,
        optimizer="AdamW",
        lr0=0.0005,
        lrf=0.08,
        cos_lr=True,
        warmup_epochs=1.0,
        mosaic=0.35,
        close_mosaic=4,
        mixup=0.0,
        degrees=10.0,
        scale=0.55,
        fliplr=0.5,
        flipud=0.5,
        hsv_s=0.40,
        hsv_v=0.40,
        erasing=0.12,
        plots=False,
        verbose=True,
    )
    v3_pt = S1_DIR / "yolo11s_currency_v3" / "weights" / "best.pt"
    val_res = YOLO(str(v3_pt)).val(data=str(YOLO_DS / "data.yaml"), imgsz=640, batch=8, device=0, workers=2, plots=False, verbose=False)
    print(f">>> Stage-1 YOLO11s v3 DONE | mAP50={val_res.box.map50*100:.2f}% | mAP50-95={val_res.box.map*100:.2f}% | P={val_res.box.mp*100:.2f}% | R={val_res.box.mr*100:.2f}%", flush=True)
    del model
    torch.cuda.empty_cache()
    return v3_pt

def export_v3_tflite(s1_pt: Path, s2_pt: Path):
    print("\n=== Step 4: Exporting Currency v3 Stage-1 & Stage-2 to FP16 TFLite ===", flush=True)
    import onnx2tf
    import onnx2tf.onnx2tf as o2tf_mod
    import onnx2tf.utils.common_functions as o2tf_common
    _dummy = lambda *a, **kw: np.zeros((2, 128, 128, 3), dtype=np.float32)
    o2tf_common.download_test_image_data = _dummy
    o2tf_mod.download_test_image_data = _dummy

    s1_onnx = Path(YOLO(str(s1_pt)).export(format="onnx", imgsz=640, opset=17, simplify=True))
    tf_s1 = EXPORT_V3 / "tf_s1"
    if tf_s1.exists(): shutil.rmtree(tf_s1)
    onnx2tf.convert(input_onnx_file_path=str(s1_onnx), output_folder_path=str(tf_s1), output_signaturedefs=True, non_verbose=True)
    s1_t = EXPORT_V3 / "tr_currency_yolo11s_640.tflite"
    shutil.copy2(list(tf_s1.glob("*float16.tflite"))[0], s1_t)

    ckpt = torch.load(s2_pt, map_location="cpu", weights_only=False)
    ver_cpu = NormalizedBackbone(ckpt["arch"], num_classes=13, drop_rate=0.0).eval()
    ver_cpu.load_state_dict(ckpt["state_dict"])
    s2_onnx = EXPORT_V3 / "tr_currency_verifier_224.onnx"
    torch.onnx.export(ver_cpu, torch.randn(1, 3, 224, 224), str(s2_onnx), input_names=["images"], output_names=["logits"], opset_version=17, dynamo=False)
    tf_s2 = EXPORT_V3 / "tf_s2"
    if tf_s2.exists(): shutil.rmtree(tf_s2)
    onnx2tf.convert(input_onnx_file_path=str(s2_onnx), output_folder_path=str(tf_s2), output_signaturedefs=True, non_verbose=True)
    s2_t = EXPORT_V3 / "tr_currency_verifier_224.tflite"
    shutil.copy2(list(tf_s2.glob("*float16.tflite"))[0], s2_t)
    print(f"  Exported v3 TFLites: S1={s1_t.stat().st_size/1e6:.2f} MB, S2={s2_t.stat().st_size/1e6:.2f} MB", flush=True)
    return s1_t, s2_t

def compute_alloy_metrics(crop_bgr_224: np.ndarray):
    """Upgraded Stage-3 Physical Alloy Guard: returns (deltaY = innerY - outerY, outerY, innerY)."""
    c = cv2.resize(crop_bgr_224, (64, 64), interpolation=cv2.INTER_AREA).astype(np.float32)
    yy, xx = np.mgrid[0:64, 0:64]
    r = np.sqrt((xx - 31.5) ** 2 + (yy - 31.5) ** 2) / (64.0 * 0.43)
    yellow = 0.5 * (c[:, :, 2] + c[:, :, 1]) - c[:, :, 0]
    inner = yellow[r <= 0.48]
    outer = yellow[(r >= 0.68) & (r <= 0.90)]
    if inner.size < 8 or outer.size < 8:
        return 0.0, 0.0, 0.0
    iy, oy = float(inner.mean()), float(outer.mean())
    return iy - oy, oy, iy

def benchmark_distance_ladder(label_tag: str, s1_t: Path, s2_t: Path):
    """Compare v2 vs v3 directly on a 6-step Distance Ladder (32px, 44px, 60px, 90px, 150px, 260px) for 50kr & 10kr + SS1..SS4!"""
    print(f"\n================ DISTANCE LADDER + REAL BENCHMARK: {label_tag} ================", flush=True)
    i1 = tf.lite.Interpreter(model_path=str(s1_t), num_threads=4); i1.allocate_tensors()
    i2 = tf.lite.Interpreter(model_path=str(s2_t), num_threads=4); i2.allocate_tensors()
    in1, out1 = i1.get_input_details()[0], i1.get_output_details()[0]
    in2, out2 = i2.get_input_details()[0], i2.get_output_details()[0]

    def run_img(img_bgr, conf_thr=0.28):
        H, W = img_bgr.shape[:2]
        sc = min(640.0 / W, 640.0 / H)
        nw, nh = int(round(W * sc)), int(round(H * sc))
        px, py = (640 - nw) // 2, (640 - nh) // 2
        lb = np.full((640, 640, 3), 114, dtype=np.uint8)
        lb[py:py + nh, px:px + nw] = cv2.resize(img_bgr, (nw, nh), interpolation=cv2.INTER_LINEAR)
        rgb = cv2.cvtColor(lb, cv2.COLOR_BGR2RGB).astype(np.float32) / 255.0
        i1.set_tensor(in1["index"], rgb[None, ...]); i1.invoke()
        raw = i1.get_tensor(out1["index"])[0]
        if raw.shape[0] == 16: raw = raw.T
        scores = raw[:, 4:]
        cids = np.argmax(scores, axis=1)
        confs = scores[np.arange(len(scores)), cids]
        keep = confs >= conf_thr
        if not np.any(keep): return []
        xywh = raw[keep, :4].copy()
        if xywh[:, 2].max() <= 2.0: xywh *= 640.0
        cids, confs = cids[keep], confs[keep]
        x0 = np.clip((xywh[:, 0] - xywh[:, 2] * 0.5 - px) / sc, 0, W)
        y0 = np.clip((xywh[:, 1] - xywh[:, 3] * 0.5 - py) / sc, 0, H)
        x1 = np.clip((xywh[:, 0] + xywh[:, 2] * 0.5 - px) / sc, 0, W)
        y1 = np.clip((xywh[:, 1] + xywh[:, 3] * 0.5 - py) / sc, 0, H)
        order = np.argsort(-confs); sel = []
        while len(order) > 0:
            idx = order[0]; sel.append(idx)
            if len(order) == 1: break
            rest = order[1:]
            inter = np.maximum(0, np.minimum(x1[idx], x1[rest]) - np.maximum(x0[idx], x0[rest])) * np.maximum(0, np.minimum(y1[idx], y1[rest]) - np.maximum(y0[idx], y0[rest]))
            iou = inter / (max(1.0, (x1[idx]-x0[idx])*(y1[idx]-y0[idx])) + np.maximum(1.0, (x1[rest]-x0[rest])*(y1[rest]-y0[rest])) - inter + 1e-6)
            order = rest[iou <= 0.48]
        out = []
        for idx in sel[:10]:
            box = [float(x0[idx]), float(y0[idx]), float(x1[idx]), float(y1[idx])]
            det_cid, det_conf = int(cids[idx]), float(confs[idx])
            bw, bh = max(1.0, box[2] - box[0]), max(1.0, box[3] - box[1])
            p_x, p_y = int(bw * 0.08), int(bh * 0.08)
            crop = img_bgr[max(0, int(box[1])-p_y):min(H, int(box[3])+p_y), max(0, int(box[0])-p_x):min(W, int(box[2])+p_x)]
            if crop.size == 0: continue
            ch, cw = crop.shape[:2]; side = max(ch, cw)
            sq = np.full((side, side, 3), 114, dtype=np.uint8)
            sq[(side-ch)//2:(side-ch)//2+ch, (side-cw)//2:(side-cw)//2+cw] = crop
            sq224 = cv2.resize(sq, (224, 224), interpolation=cv2.INTER_LINEAR)
            i2.set_tensor(in2["index"], cv2.cvtColor(sq224, cv2.COLOR_BGR2RGB).astype(np.float32)[None, ...] / 255.0)
            i2.invoke()
            lg = i2.get_tensor(out2["index"])[0]
            probs = np.exp(lg - lg.max()); probs /= probs.sum()
            if float(probs[12]) >= 0.42: continue
            fused = probs[:12] * 0.55; fused[det_cid] += det_conf * 0.45
            best_cid = int(np.argmax(fused)); p_best = float(probs[best_cid]); best_fused = float(fused[best_cid])
            if det_cid == 4 and best_cid == 5 and det_conf >= 0.72 and p_best < 0.95:
                best_cid = 4; p_best = float(probs[4]); best_fused = float(fused[4])
            aspect = bw / bh
            if best_cid >= 6:
                if float(probs[12]) >= 0.25 or (p_best < 0.40 and det_conf < 0.75): continue
                if 0.78 <= aspect <= 1.28 and float(probs[:6].max()) >= 0.30:
                    best_cid = int(np.argmax(probs[:6])); p_best = float(probs[best_cid]); best_fused = float(fused[best_cid])
            if best_fused < 0.44 or (p_best < 0.30 and det_conf < 0.68): continue
            # UPGRADED Stage-3 Full Physical Alloy Guard (covers 5kr, 10kr, 25kr, 50kr, 1TL!)
            if best_cid < 6 and 0.72 <= aspect <= 1.38:
                dy, oy, iy = compute_alloy_metrics(sq224)
                # Silver outer + Brass inner -> MUST be 50 kr, NEVER 5kr/10kr/25kr/1TL!
                if best_cid in (0, 1, 2, 4) and p_best < 0.85 and dy >= 4.2 and float(probs[3]) >= 0.08:
                    best_cid = 3
                elif best_cid == 3 and p_best < 0.80 and dy <= -5.0 and float(probs[4]) >= 0.12:
                    best_cid = 4
            out.append((CLASSES_12[best_cid], round(best_fused, 3)))
        return out

    # 1. REAL-WORLD DISTANCE LADDER TEST on SS2's REAL 50 KURUŞ COIN downscaled to 6 real distances (36px..260px)!
    ss2 = imread_unicode(UPLOADS / "media_1797247304531_00c6f7bb.jpg", cv2.IMREAD_COLOR)
    H2, W2 = ss2.shape[:2]
    cam2 = ss2[int(H2 * 0.08):int(H2 * 0.80), :]
    # Simulate stepping further away from the REAL 50 kuruş coin by scaling cam2 down into a realistic wood canvas!
    print("  --- 1. REAL 50 KURUŞ DISTANCE LADDER (SS2 zoomed out to 6 distances!) ---", flush=True)
    for frac, dist_cm in [(1.00, "15cm"), (0.65, "25cm"), (0.45, "35cm"), (0.32, "48cm"), (0.22, "65cm"), (0.16, "85cm")]:
        canvas = cv2.resize(cam2[:200, :200], (640, 640))  # pure wood border from SS2
        nh, nw = int(cam2.shape[0] * frac * 0.55), int(cam2.shape[1] * frac * 0.55)
        small_cam = cv2.resize(cam2, (max(32, nw), max(32, nh)), interpolation=cv2.INTER_AREA)
        oy, ox = (640 - small_cam.shape[0]) // 2, (640 - small_cam.shape[1]) // 2
        canvas[oy:oy + small_cam.shape[0], ox:ox + small_cam.shape[1]] = small_cam
        coin_px = int(280 * frac * 0.55)
        dets = run_img(canvas)
        print(f"    ~{dist_cm} (coin ~{coin_px:3d}px): {dets}", flush=True)

    # 2. ALL 4 REAL UNSEEN SCREENSHOTS (SS1..SS4)
    print("  --- 2. USER'S 4 REAL SCREENSHOTS (SS1..SS4) ---", flush=True)
    for name, fn in [
        ("SS1", "media_1797247304526_961c10c2.jpg"),
        ("SS2", "media_1797247304531_00c6f7bb.jpg"),
        ("SS3", "media_1797247304536_a5cbfd67.jpg"),
        ("SS4", "media_1797247304542_bb05fdb2.jpg"),
    ]:
        im = imread_unicode(UPLOADS / fn, cv2.IMREAD_COLOR)
        H, W = im.shape[:2]
        print(f"    {name}: {run_img(im[int(H*0.08):int(H*0.80), :])}", flush=True)

    # 3. 107 UNSEEN RANDOM INTERNET NON-MONEY PHOTOS
    holdout = sorted((SCRATCH / "bv30_v2" / "random_internet_holdout").glob("*.jpg"))
    fp = sum(1 for p in holdout if (im := imread_unicode(p, cv2.IMREAD_COLOR)) is not None and len(run_img(im, 0.30)) > 0)
    print(f"  --- 3. UNSEEN RANDOM NON-MONEY (107 photos): FP = {fp}/{len(holdout)} ({fp/len(holdout)*100:.2f}%) ---", flush=True)

    # 4. 180 UNSEEN REAL HAND-HELD BANKNOTES (ozgurshn/test)
    oz_test = list((RAW / "github" / "ozgurshn_TurkishBanknoteDataset").glob("TurkishBanknoteDataset*"))[0] / "test"
    ok, tot = 0, 0
    for d in ("5", "10", "20", "50", "100", "200"):
        gt = f"banknote_{d}"
        for p in sorted((oz_test / d).glob("*.jpg")):
            im = imread_unicode(p, cv2.IMREAD_COLOR)
            if im is None: continue
            tot += 1
            if any(lbl == gt for lbl, _ in run_img(im, 0.22)): ok += 1
    print(f"  --- 4. UNSEEN REAL BANKNOTES (ozgurshn/test): {ok}/{tot} ({ok/max(1,tot)*100:.2f}%) ---", flush=True)

def main():
    # First measure BEFORE (v2) on the exact Real 50 Kurus Distance Ladder!
    benchmark_distance_ladder(
        "BEFORE (v2)",
        BASE / "exported_tflite" / "tr_currency_yolo11s_640.tflite",
        BASE / "exported_tflite" / "tr_currency_verifier_224.tflite",
    )
    generate_scale_decoupled_v3_data()
    s2_v3 = train_stage2_v3()
    s1_v3 = train_stage1_v3()
    s1_t, s2_t = export_v3_tflite(s1_v3, s2_v3)
    benchmark_distance_ladder("AFTER (v3 DISTANCE-PROOF)", s1_t, s2_t)

if __name__ == "__main__":
    main()
