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

random.seed(99)
np.random.seed(99)

SCRATCH = Path(r"C:\Users\ameli\.gemini\antigravity\brain\c43c4ac1-b237-405c-b3de-560949702d6c\scratch")
BASE = SCRATCH / "currency_v2"
RAW = BASE / "raw_sources"
YOLO_DS = BASE / "yolo_ds"
CLS_DS = BASE / "cls_ds"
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

class FixedOrderImageFolder(datasets.ImageFolder):
    def find_classes(self, directory):
        return CLASSES_13, {c: i for i, c in enumerate(CLASSES_13)}

class NormalizedBackbone(nn.Module):
    def __init__(self, arch_name: str, num_classes: int = 13, drop_rate: float = 0.2):
        super().__init__()
        self.register_buffer("mean", torch.tensor([0.485, 0.456, 0.406]).view(1, 3, 1, 1))
        self.register_buffer("std", torch.tensor([0.229, 0.224, 0.225]).view(1, 3, 1, 1))
        self.backbone = timm.create_model(arch_name, pretrained=False, num_classes=num_classes, drop_rate=drop_rate)

    def forward(self, x):
        return self.backbone((x - self.mean) / self.std)

def imread_u(p: Path, flags=cv2.IMREAD_COLOR):
    data = np.fromfile(str(p), dtype=np.uint8)
    return cv2.imdecode(data, flags) if data.size > 0 else None

def imwrite_jpg(path: Path, img: np.ndarray, quality: int = 88):
    path.parent.mkdir(parents=True, exist_ok=True)
    ok, buf = cv2.imencode(".jpg", img, [int(cv2.IMWRITE_JPEG_QUALITY), quality])
    if ok:
        buf.tofile(str(path))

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

def make_circ_rgba(im):
    if im is None:
        return None
    if im.ndim == 2:
        im = cv2.cvtColor(im, cv2.COLOR_GRAY2BGRA)
    elif im.shape[2] == 3:
        gray = cv2.cvtColor(im, cv2.COLOR_BGR2GRAY)
        mask_fg = (gray < 246).astype(np.uint8)
        if 0.25 < mask_fg.mean() < 0.92:
            ys, xs = np.where(mask_fg > 0)
            im = im[ys.min():ys.max()+1, xs.min():xs.max()+1]
        im = cv2.cvtColor(im, cv2.COLOR_BGR2BGRA)
    else:
        ys, xs = np.where(im[:, :, 3] > 20)
        if len(xs) > 10:
            im = im[ys.min():ys.max()+1, xs.min():xs.max()+1]
    im = cv2.resize(im, (224, 224), interpolation=cv2.INTER_AREA)
    yy, xx = np.ogrid[:224, :224]
    dist = np.sqrt((xx - 111.5)**2 + (yy - 111.5)**2)
    ca = np.clip((109.0 - dist) / 2.0, 0.0, 1.0)
    im[:, :, 3] = (np.minimum(im[:, :, 3].astype(np.float32) / 255.0, ca) * 255.0).astype(np.uint8)
    return im

def render_balanced_1tl_obverse_crops():
    """Add 900 balanced 1TL standard obverse (Atatürk) & pale-glare 1TL crops into cls_ds/train/coin_100
    so Stage-2 NEVER confuses washed-out 1 TL Atatürk obverse with 5 TL!"""
    print("=== Step 1: Balancing 1 TL Obverse (Atatürk) vs Circulation 5 TL Crops ===", flush=True)
    p_obv = RAW / "wikimedia_templates" / "coin_100" / "1TL_obverse.png"
    p_rev = RAW / "wikimedia_templates" / "coin_100" / "1TL_reverse.png"
    p_mp = RAW / "github" / "mesutpeker_para"
    mp_1tl = list(p_mp.rglob("1_tl_coin_new.png"))
    tpls = [make_circ_rgba(imread_u(p_obv, cv2.IMREAD_UNCHANGED))] * 3
    if p_rev.exists():
        tpls.append(make_circ_rgba(imread_u(p_rev, cv2.IMREAD_UNCHANGED)))
    if mp_1tl:
        tpls.append(make_circ_rgba(imread_u(mp_1tl[0], cv2.IMREAD_UNCHANGED)))
    tpls = [t for t in tpls if t is not None]

    # Sample wood/desk/room backgrounds
    bg_paths = list((SCRATCH / "bv30_v2" / "images" / "train").glob("*.jpg"))[:150]
    bgs = [cv2.resize(imread_u(p), (224, 224)) for p in bg_paths[:80]]
    bgs = [b for b in bgs if b is not None]
    yy, xx = np.mgrid[0:224, 0:224].astype(np.float32) / 224.0

    added = 0
    for i in range(900):
        tpl = random.choice(tpls).copy()
        bgr = tpl[:, :, :3].astype(np.float32)
        # Heavy LED washout / pale 2023 brass / normal variety
        mode = random.choice(["overexposed", "pale", "normal", "sheen"])
        if mode == "overexposed":
            hsv = cv2.cvtColor(tpl[:, :, :3], cv2.COLOR_BGR2HSV).astype(np.float32)
            hsv[:, :, 1] *= random.uniform(0.18, 0.58)
            bgr = cv2.cvtColor(hsv.astype(np.uint8), cv2.COLOR_HSV2BGR).astype(np.float32)
            bgr = bgr * random.uniform(0.35, 0.72) + random.uniform(70, 145)
        elif mode == "pale":
            hsv = cv2.cvtColor(tpl[:, :, :3], cv2.COLOR_BGR2HSV).astype(np.float32)
            hsv[:, :, 1] *= random.uniform(0.28, 0.65)
            hsv[:, :, 2] = np.clip(hsv[:, :, 2] * random.uniform(1.15, 1.40) + 18, 0, 255)
            bgr = cv2.cvtColor(hsv.astype(np.uint8), cv2.COLOR_HSV2BGR).astype(np.uint8).astype(np.float32)
        elif mode == "sheen":
            ang = random.uniform(0, 6.28)
            proj = (xx - 0.5) * math.cos(ang) + (yy - 0.5) * math.sin(ang)
            bgr = bgr * (1.0 + proj[:, :, None] * random.uniform(0.4, 0.9)) + random.uniform(15, 50)
        tpl[:, :, :3] = np.clip(bgr, 0, 255).astype(np.uint8)

        # Rotate 0..360
        M = cv2.getRotationMatrix2D((112, 112), random.uniform(0, 360), random.uniform(0.82, 0.94))
        rot = cv2.warpAffine(tpl, M, (224, 224), borderMode=cv2.BORDER_CONSTANT, borderValue=(0, 0, 0, 0))
        if random.random() < 0.5:
            # Wood-like background tone
            b = random.uniform(95, 155)
            bg = np.full((224, 224, 3), (b, b + 18, b + 32), dtype=np.float32)
            grain = 14.0 * np.sin(xx * random.uniform(35, 80) * math.pi)
            bg = np.clip(bg + grain[:, :, None], 0, 255).astype(np.uint8)
        else:
            bg = random.choice(bgs).copy()
        a = rot[:, :, 3:4].astype(np.float32) / 255.0
        comp = np.clip(rot[:, :, :3].astype(np.float32) * a + bg.astype(np.float32) * (1.0 - a), 0, 255).astype(np.uint8)
        if random.random() < 0.25:
            comp = cv2.GaussianBlur(comp, (3, 3), random.uniform(0.5, 1.3))
        imwrite_jpg(CLS_DS / "train" / "coin_100" / f"r2_1tl_obv_{i:04d}.jpg", comp, quality=random.randint(76, 92))
        added += 1
    print(f"  Added {added} balanced 1 TL obverse/glare crops to cls_ds/train/coin_100", flush=True)

def mine_hard_negatives(det_pt: Path):
    """Run Round-1 YOLO11s on 986 UNSEEN random internet photos + 123 real Wikimedia video frames.
    Harvest EVERY false-positive image into YOLO train (empty label) AND every FP box into Stage-2 NOT_MONEY!"""
    print("\n=== Step 2: Random Internet Photo & Real Video Hard-Negative Self-Mining ===", flush=True)
    det_model = YOLO(str(det_pt))
    mine_imgs = sorted((SCRATCH / "bv30_v2" / "random_internet_mine").glob("*.jpg"))
    mine_vids = sorted((RAW / "real_video_frames").glob("*.jpg"))
    all_mine = mine_imgs + mine_vids
    print(f"  Scanning {len(mine_imgs)} random internet photos + {len(mine_vids)} real video frames ...", flush=True)

    fp_img_count = 0
    fp_crop_count = 0
    for idx, p in enumerate(all_mine):
        im = imread_u(p)
        if im is None:
            continue
        res = det_model.predict(im, imgsz=640, conf=0.20, iou=0.48, agnostic_nms=True, verbose=False)[0]
        if res.boxes is not None and len(res.boxes) > 0:
            fp_img_count += 1
            # Resize to 640 and add 2 copies with EMPTY label to Stage-1 train!
            im640 = cv2.resize(im, (640, 640), interpolation=cv2.INTER_AREA)
            for rep in range(2):
                stem = f"mined_hn_{idx:04d}_r{rep}"
                imwrite_jpg(YOLO_DS / "images" / "train" / f"{stem}.jpg", im640 if rep == 0 else cv2.flip(im640, 1))
                (YOLO_DS / "labels" / "train" / f"{stem}.txt").write_text("", encoding="utf-8")
            # Crop EVERY FP box and add 3 augmented copies into Stage-2 NOT_MONEY!
            for bi, b in enumerate(res.boxes):
                xyxy = b.xyxy[0].cpu().numpy().tolist()
                crop = crop_letterbox_224(im, xyxy, pad_ratio=0.10)
                if crop is None:
                    continue
                for r in range(3):
                    c = crop if r == 0 else cv2.rotate(crop, [cv2.ROTATE_90_CLOCKWISE, cv2.ROTATE_180][r - 1])
                    imwrite_jpg(CLS_DS / "train" / "NOT_MONEY" / f"mined_fp_{idx:04d}_{bi}_{r}.jpg", c)
                    fp_crop_count += 1
    print(f"  MINED {fp_img_count}/{len(all_mine)} false-positive scenes -> added {fp_img_count*2} Stage-1 hard-neg scenes & {fp_crop_count} Stage-2 NOT_MONEY crops!", flush=True)
    del det_model
    torch.cuda.empty_cache()

def finetune_stage2_r2():
    """Round-2 Fine-tune winning Stage-2 MobileNetV3-Large on mined NOT_MONEY + balanced 1TL obverse crops!"""
    print("\n=== Step 3: Stage-2 MobileNetV3-Large Round-2 Hard-Negative Fine-Tune (5 epochs) ===", flush=True)
    device = torch.device("cuda" if torch.cuda.is_available() else "cpu")
    r1_ckpt = torch.load(S2_DIR / "mobilenetv3_large_best.pt", map_location=device, weights_only=False)
    model = NormalizedBackbone(r1_ckpt["arch"], num_classes=13, drop_rate=0.2).to(device)
    model.load_state_dict(r1_ckpt["state_dict"])

    train_tf = transforms.Compose([
        transforms.Resize((224, 224)),
        transforms.RandomApply([transforms.ColorJitter(brightness=0.35, contrast=0.35, saturation=0.30, hue=0.04)], p=0.75),
        transforms.RandomHorizontalFlip(p=0.3),
        transforms.RandomVerticalFlip(p=0.3),
        transforms.RandomRotation(degrees=180, fill=(114, 114, 114)),
        transforms.RandomApply([transforms.GaussianBlur(kernel_size=3, sigma=(0.3, 1.5))], p=0.25),
        transforms.ToTensor(),
        transforms.RandomErasing(p=0.15, scale=(0.02, 0.12), value=0.5),
    ])
    val_tf = transforms.Compose([transforms.Resize((224, 224)), transforms.ToTensor()])
    train_ds = FixedOrderImageFolder(str(CLS_DS / "train"), transform=train_tf)
    val_ds = FixedOrderImageFolder(str(CLS_DS / "val"), transform=val_tf)

    targets = np.array(train_ds.targets)
    cls_counts = np.bincount(targets, minlength=13).astype(np.float64)
    cls_weights = 1.0 / np.maximum(1.0, cls_counts)
    cls_weights[12] *= 2.2  # Extra focus on mined NOT_MONEY hard negatives!
    cls_weights[4] *= 1.3   # Extra focus on 1 TL obverse/reverse!
    sampler = WeightedRandomSampler(weights=torch.from_numpy(cls_weights[targets]).double(), num_samples=len(train_ds), replacement=True)

    train_loader = DataLoader(train_ds, batch_size=48, sampler=sampler, num_workers=2, pin_memory=True, drop_last=True)
    val_loader = DataLoader(val_ds, batch_size=48, shuffle=False, num_workers=2, pin_memory=True)

    criterion = nn.CrossEntropyLoss(label_smoothing=0.05)
    optimizer = torch.optim.AdamW(model.parameters(), lr=1.2e-4, weight_decay=1e-2)
    scheduler = torch.optim.lr_scheduler.CosineAnnealingLR(optimizer, T_max=5, eta_min=1e-5)
    scaler = torch.amp.GradScaler("cuda")

    best_score = -1.0
    r2_path = S2_DIR / "mobilenetv3_large_r2_best.pt"
    t0 = time.time()
    for ep in range(1, 6):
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
            tr_ok += int((logits.argmax(1) == labels).sum().item())
            tr_tot += imgs.size(0)
        scheduler.step()

        model.eval()
        v_ok, v_tot, nm_ok, nm_tot, c_ok, c_tot = 0, 0, 0, 0, 0, 0
        with torch.no_grad():
            for imgs, labels in val_loader:
                imgs, labels = imgs.to(device, non_blocking=True), labels.to(device, non_blocking=True)
                preds = model(imgs).argmax(1)
                v_ok += int((preds == labels).sum().item()); v_tot += labels.size(0)
                m_nm = labels == 12; nm_ok += int((preds[m_nm] == 12).sum().item()); nm_tot += int(m_nm.sum().item())
                m_c = labels < 6; c_ok += int((preds[m_c] == labels[m_c]).sum().item()); c_tot += int(m_c.sum().item())
        va, nma, ca = v_ok / v_tot, nm_ok / nm_tot, c_ok / c_tot
        sc = 0.45 * va + 0.30 * ca + 0.25 * nma
        print(f"  S2-R2 Ep {ep}/5 ({time.time()-t0:5.1f}s) | tr={tr_ok/tr_tot*100:.2f}% | val={va*100:.2f}% (coins={ca*100:.2f}%, NOT_MONEY={nma*100:.2f}%)", flush=True)
        if sc > best_score:
            best_score = sc
            torch.save({"arch": r1_ckpt["arch"], "classes": CLASSES_13, "state_dict": model.state_dict()}, r2_path)

    del model
    torch.cuda.empty_cache()
    return r2_path

def finetune_stage1_r2(r1_pt: Path):
    """Round-2 Hard-Negative Fine-Tune of winning Stage-1 YOLO11s (6 epochs, low LR, no mosaic)."""
    print("\n=== Step 4: Stage-1 YOLO11s Round-2 Hard-Negative Fine-Tune (6 epochs) ===", flush=True)
    model = YOLO(str(r1_pt))
    model.train(
        data=str(YOLO_DS / "data.yaml"),
        epochs=6,
        imgsz=640,
        batch=8,
        device=0,
        workers=4,
        amp=True,
        project=str(S1_DIR),
        name="yolo11s_currency_r2",
        exist_ok=True,
        optimizer="AdamW",
        lr0=0.00035,
        lrf=0.1,
        cos_lr=True,
        warmup_epochs=1.0,
        mosaic=0.0,
        mixup=0.0,
        degrees=10.0,
        fliplr=0.5,
        flipud=0.5,
        hsv_s=0.40,
        hsv_v=0.40,
        erasing=0.12,
        plots=False,
        verbose=True,
    )
    r2_pt = S1_DIR / "yolo11s_currency_r2" / "weights" / "best.pt"
    val_res = YOLO(str(r2_pt)).val(data=str(YOLO_DS / "data.yaml"), imgsz=640, batch=8, device=0, workers=2, plots=False, verbose=False)
    print(f">>> Stage-1 YOLO11s R2 DONE | mAP50={val_res.box.map50*100:.2f}% | mAP50-95={val_res.box.map*100:.2f}% | P={val_res.box.mp*100:.2f}% | R={val_res.box.mr*100:.2f}%", flush=True)
    del model
    torch.cuda.empty_cache()
    return r2_pt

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

def export_and_verify_tflite(s1_pt: Path, s2_pt: Path):
    """Export BOTH Stage-1 YOLO11s (640 FP16) AND Stage-2 MobileNetV3-Large (224 FP16) to Android LiteRT (.tflite)
    and run FINAL END-TO-END VERIFICATION USING THE EXACT TFLITE MODELS ON SS1..SS4, 107 random photos, & 180 real banknotes!"""
    print("\n=== Step 5: Exporting Stage-1 (YOLO11s) & Stage-2 (MobileNetV3-Large) to FP16 TFLite ===", flush=True)

    # 5a. Export Stage-1 YOLO11s to TFLite FP16
    s1_model = YOLO(str(s1_pt))
    s1_exported = Path(s1_model.export(format="tflite", imgsz=640, half=True))
    s1_tflite = EXPORT_DIR / "tr_currency_yolo11s_640.tflite"
    shutil.copy2(s1_exported, s1_tflite)
    print(f"  Stage-1 TFLite OK: {s1_tflite.name} ({s1_tflite.stat().st_size/1e6:.2f} MB)", flush=True)

    # 5b. Export Stage-2 MobileNetV3-Large (PyTorch -> ONNX -> onnx2tf -> FP16 TFLite NHWC [1,224,224,3]!)
    ckpt = torch.load(s2_pt, map_location="cpu", weights_only=False)
    ver_cpu = NormalizedBackbone(ckpt["arch"], num_classes=13, drop_rate=0.0).eval()
    ver_cpu.load_state_dict(ckpt["state_dict"])
    onnx_path = EXPORT_DIR / "tr_currency_verifier_224.onnx"
    dummy = torch.randn(1, 3, 224, 224)
    torch.onnx.export(
        ver_cpu, dummy, str(onnx_path),
        input_names=["images"], output_names=["logits"],
        opset_version=17, dynamo=False,
    )
    import onnx2tf
    tf_out = EXPORT_DIR / "tf_verifier_saved"
    if tf_out.exists():
        shutil.rmtree(tf_out)
    onnx2tf.convert(
        input_onnx_file_path=str(onnx_path),
        output_folder_path=str(tf_out),
        non_verbose=True,
        copy_onnx_input_output_names_to_tflite=True,
    )
    fp16_cands = list(tf_out.glob("*float16.tflite"))
    fp32_cands = list(tf_out.glob("*float32.tflite"))
    chosen_tf = fp16_cands[0] if fp16_cands else fp32_cands[0]
    s2_tflite = EXPORT_DIR / "tr_currency_verifier_224.tflite"
    shutil.copy2(chosen_tf, s2_tflite)
    print(f"  Stage-2 TFLite OK: {s2_tflite.name} ({s2_tflite.stat().st_size/1e6:.2f} MB)", flush=True)

    # 5c. EXACT TFLITE END-TO-END VERIFICATION (mirrors Android NativeYoloEngine + NativeCurrencyVerifier 1:1!)
    print("\n=== Step 6: EXACT ANDROID TFLITE END-TO-END VERIFICATION ===", flush=True)
    import tensorflow as tf
    interp_s1 = tf.lite.Interpreter(model_path=str(s1_tflite), num_threads=4)
    interp_s1.allocate_tensors()
    s1_in, s1_out = interp_s1.get_input_details()[0], interp_s1.get_output_details()[0]
    print(f"  S1 TFLite IO: in={s1_in['shape']} {s1_in['dtype']} -> out={s1_out['shape']} {s1_out['dtype']}", flush=True)

    interp_s2 = tf.lite.Interpreter(model_path=str(s2_tflite), num_threads=4)
    interp_s2.allocate_tensors()
    s2_in, s2_out = interp_s2.get_input_details()[0], interp_s2.get_output_details()[0]
    print(f"  S2 TFLite IO: in={s2_in['shape']} {s2_in['dtype']} -> out={s2_out['shape']} {s2_out['dtype']}", flush=True)

    def infer_s2_probs(crop_bgr):
        rgb = cv2.cvtColor(crop_bgr, cv2.COLOR_BGR2RGB).astype(np.float32) / 255.0
        if s2_in["shape"][1] == 3:
            inp = np.transpose(rgb, (2, 0, 1))[None, ...]
        else:
            inp = rgb[None, ...]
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
            raw = raw.T  # (8400, 16)
        scores = raw[:, 4:]
        cids = np.argmax(scores, axis=1)
        confs = scores[np.arange(len(scores)), cids]
        keep = confs >= conf_thr
        if not np.any(keep):
            return []
        boxes_xywh = raw[keep, :4].copy()
        if boxes_xywh[:, 2].max() <= 2.0:
            boxes_xywh *= 640.0
        cids, confs = cids[keep], confs[keep]
        x0 = (boxes_xywh[:, 0] - boxes_xywh[:, 2] * 0.5 - px) / sc
        y0 = (boxes_xywh[:, 1] - boxes_xywh[:, 3] * 0.5 - py) / sc
        x1 = (boxes_xywh[:, 0] + boxes_xywh[:, 2] * 0.5 - px) / sc
        y1 = (boxes_xywh[:, 1] + boxes_xywh[:, 3] * 0.5 - py) / sc
        x0, y0 = np.clip(x0, 0, W), np.clip(y0, 0, H)
        x1, y1 = np.clip(x1, 0, W), np.clip(y1, 0, H)

        # Class-agnostic NMS (IoU 0.48)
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
            iou = inter / (a_i + a_r - inter + 1e-6)
            order = rest[iou <= 0.48]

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

            # Guard 3: Stage-3 CIE-Lab-correlated Bimetallic Ring Physics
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
        return final

    # Test on ALL 4 USER REAL UNSEEN SCREENSHOTS (TFLITE!)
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
        dets = infer_hybrid_tflite(cam)
        print(f"    {title}\n      TFLITE 3-STAGE: {dets}", flush=True)

    # Test on 107 UNSEEN random internet photos (TFLITE!)
    holdout = sorted((SCRATCH / "bv30_v2" / "random_internet_holdout").glob("*.jpg"))
    fp_cnt = 0
    for p in holdout:
        im = imread_u(p)
        if im is not None and len(infer_hybrid_tflite(im)) > 0:
            fp_cnt += 1
    print(f"\n  >>> TFLITE UNSEEN RANDOM INTERNET NON-MONEY (107 photos): FP = {fp_cnt}/{len(holdout)} ({fp_cnt/len(holdout)*100:.2f}%)", flush=True)

    # Test on 180 UNSEEN real hand-held banknotes (ozgurshn/test, TFLITE!)
    oz_root = list((RAW / "github" / "ozgurshn_TurkishBanknoteDataset").glob("TurkishBanknoteDataset*"))[0]
    oz_ok, oz_tot = 0, 0
    for denom in ("5", "10", "20", "50", "100", "200"):
        gt = f"banknote_{denom}"
        for p in sorted((oz_root / "test" / denom).glob("*.jpg")):
            im = imread_u(p)
            if im is None:
                continue
            oz_tot += 1
            dets = infer_hybrid_tflite(im, conf_thr=0.22)
            if any(d["label"] == gt for d in dets):
                oz_ok += 1
    print(f"  >>> TFLITE UNSEEN REAL HAND-HELD BANKNOTES (ozgurshn/test): {oz_ok}/{oz_tot} ({oz_ok/max(1,oz_tot)*100:.2f}%)", flush=True)

def main():
    r1_det = S1_DIR / "yolo11s_currency_r1" / "weights" / "best.pt"
    render_balanced_1tl_obverse_crops()
    mine_hard_negatives(r1_det)
    s2_r2_pt = finetune_stage2_r2()
    s1_r2_pt = finetune_stage1_r2(r1_det)
    export_and_verify_tflite(s1_r2_pt, s2_r2_pt)

if __name__ == "__main__":
    main()
