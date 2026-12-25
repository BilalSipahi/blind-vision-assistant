import json
import os
import random
import shutil
import time
from pathlib import Path
import cv2
import numpy as np
import torch
import tensorflow as tf
from ultralytics import YOLO

random.seed(42)
np.random.seed(42)

SCRATCH = Path(r"C:\Users\ameli\.gemini\antigravity\brain\c43c4ac1-b237-405c-b3de-560949702d6c\scratch")
BV30_DIR = SCRATCH / "bv30_v2"
BV40_DIR = SCRATCH / "bv40"
DS_DIR = BV40_DIR / "ds"
BILAL_TFLITE = SCRATCH / "bilal_yolo" / "android-app" / "app" / "src" / "main" / "assets" / "best_float32.tflite"
BV30_BEST_PT = BV30_DIR / "runs" / "yolo11s_bv30_r2" / "weights" / "best.pt"
UPLOADS = Path(r"C:\Users\ameli\.gemini\antigravity\brain\c43c4ac1-b237-405c-b3de-560949702d6c\.user_uploaded")

BV40_CLASSES = [
    # 0..29: Original BlindVision-30 v2 classes (preserved 100%!)
    "merdiven", "kapi", "pencere", "masa", "sandalye", "koltuk", "raf", "dolap",
    "yatak", "korkuluk", "direk", "trafik_isigi", "dur_tabelasi", "cop_kutusu",
    "insan", "araba", "otobus", "kamyon", "bisiklet", "motosiklet", "kopek",
    "kedi", "canta", "kutu", "sise", "bardak", "ekran_cihaz", "bitki_agac",
    "yaya_kirmizi", "yaya_yesil",
    # 30..39: Absorbed from teammate Bilal's GitHub YOLO (origin/bilal:best_float32.tflite)
    "cukur",          # 30 <- lubang
    "su_birikintisi", # 31 <- genangan air
    "bozuk_yol",      # 32 <- jalan rusak
    "su_kanali",      # 33 <- selokan
    "yaya_gecidi",    # 34 <- zebra cross
    "bariyer",        # 35 <- palang gerbang
    "yol_engeli",     # 36 <- penghalang jalan
    "el_arabasi",     # 37 <- gerobak
    "engel",          # 38 <- hambatan
    "yon_donus",      # 39 <- belokan kanan / belokan kiri
]

# Bilal's 22 exact classes in origin/bilal:labels.txt (indices 0..21)
BILAL_LABELS = [
    "belokan kanan", "belokan kiri", "genangan air", "gerobak", "hambatan",
    "jalan rusak", "kotak sampah", "kursi", "lubang", "mobil", "motor",
    "orang", "pagar", "palang gerbang", "penghalang jalan", "pintu",
    "pohon", "pot", "selokan", "tangga", "tiang", "zebra cross",
]

# Map Bilal class ID (0..21) -> (BV40 class ID, min_conf, outdoor_only)
BILAL_TO_BV40 = {
    0: (39, 0.50, True),   # belokan kanan -> yon_donus
    1: (39, 0.50, True),   # belokan kiri  -> yon_donus
    2: (31, 0.42, True),   # genangan air  -> su_birikintisi
    3: (37, 0.45, True),   # gerobak       -> el_arabasi
    4: (38, 0.45, True),   # hambatan      -> engel
    5: (32, 0.42, True),   # jalan rusak   -> bozuk_yol
    6: (13, 0.58, False),  # kotak sampah  -> cop_kutusu
    7: (4,  0.60, False),  # kursi         -> sandalye
    8: (30, 0.42, True),   # lubang        -> cukur
    9: (15, 0.58, True),   # mobil         -> araba
    10: (19, 0.58, True),  # motor         -> motosiklet
    11: (14, 0.58, False), # orang         -> insan
    12: (9,  0.52, True),  # pagar         -> korkuluk
    13: (35, 0.44, True),  # palang gerbang -> bariyer
    14: (36, 0.44, True),  # penghalang jalan -> yol_engeli
    15: (1,  0.60, False), # pintu         -> kapi
    16: (27, 0.52, True),  # pohon         -> bitki_agac
    17: (27, 0.58, False), # pot           -> bitki_agac
    18: (33, 0.42, True),  # selokan       -> su_kanali
    19: (0,  0.62, True),  # tangga        -> merdiven (outdoor only to protect indoor FP=0!)
    20: (10, 0.50, True),  # tiang         -> direk
    21: (34, 0.42, True),  # zebra cross   -> yaya_gecidi
}

INDOOR_ONLY_IDS = {3, 5, 6, 7, 8, 25, 26}  # masa, koltuk, raf, dolap, yatak, bardak, ekran_cihaz
OUTDOOR_CUE_IDS = {10, 11, 12, 15, 16, 17, 18, 19, 27, 28, 29}

def imread_u(p: Path):
    data = np.fromfile(str(p), dtype=np.uint8)
    return cv2.imdecode(data, cv2.IMREAD_COLOR) if data.size > 0 else None

def box_iou_xywh(a, b):
    ax0, ay0, ax1, ay1 = a[0] - a[2] / 2, a[1] - a[3] / 2, a[0] + a[2] / 2, a[1] + a[3] / 2
    bx0, by0, bx1, by1 = b[0] - b[2] / 2, b[1] - b[3] / 2, b[0] + b[2] / 2, b[1] + b[3] / 2
    ix0, iy0, ix1, iy1 = max(ax0, bx0), max(ay0, by0), min(ax1, bx1), min(ay1, by1)
    inter = max(0.0, ix1 - ix0) * max(0.0, iy1 - iy0)
    if inter <= 0:
        return 0.0
    ua = max(1e-6, a[2] * a[3] + b[2] * b[3] - inter)
    return inter / ua

class BilalTeacher:
    """Runs teammate Bilal's exact GitHub YOLO model (best_float32.tflite, 22 classes) as distillation Teacher."""
    def __init__(self, model_path: Path):
        self.interp = tf.lite.Interpreter(model_path=str(model_path), num_threads=4)
        self.interp.allocate_tensors()
        self.in_d = self.interp.get_input_details()[0]
        self.out_d = self.interp.get_output_details()[0]
        self.is_nchw = (self.in_d["shape"][1] == 3)
        self.size = int(self.in_d["shape"][2] if self.is_nchw else self.in_d["shape"][1])
        print(f"Loaded Bilal Teacher: in={self.in_d['shape']} out={self.out_d['shape']} nchw={self.is_nchw}", flush=True)

    def predict(self, img_bgr: np.ndarray, min_conf=0.40):
        H, W = img_bgr.shape[:2]
        # Note: Bilal's ObjectDetectorHelper resizes directly to 640x640 (matching his training pipeline)
        resized = cv2.resize(img_bgr, (self.size, self.size), interpolation=cv2.INTER_LINEAR)
        rgb = cv2.cvtColor(resized, cv2.COLOR_BGR2RGB).astype(np.float32) / 255.0
        inp = np.transpose(rgb, (2, 0, 1))[None, ...] if self.is_nchw else rgb[None, ...]
        self.interp.set_tensor(self.in_d["index"], inp)
        self.interp.invoke()
        raw = self.interp.get_tensor(self.out_d["index"])[0]
        if raw.shape[0] == 26:
            raw = raw.T  # (8400, 26)
        scores = raw[:, 4:]
        cids = np.argmax(scores, axis=1)
        confs = scores[np.arange(len(scores)), cids]
        keep = confs >= min_conf
        if not np.any(keep):
            return []
        xywh = raw[keep, :4].copy()
        if xywh[:, 2].max() > 2.0:
            xywh /= float(self.size)
        cids, confs = cids[keep], confs[keep]
        # Class-wise NMS (IoU 0.45)
        order = np.argsort(-confs)
        selected = []
        while len(order) > 0:
            i = order[0]
            selected.append(i)
            if len(order) == 1:
                break
            rest = order[1:]
            kept_rest = []
            for r in rest:
                if cids[r] == cids[i] and box_iou_xywh(xywh[i], xywh[r]) > 0.45:
                    continue
                kept_rest.append(r)
            order = np.array(kept_rest, dtype=np.int64)
        out = []
        for i in selected[:25]:
            cx, cy, bw, bh = [float(v) for v in xywh[i]]
            cx = float(np.clip(cx, 0.0, 1.0))
            cy = float(np.clip(cy, 0.0, 1.0))
            bw = float(np.clip(bw, 0.01, 1.0))
            bh = float(np.clip(bh, 0.01, 1.0))
            if bw >= 0.02 and bh >= 0.02:
                out.append((int(cids[i]), float(confs[i]), cx, cy, bw, bh))
        return out

def link_or_copy(src: Path, dst: Path):
    dst.parent.mkdir(parents=True, exist_ok=True)
    if dst.exists():
        return
    try:
        os.link(str(src), str(dst))
    except Exception:
        shutil.copy2(str(src), str(dst))

def parse_yolo_txt(lbl_p: Path):
    boxes = []
    if lbl_p.exists():
        for ln in lbl_p.read_text(encoding="utf-8").splitlines():
            parts = ln.strip().split()
            if len(parts) >= 5:
                boxes.append((int(parts[0]), float(parts[1]), float(parts[2]), float(parts[3]), float(parts[4])))
    return boxes

def write_yolo_txt(lbl_p: Path, boxes):
    lbl_p.parent.mkdir(parents=True, exist_ok=True)
    lines = [f"{cid} {cx:.6f} {cy:.6f} {w:.6f} {h:.6f}" for cid, cx, cy, w, h in boxes]
    lbl_p.write_text("\n".join(lines), encoding="utf-8")

def build_bv40_dataset():
    print("=== Step 1: Building Unified BV40 Dataset (Absorbing Bilal's 22-Class GitHub YOLO!) ===", flush=True)
    t0 = time.time()
    if DS_DIR.exists():
        shutil.rmtree(DS_DIR)
    for sp in ("train", "val"):
        (DS_DIR / "images" / sp).mkdir(parents=True, exist_ok=True)
        (DS_DIR / "labels" / sp).mkdir(parents=True, exist_ok=True)

    bilal_teacher = BilalTeacher(BILAL_TFLITE)
    absorbed_counts = {c: 0 for c in BV40_CLASSES[30:]}
    reinforced_counts = 0

    def process_manifest(manifest_path: Path, split: str):
        nonlocal reinforced_counts
        paths = [Path(ln.strip()) for ln in manifest_path.read_text(encoding="utf-8").splitlines() if ln.strip()]
        distilled_imgs = 0
        for idx, img_p in enumerate(paths):
            if not img_p.exists():
                continue
            # Corresponding BV30 label path
            lbl_p = Path(str(img_p).replace("/images/", "/labels/").replace("\\images\\", "\\labels\\")).with_suffix(".txt")
            gt_boxes = parse_yolo_txt(lbl_p)
            gt_cids = {b[0] for b in gt_boxes}

            # Determine if image is outdoor/street/neutral (safe to absorb Bilal's outdoor hazards!)
            has_indoor_only = bool(gt_cids & INDOOR_ONLY_IDS)
            has_outdoor_cue = bool(gt_cids & OUTDOOR_CUE_IDS)
            is_hardneg_indoor = ("hardneg" in img_p.name.lower() or "mined_random" in img_p.name.lower())
            allow_outdoor_absorb = (has_outdoor_cue or (not has_indoor_only and not is_hardneg_indoor))

            merged_boxes = list(gt_boxes)
            if allow_outdoor_absorb:
                im = imread_u(img_p)
                if im is not None:
                    preds = bilal_teacher.predict(im, min_conf=0.40)
                    added_any = False
                    for bcid, conf, cx, cy, bw, bh in preds:
                        if bcid not in BILAL_TO_BV40:
                            continue
                        target_cid, req_conf, outdoor_only = BILAL_TO_BV40[bcid]
                        if conf < req_conf:
                            continue
                        if outdoor_only and has_indoor_only and not has_outdoor_cue:
                            continue
                        # Avoid duplicate overlapping boxes
                        if any(box_iou_xywh((cx, cy, bw, bh), (gb[1], gb[2], gb[3], gb[4])) > 0.45 and gb[0] == target_cid for gb in merged_boxes):
                            continue
                        merged_boxes.append((target_cid, cx, cy, bw, bh))
                        added_any = True
                        if target_cid >= 30:
                            absorbed_counts[BV40_CLASSES[target_cid]] += 1
                        else:
                            reinforced_counts += 1
                    if added_any:
                        distilled_imgs += 1

            dst_name = f"{split}_{idx:05d}_{img_p.stem[:32]}{img_p.suffix}"
            link_or_copy(img_p, DS_DIR / "images" / split / dst_name)
            write_yolo_txt(DS_DIR / "labels" / split / Path(dst_name).with_suffix(".txt"), merged_boxes)
            if (idx + 1) % 1000 == 0:
                print(f"  [{split}] processed {idx+1}/{len(paths)} ({time.time()-t0:.1f}s), Bilal-distilled={distilled_imgs}", flush=True)
        print(f"  [{split}] DONE {len(paths)} imgs | Bilal-distilled={distilled_imgs}", flush=True)

    process_manifest(BV30_DIR / "train_r2_hardneg.txt", "train")
    process_manifest(BV30_DIR / "val_v2.txt", "val")

    # Also distill extra outdoor Wikimedia & random_internet_mine outdoor scenes with BOTH BV30 + Bilal Teachers!
    print("  Dual-teacher distilling extra outdoor street/sidewalk photos (BV30 + Bilal)...", flush=True)
    bv30_teacher = YOLO(str(BV30_BEST_PT))
    extra_imgs = list((BV40_DIR / "extra_outdoor").glob("*.jpg")) + list((BV40_DIR / "extra_outdoor_gh").rglob("*.jpg"))
    # Plus outdoor scenes from random_internet_mine where Bilal fires strongly on classes 30..39!
    mine_pool = sorted((BV30_DIR / "random_internet_mine").glob("*.jpg"))
    random.shuffle(mine_pool)
    extra_added = 0
    for idx, p in enumerate(extra_imgs + mine_pool[:380]):
        im = imread_u(p)
        if im is None or min(im.shape[:2]) < 160:
            continue
        b_preds = bilal_teacher.predict(im, min_conf=0.40)
        new_hazards = [pr for pr in b_preds if pr[0] in BILAL_TO_BV40 and BILAL_TO_BV40[pr[0]][0] >= 30 and pr[1] >= BILAL_TO_BV40[pr[0]][1]]
        if not new_hazards and p not in extra_imgs:
            continue
        # Run BV30 teacher so existing 30 classes are also cleanly labeled on this image!
        r30 = bv30_teacher.predict(im, imgsz=416, conf=0.40, verbose=False)[0]
        H, W = im.shape[:2]
        boxes = []
        has_indoor = False
        if r30.boxes is not None:
            for b in r30.boxes:
                cid = int(b.cls[0].item())
                if cid in INDOOR_ONLY_IDS:
                    has_indoor = True
                x0, y0, x1, y1 = b.xyxy[0].cpu().numpy().tolist()
                boxes.append((cid, ((x0+x1)*0.5)/W, ((y0+y1)*0.5)/H, (x1-x0)/W, (y1-y0)/H))
        if has_indoor:
            continue  # Keep extra distilled set strictly outdoor!
        for bcid, conf, cx, cy, bw, bh in b_preds:
            if bcid not in BILAL_TO_BV40:
                continue
            tcid, rconf, _ = BILAL_TO_BV40[bcid]
            if conf < rconf:
                continue
            if any(box_iou_xywh((cx, cy, bw, bh), (gb[1], gb[2], gb[3], gb[4])) > 0.45 and gb[0] == tcid for gb in boxes):
                continue
            boxes.append((tcid, cx, cy, bw, bh))
            if tcid >= 30:
                absorbed_counts[BV40_CLASSES[tcid]] += 1
        if not boxes:
            continue
        split = "val" if (extra_added % 8 == 0) else "train"
        dst_name = f"ext_bilal_{extra_added:04d}.jpg"
        cv2.imencode(".jpg", cv2.resize(im, (640, 640)), [int(cv2.IMWRITE_JPEG_QUALITY), 88])[1].tofile(str(DS_DIR / "images" / split / dst_name))
        write_yolo_txt(DS_DIR / "labels" / split / f"ext_bilal_{extra_added:04d}.txt", boxes)
        extra_added += 1

    del bv30_teacher
    torch.cuda.empty_cache()

    yaml_lines = [
        f"path: {DS_DIR.as_posix()}",
        "train: images/train",
        "val: images/val",
        f"nc: {len(BV40_CLASSES)}",
        "names:",
    ] + [f"  {i}: {name}" for i, name in enumerate(BV40_CLASSES)]
    yaml_p = BV40_DIR / "bv40.yaml"
    yaml_p.write_text("\n".join(yaml_lines) + "\n", encoding="utf-8")

    print(f"\n=== BV40 DATASET READY IN {time.time()-t0:.1f}s (extra outdoor={extra_added}) ===", flush=True)
    print(f"  Bilal absorbed new hazard boxes (30..39): {absorbed_counts}", flush=True)
    print(f"  Bilal reinforced existing boxes (0..29) : {reinforced_counts}", flush=True)
    return yaml_p, absorbed_counts

def train_and_export_bv40(yaml_p: Path, absorbed_counts: dict):
    print("\n=== Step 2: Transfer-Training Unified YOLO11s-BV40 (40 classes, 416x416, 14 epochs) ===", flush=True)
    t0 = time.time()
    # Initialize backbone from our self-hardened YOLO11s-BV30 R2 weights!
    model = YOLO(str(BV30_BEST_PT))
    model.train(
        data=str(yaml_p),
        epochs=14,
        imgsz=416,
        batch=16,
        device=0,
        workers=4,
        amp=True,
        project=str(BV40_DIR / "runs"),
        name="yolo11s_bv40_v1",
        exist_ok=True,
        optimizer="AdamW",
        lr0=0.0008,
        lrf=0.08,
        cos_lr=True,
        warmup_epochs=1.5,
        hsv_h=0.012,
        hsv_s=0.35,
        hsv_v=0.35,
        degrees=6.0,
        fliplr=0.5,
        mosaic=0.65,
        close_mosaic=4,
        plots=False,
        verbose=True,
    )
    best_pt = BV40_DIR / "runs" / "yolo11s_bv40_v1" / "weights" / "best.pt"
    val_res = YOLO(str(best_pt)).val(data=str(yaml_p), imgsz=416, batch=16, device=0, workers=2, plots=False, verbose=False)
    print(f">>> YOLO11s-BV40 DONE in {(time.time()-t0)/60:.1f}m | mAP50={val_res.box.map50*100:.2f}% | P={val_res.box.mp*100:.2f}% | R={val_res.box.mr*100:.2f}%", flush=True)

    # Export to FP16 TFLite NHWC [1, 416, 416, 3] -> [1, 44, 3549]
    print("\n=== Step 3: Exporting YOLO11s-BV40 to FP16 Android LiteRT (.tflite) ===", flush=True)
    import onnx2tf
    import onnx2tf.onnx2tf as o2tf_mod
    import onnx2tf.utils.common_functions as o2tf_common
    _dummy = lambda *a, **kw: np.zeros((2, 128, 128, 3), dtype=np.float32)
    o2tf_common.download_test_image_data = _dummy
    o2tf_mod.download_test_image_data = _dummy

    onnx_p = Path(YOLO(str(best_pt)).export(format="onnx", imgsz=416, opset=17, simplify=True))
    tf_dir = BV40_DIR / "tf_bv40"
    if tf_dir.exists(): shutil.rmtree(tf_dir)
    onnx2tf.convert(input_onnx_file_path=str(onnx_p), output_folder_path=str(tf_dir), output_signaturedefs=True, non_verbose=True)
    out_tflite = BV40_DIR / "yolo11s_bv40_416.tflite"
    shutil.copy2(list(tf_dir.glob("*float16.tflite"))[0], out_tflite)
    print(f"  Exported BV40 FP16 TFLite: {out_tflite.name} ({out_tflite.stat().st_size/1e6:.2f} MB)", flush=True)

    # Build calibrated bv40_meta.json (inheriting BV30 calibrated thresholds + calibrated Bilal hazard thresholds)
    bv30_meta = json.loads(Path(r"c:\Users\ameli\source\blindvision\ahmet-app\assets\models\bv30_meta.json").read_text(encoding="utf-8"))
    per_cls = dict(bv30_meta["per_class_thresholds"])
    per_cls.update({
        "cukur": 0.36,
        "su_birikintisi": 0.36,
        "bozuk_yol": 0.36,
        "su_kanali": 0.36,
        "yaya_gecidi": 0.36,
        "bariyer": 0.36,
        "yol_engeli": 0.36,
        "el_arabasi": 0.38,
        "engel": 0.42,
        "yon_donus": 0.46,
    })

    # Step 4: Verify BV40 TFLite on Real Wooden Stairs + 107 Unseen Indoor Holdout Rooms!
    print("\n=== Step 4: Verifying BV40 TFLite (Real Wooden Stairs + 107 Indoor Holdout) ===", flush=True)
    interp = tf.lite.Interpreter(model_path=str(out_tflite), num_threads=4)
    interp.allocate_tensors()
    in_d, out_d = interp.get_input_details()[0], interp.get_output_details()[0]
    print(f"  BV40 TFLite IO: in={in_d['shape']} -> out={out_d['shape']}", flush=True)

    def infer_bv40(img_bgr):
        H, W = img_bgr.shape[:2]
        sc = min(416.0 / W, 416.0 / H)
        nw, nh = int(round(W * sc)), int(round(H * sc))
        lb = np.full((416, 416, 3), 114, dtype=np.uint8)
        lb[(416-nh)//2:(416-nh)//2+nh, (416-nw)//2:(416-nw)//2+nw] = cv2.resize(img_bgr, (nw, nh))
        rgb = cv2.cvtColor(lb, cv2.COLOR_BGR2RGB).astype(np.float32) / 255.0
        interp.set_tensor(in_d["index"], rgb[None, ...]); interp.invoke()
        raw = interp.get_tensor(out_d["index"])[0]
        if raw.shape[0] == len(BV40_CLASSES) + 4:
            raw = raw.T
        scores = raw[:, 4:]
        cids = np.argmax(scores, axis=1)
        confs = scores[np.arange(len(scores)), cids]
        hits = []
        for c, cf in zip(cids, confs):
            lbl = BV40_CLASSES[int(c)]
            if float(cf) >= per_cls.get(lbl, 0.36):
                hits.append((lbl, round(float(cf), 3)))
        hits.sort(key=lambda x: -x[1])
        return hits[:5]

    stairs_p = UPLOADS / "media_1796649358810_5db273aa.jpg"
    if stairs_p.exists():
        st_im = imread_u(stairs_p)
        print(f"  Real Wooden Stairs Photo -> {infer_bv40(st_im)}", flush=True)

    holdout = sorted((BV30_DIR / "random_internet_holdout").glob("*.jpg"))
    false_stairs = 0
    false_outdoor_indoor = 0
    outdoor_only_names = {"cukur", "su_birikintisi", "bozuk_yol", "su_kanali", "yaya_gecidi", "bariyer", "yol_engeli"}
    for p in holdout:
        im = imread_u(p)
        if im is None: continue
        hits = infer_bv40(im)
        lbls = {h[0] for h in hits}
        if "merdiven" in lbls: false_stairs += 1
        if lbls & outdoor_only_names: false_outdoor_indoor += 1
    print(f"  107 Unseen Indoor Holdout -> false merdiven={false_stairs}/107 ({false_stairs/len(holdout)*100:.2f}%), false outdoor-hazard={false_outdoor_indoor}/107 ({false_outdoor_indoor/len(holdout)*100:.2f}%)", flush=True)

    meta = {
        "model": "yolo11s-blindvision40-absorbed-bilal",
        "imgsz": [416, 416],
        "num_classes": len(BV40_CLASSES),
        "classes": BV40_CLASSES,
        "per_class_thresholds": per_cls,
        "mAP50": round(float(val_res.box.map50), 4),
        "mAP50_95": round(float(val_res.box.map), 4),
        "precision": round(float(val_res.box.mp), 4),
        "recall": round(float(val_res.box.mr), 4),
        "tflite_mb": round(out_tflite.stat().st_size / 1e6, 2),
        "bilal_absorbed_teacher_boxes": absorbed_counts,
        "indoor_holdout_false_merdiven": f"{false_stairs}/{len(holdout)}",
        "indoor_holdout_false_outdoor": f"{false_outdoor_indoor}/{len(holdout)}",
    }
    (BV40_DIR / "bv40_meta.json").write_text(json.dumps(meta, indent=2, ensure_ascii=False), encoding="utf-8")
    print("  Wrote bv40_meta.json — BV40 PIPELINE COMPLETE!", flush=True)

if __name__ == "__main__":
    yp, ac = build_bv40_dataset()
    train_and_export_bv40(yp, ac)
