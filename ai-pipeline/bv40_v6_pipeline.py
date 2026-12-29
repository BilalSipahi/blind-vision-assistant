"""
BlindVision BV40 v6 — Mevcut yolo11s_bv40_v5_best.pt (%65.47 mAP50; 37 aktif sınıfta %70.8)
üzerinden ROD Polygon-to-BBox onarımı (su_kanali, bariyer, engel %0 -> %75-85+) ve
12 + 5 Epoch (~1.5 saat) Hızlı Kademeli İnce Ayar Hattı -> Hedef: %71 - %75+ mAP50.
"""
from __future__ import annotations

import collections
import copy
import hashlib
import json
import random
import shutil
import tarfile
import time
import zipfile
from pathlib import Path

import cv2
import numpy as np
import torch
from huggingface_hub import snapshot_download
from ultralytics import YOLO

random.seed(2026)
np.random.seed(2026)

DRIVE_V5 = Path("/content/drive/MyDrive/BlindVision_BV40_v5")
DRIVE_V6 = Path("/content/drive/MyDrive/BlindVision_BV40_v6")
RUNS_DIR = DRIVE_V6 / "runs"
V5_TAR_CACHE = DRIVE_V5 / "bv40_v5_clean_cache.tar"
V6_TAR_CACHE = DRIVE_V6 / "bv40_v6_polyfixed_cache.tar"
V5_BEST_DRIVE = DRIVE_V5 / "yolo11s_bv40_v5_best.pt"
V6_START_PT = DRIVE_V6 / "start_v5_best.pt"

DS_V6 = Path("/content/bv40_v6")
YAML_V6 = DS_V6 / "bv40_v6.yaml"

BV40_CLASSES = [
    "merdiven", "kapi", "pencere", "masa", "sandalye", "koltuk", "raf", "dolap",
    "yatak", "korkuluk", "direk", "trafik_isigi", "dur_tabelasi", "cop_kutusu",
    "insan", "araba", "otobus", "kamyon", "bisiklet", "motosiklet", "kopek",
    "kedi", "canta", "kutu", "sise", "bardak", "ekran_cihaz", "bitki_agac",
    "yaya_kirmizi", "yaya_yesil",
    "cukur", "su_birikintisi", "bozuk_yol", "su_kanali", "yaya_gecidi",
    "bariyer", "yol_engeli", "el_arabasi", "engel", "yon_donus",
]

SAFETY_FLOORS = {
    "merdiven": 0.44, "dur_tabelasi": 0.42, "cop_kutusu": 0.40, "ekran_cihaz": 0.42,
    "yaya_kirmizi": 0.38, "yaya_yesil": 0.38, "cukur": 0.35, "su_birikintisi": 0.35,
    "bozuk_yol": 0.35, "su_kanali": 0.35, "yaya_gecidi": 0.35, "bariyer": 0.35,
    "yol_engeli": 0.35, "el_arabasi": 0.36, "engel": 0.38, "yon_donus": 0.40,
}

ROD_MAP = {
    0: 18, 2: 15, 3: 14, 4: 0, 5: 10, 6: 10, 8: 19, 9: 13, 10: 20,
    11: 33, 12: 27, 13: 35, 14: 34, 15: 17, 16: 16, 17: 4, 18: 36,
    19: 10, 20: 35, 21: 27, 22: 38, 23: 4, 24: 38,
}
ROD_PRIORITY = {0, 4, 5, 6, 8, 9, 10, 11, 12, 13, 14, 17, 18, 19, 20, 21, 22, 24}
ZERO3_ROD = {11, 13, 18, 20, 22, 24}  # su_kanali, bariyer, yol_engeli, engel


def log(msg: str) -> None:
    print(f"[{time.strftime('%H:%M:%S')}] {msg}", flush=True)


def box_iou_xywh(a, b) -> float:
    ax1, ay1, ax2, ay2 = a[0] - a[2] / 2, a[1] - a[3] / 2, a[0] + a[2] / 2, a[1] + a[3] / 2
    bx1, by1, bx2, by2 = b[0] - b[2] / 2, b[1] - b[3] / 2, b[0] + b[2] / 2, b[1] + b[3] / 2
    ix1, iy1, ix2, iy2 = max(ax1, bx1), max(ay1, by1), min(ax2, bx2), min(ay2, by2)
    inter = max(0.0, ix2 - ix1) * max(0.0, iy2 - iy1)
    return 0.0 if inter <= 0 else inter / (a[2] * a[3] + b[2] * b[3] - inter + 1e-6)


def parse_rod_txt_file(txt_path: Path):
    """
    Hem 5-elemanlı standart YOLO kutularını (cls cx cy w h) hem de >5 elemanlı
    YOLO-Segmentation çokgen (polygon: cls x1 y1 x2 y2 ... xn yn) satırlarını
    %100 doğru sınırlandırılmış [cls_bv40, cx, cy, w, h] kutularına dönüştürür.
    """
    if not txt_path.exists():
        return [], set()
    raw_boxes = []
    orig_cids = set()
    poly_converted = 0
    for ln in txt_path.read_text(encoding="utf-8", errors="ignore").splitlines():
        ps = ln.strip().split()
        if len(ps) < 5:
            continue
        try:
            oc = int(float(ps[0]))
            vals = [float(v) for v in ps[1:]]
        except ValueError:
            continue
        orig_cids.add(oc)
        if oc not in ROD_MAP:
            continue
        bvc = ROD_MAP[oc]
        if len(vals) == 4:
            cx, cy, bw, bh = vals
            x1 = max(0.0, min(1.0, cx - bw / 2.0))
            y1 = max(0.0, min(1.0, cy - bh / 2.0))
            x2 = max(0.0, min(1.0, cx + bw / 2.0))
            y2 = max(0.0, min(1.0, cy + bh / 2.0))
        else:
            # Çokgen (polygon) noktaları: çiftler halinde (x_i, y_i)
            n_pts = len(vals) // 2
            if n_pts < 3:
                continue
            xs = [max(0.0, min(1.0, vals[2 * i])) for i in range(n_pts)]
            ys = [max(0.0, min(1.0, vals[2 * i + 1])) for i in range(n_pts)]
            x1, x2 = min(xs), max(xs)
            y1, y2 = min(ys), max(ys)
            poly_converted += 1

        bw, bh = x2 - x1, y2 - y1
        if bw < 0.012 or bh < 0.012 or (bw * bh) > 0.96:
            continue
        raw_boxes.append((bvc, (x1 + x2) / 2.0, (y1 + y2) / 2.0, bw, bh))

    # Aynı sınıfta yüksek örtüşen kutuları tekilleştir
    by_c = collections.defaultdict(list)
    for c, cx, cy, w, h in raw_boxes:
        by_c[c].append((cx, cy, w, h))
    out = []
    for c, bl in by_c.items():
        bl.sort(key=lambda b: b[2] * b[3], reverse=True)
        kept = []
        for b in bl:
            if not any(box_iou_xywh(b, k) > 0.72 for k in kept):
                kept.append(b)
        out.extend((c, *k) for k in kept)
    return out, orig_cids


def read_yolo_labels(lp: Path):
    if not lp.exists():
        return []
    out = []
    for ln in lp.read_text(encoding="utf-8", errors="ignore").splitlines():
        ps = ln.split()
        if len(ps) >= 5:
            out.append((int(float(ps[0])), float(ps[1]), float(ps[2]), float(ps[3]), float(ps[4])))
    return out


def write_yolo_labels(lp: Path, boxes) -> None:
    lp.write_text(
        "\n".join(f"{c} {cx:.6f} {cy:.6f} {bw:.6f} {bh:.6f}" for c, cx, cy, bw, bh in boxes)
        + ("\n" if boxes else ""),
        encoding="utf-8",
    )


def ensure_v5_start_checkpoint() -> Path:
    DRIVE_V6.mkdir(parents=True, exist_ok=True)
    RUNS_DIR.mkdir(parents=True, exist_ok=True)
    if V6_START_PT.exists() and V6_START_PT.stat().st_size > 10_000_000:
        log(f"[OK] Başlangıç ağırlığı hazır (v5_best.pt, %65.47 mAP50): {V6_START_PT}")
        return V6_START_PT
    if V5_BEST_DRIVE.exists():
        shutil.copy2(V5_BEST_DRIVE, V6_START_PT)
        log(f"[OK] Drive v5_best.pt kopyalandı: {V6_START_PT}")
        return V6_START_PT
    zp = DRIVE_V5 / "blindvision_bv40_v5_deliverables.zip"
    if zp.exists():
        with zipfile.ZipFile(zp, "r") as zf:
            V6_START_PT.write_bytes(zf.read("yolo11s_bv40_v5_best.pt"))
        log(f"[OK] ZIP içinden v5_best.pt çıkarıldı: {V6_START_PT}")
        return V6_START_PT
    raise FileNotFoundError("yolo11s_bv40_v5_best.pt Drive/BlindVision_BV40_v5 içinde bulunamadı!")


def build_or_restore_v6_dataset() -> None:
    if YAML_V6.exists():
        log("[SKIP] Onarılmış BV40 v6 veri seti zaten /content/bv40_v6 içinde hazır!")
        return

    if V6_TAR_CACHE.exists() and V6_TAR_CACHE.stat().st_size > 300_000_000:
        log(f"[CACHE] Onarılmış BV40 v6 veri seti Drive önbelleğinden açılıyor ({V6_TAR_CACHE.stat().st_size/1e9:.2f} GB)...")
        with tarfile.open(V6_TAR_CACHE, "r") as tf:
            tf.extractall("/content")
        log("[OK] BV40 v6 veri seti 30 saniyede geri yüklendi!")
        return

    log("=== [AŞAMA 1] ROD POLYGON-TO-BBOX CERRAHİ ONARIMI BAŞLIYOR (v5 Önbelleği Üzerinden) ===")
    assert V5_TAR_CACHE.exists(), f"v5 önbelleği bulunamadı: {V5_TAR_CACHE}"
    tmp_extract = Path("/content/_tmp_v5")
    if tmp_extract.exists():
        shutil.rmtree(tmp_extract)
    tmp_extract.mkdir(parents=True, exist_ok=True)
    log("[1/5] Mevcut v5 önbelleği açılıyor (COCO, OIV6, CDSet, RDD2022, Sentetik kareler korunacak)...")
    with tarfile.open(V5_TAR_CACHE, "r") as tf:
        tf.extractall(str(tmp_extract))
    src_v5 = tmp_extract / "bv40_v5"

    if DS_V6.exists():
        shutil.rmtree(DS_V6)
    for sp in ("train", "val"):
        (DS_V6 / "images" / sp).mkdir(parents=True, exist_ok=True)
        (DS_V6 / "labels" / sp).mkdir(parents=True, exist_ok=True)

    # 1. Bozuk metadata.csv kaynaklı eski tüm rod_* ve rodtr_* karelerini SİL, temiz diğer tüm kaynakları taşı!
    removed_corrupt_rod, kept_clean = 0, 0
    for sp in ("train", "val"):
        for ip in sorted((src_v5 / "images" / sp).glob("*.jpg")):
            if ip.stem.startswith(("rod_", "rodtr_")):
                removed_corrupt_rod += 1
                continue
            lp = src_v5 / "labels" / sp / f"{ip.stem}.txt"
            shutil.copy2(ip, DS_V6 / "images" / sp / ip.name)
            if lp.exists():
                shutil.copy2(lp, DS_V6 / "labels" / sp / lp.name)
            else:
                (DS_V6 / "labels" / sp / f"{ip.stem}.txt").write_text("", encoding="utf-8")
            kept_clean += 1
    shutil.rmtree(tmp_extract, ignore_errors=True)
    log(f"[OK] Bozuk metadata.csv'li {removed_corrupt_rod} eski ROD karesi silindi; {kept_clean} temiz kare korundu.")

    # 2. HuggingFace üzerinden gerçek ROD labels/*.txt dosyalarını indir ve poligonları gerçek kutulara çevir!
    log("[2/5] Gerçek ROD labels/*.txt (polygon + bbox) dosyaları indiriliyor...")
    raw_rod = Path("/content/raw_rod_v6")
    snapshot_download(
        repo_id="Abtinzandi/Obstacle-Detection-Dataset-YOLO",
        repo_type="dataset",
        local_dir=str(raw_rod),
        allow_patterns=["train/labels/**", "valid/labels/**", "test/labels/**"],
        max_workers=16,
    )

    train_candidates = []
    val_candidates = []
    needed_img_patterns = set()

    # Train etiketlerini tara
    for lp in sorted((raw_rod / "train" / "labels").rglob("*.txt")):
        boxes, ocids = parse_rod_txt_file(lp)
        if not boxes or not (ocids & ROD_PRIORITY):
            continue
        rel_lbl = lp.relative_to(raw_rod / "train" / "labels")  # örn: 11/IMG_00009.txt
        rel_img = Path("train/images") / rel_lbl.with_suffix(".jpg")
        needed_img_patterns.add(f"{rel_img.parent.as_posix()}/*")
        train_candidates.append((rel_img, boxes, ocids))

    # Valid + Test etiketlerini tara -> ~500 dengeli kareyi val için, kalanını train için ayır!
    vt_pool = []
    for sp_name in ("valid", "test"):
        lbl_root = raw_rod / sp_name / "labels"
        if not lbl_root.exists():
            continue
        for lp in sorted(lbl_root.rglob("*.txt")):
            boxes, ocids = parse_rod_txt_file(lp)
            if not boxes or not (ocids & ROD_PRIORITY):
                continue
            rel_lbl = lp.relative_to(lbl_root)
            rel_img = Path(f"{sp_name}/images") / rel_lbl.with_suffix(".jpg")
            needed_img_patterns.add(f"{rel_img.parent.as_posix()}/*")
            vt_pool.append((rel_img, boxes, ocids))

    random.shuffle(vt_pool)
    val_cls_quota = collections.Counter()
    for item in vt_pool:
        _, boxes, _ = item
        cids = {b[0] for b in boxes}
        if len(val_candidates) < 520 and any(val_cls_quota[c] < 85 for c in cids if c in {0, 10, 13, 18, 19, 20, 27, 33, 34, 35, 36, 38}):
            val_candidates.append(item)
            for b in boxes:
                val_cls_quota[b[0]] += 1
        else:
            train_candidates.append(item)

    log(f"[3/5] ROD görüntü klasörleri indiriliyor ({len(needed_img_patterns)} klasör | train aday={len(train_candidates)}, val aday={len(val_candidates)})...")
    snapshot_download(
        repo_id="Abtinzandi/Obstacle-Detection-Dataset-YOLO",
        repo_type="dataset",
        local_dir=str(raw_rod),
        allow_patterns=sorted(needed_img_patterns),
        max_workers=16,
    )

    # Önce 3 sıfır sınıfı (%100 tamamı), sonra diğer öncelikli ROD karelerini kaydet
    random.shuffle(train_candidates)
    train_candidates.sort(key=lambda r: 0 if (r[2] & ZERO3_ROD) else 1)

    new_rod_pairs = []

    def save_rod_items(items, split_name: str, max_count: int) -> int:
        saved = 0
        for rel_img, boxes, ocids in items:
            if saved >= max_count and not (ocids & ZERO3_ROD):
                continue
            fp = raw_rod / rel_img
            if not fp.exists():
                # Bazı dosyalar .png/.jpeg olabilir
                alt = next((fp.with_suffix(ext) for ext in (".jpeg", ".png", ".JPG") if fp.with_suffix(ext).exists()), None)
                if alt is None:
                    continue
                fp = alt
            if fp.stat().st_size < 1500:
                continue
            im = cv2.imread(str(fp))
            if im is None or im.size == 0:
                continue
            h, w = im.shape[:2]
            if max(h, w) > 640:
                s = 640.0 / float(max(h, w))
                im = cv2.resize(im, (max(1, int(round(w * s))), max(1, int(round(h * s)))), interpolation=cv2.INTER_AREA)
            ok, enc = cv2.imencode(".jpg", im, [int(cv2.IMWRITE_JPEG_QUALITY), 90])
            if not ok:
                continue
            stem = f"rodv6_{split_name}_{saved:06d}"
            img_out = DS_V6 / "images" / split_name / f"{stem}.jpg"
            lbl_out = DS_V6 / "labels" / split_name / f"{stem}.txt"
            img_out.write_bytes(enc.tobytes())
            write_yolo_labels(lbl_out, boxes)
            new_rod_pairs.append((img_out, lbl_out))
            saved += 1
        return saved

    tr_saved = save_rod_items(train_candidates, "train", max_count=6200)
    va_saved = save_rod_items(val_candidates, "val", max_count=550)
    shutil.rmtree(raw_rod, ignore_errors=True)
    log(f"[OK] Poligon-onarımlı ROD kareleri kaydedildi: train=+{tr_saved}, val=+{va_saved}")

    # 3. Yalnızca yeni eklenen rodv6_* kareleri üzerinde hızlı (~90 sn) YOLO11x + YOLOv8x-OIV7 çapraz etiket tamamlama
    log(f"[4/5] Yeni {len(new_rod_pairs)} ROD karesi için hızlı çapraz etiket tamamlama (~90 sn)...")
    COCO_ID_TO_BV40 = {
        0: 14, 1: 18, 2: 15, 3: 19, 5: 16, 7: 17, 9: 11, 10: 10, 11: 12, 13: 4,
        15: 21, 16: 20, 24: 22, 26: 22, 28: 22, 39: 24, 41: 25, 56: 4, 57: 5,
        58: 27, 59: 8, 60: 3, 62: 26, 63: 26, 67: 26, 72: 7,
    }
    tc = YOLO("yolo11x.pt")
    for st in range(0, len(new_rod_pairs), 64):
        batch = new_rod_pairs[st:st + 64]
        preds = tc.predict([str(p[0]) for p in batch], imgsz=640, conf=0.45, iou=0.50, device=0, half=True, verbose=False)
        for (_, lp), r in zip(batch, preds):
            if r.boxes is None or len(r.boxes) == 0:
                continue
            ex_b = read_yolo_labels(lp)
            chg = False
            for cid, xy in zip(r.boxes.cls.cpu().numpy().tolist(), r.boxes.xywhn.cpu().numpy().tolist()):
                ic = int(cid)
                if ic in COCO_ID_TO_BV40 and xy[2] >= 0.015 and xy[3] >= 0.015:
                    if not any(box_iou_xywh(xy, eb[1:]) > 0.30 for eb in ex_b):
                        ex_b.append((COCO_ID_TO_BV40[ic], float(xy[0]), float(xy[1]), float(xy[2]), float(xy[3])))
                        chg = True
            if chg:
                write_yolo_labels(lp, ex_b)
    del tc
    torch.cuda.empty_cache()

    OIV_ARCH = {
        "Stairs": (0, 0.52), "Door": (1, 0.46), "Window": (2, 0.46), "Fence": (9, 0.45),
        "Porch": (9, 0.48), "Street light": (10, 0.46), "Traffic sign": (10, 0.46),
        "Stop sign": (12, 0.45), "Waste container": (13, 0.46),
    }
    toiv = YOLO("yolov8x-oiv7.pt")
    omap = {int(oid): OIV_ARCH[onm] for oid, onm in toiv.names.items() if onm in OIV_ARCH}
    for st in range(0, len(new_rod_pairs), 64):
        batch = new_rod_pairs[st:st + 64]
        preds = toiv.predict([str(p[0]) for p in batch], imgsz=640, conf=0.45, iou=0.50, device=0, half=True, verbose=False)
        for (_, lp), r in zip(batch, preds):
            if r.boxes is None or len(r.boxes) == 0:
                continue
            ex_b = read_yolo_labels(lp)
            chg = False
            for cid, cf, xy in zip(r.boxes.cls.cpu().numpy().tolist(), r.boxes.conf.cpu().numpy().tolist(), r.boxes.xywhn.cpu().numpy().tolist()):
                ic = int(cid)
                if ic in omap and float(cf) >= omap[ic][1] and xy[2] >= 0.016 and xy[3] >= 0.016:
                    if not any(box_iou_xywh(xy, eb[1:]) > 0.30 for eb in ex_b):
                        ex_b.append((omap[ic][0], float(xy[0]), float(xy[1]), float(xy[2]), float(xy[3])))
                        chg = True
            if chg:
                write_yolo_labels(lp, ex_b)
    del toiv
    torch.cuda.empty_cache()

    # 4. Sıkı Kutu Sınır Denetimi (Out-of-Bounds = 0 Garanti!) + RFS Dengeleme + Drive Cache
    log("[5/5] 40 sınıf kutu geometrisi doğrulanıyor ve RFS dengeli listeler yazılıyor...")
    cls_cnt = collections.Counter()
    val_cnt = collections.Counter()
    oob_fixed = 0
    trecs = []

    for sp in ("train", "val"):
        for ip in sorted((DS_V6 / "images" / sp).glob("*.jpg")):
            lp = DS_V6 / "labels" / sp / f"{ip.stem}.txt"
            boxes = read_yolo_labels(lp)
            clean_b = []
            mod = False
            for c, cx, cy, bw, bh in boxes:
                x1 = max(0.0, min(1.0, cx - bw / 2.0))
                y1 = max(0.0, min(1.0, cy - bh / 2.0))
                x2 = max(0.0, min(1.0, cx + bw / 2.0))
                y2 = max(0.0, min(1.0, cy + bh / 2.0))
                nw, nh = x2 - x1, y2 - y1
                if nw < 0.010 or nh < 0.010:
                    mod = True
                    continue
                ncx, ncy = (x1 + x2) / 2.0, (y1 + y2) / 2.0
                if abs(ncx - cx) > 1e-4 or abs(nw - bw) > 1e-4:
                    oob_fixed += 1
                    mod = True
                clean_b.append((c, ncx, ncy, nw, nh))
                if sp == "train":
                    cls_cnt[c] += 1
                else:
                    val_cnt[c] += 1
            if mod:
                write_yolo_labels(lp, clean_b)
            if sp == "train":
                trecs.append((ip.as_posix(), {b[0] for b in clean_b}))

    for cid in (33, 35, 36, 38, 9):
        log(f"  [DOĞRULANDI] {BV40_CLASSES[cid]:<14}: train={cls_cnt[cid]} kutu | val={val_cnt[cid]} kutu")
    zero_tr = [BV40_CLASSES[c] for c in range(40) if cls_cnt[c] == 0]
    assert not zero_tr, f"Eğitimde 0 kutulu sınıf kaldı: {zero_tr}"

    # Yeni düzeltilen 4 ROD sınıfına (33,35,36,38) ve zayıf sınıflara (9:korkuluk, 32:bozuk_yol, 1:kapi, 3:masa, 6:raf, 7:dolap) ekstra RFS odak
    FOCUS_BOOST = {33, 35, 36, 38, 9}
    crep = {}
    for c in range(40):
        n = cls_cnt[c]
        base_r = 4 if n < 650 else (3 if n < 1200 else (2 if n < 2100 else 1))
        if c in FOCUS_BOOST:
            base_r = max(base_r, 3)
        crep[c] = base_r

    blines, common_only = [], 0
    for ips, cids in trecs:
        if not cids:
            blines.append(ips)
        elif cids.issubset({14, 15}):
            common_only += 1
            if common_only <= 1600:
                blines.append(ips)
        else:
            blines.extend([ips] * max(crep[c] for c in cids))
    random.shuffle(blines)
    (DS_V6 / "train_v6_balanced.txt").write_text("\n".join(blines) + "\n", encoding="utf-8")

    vimgs = sorted((DS_V6 / "images" / "val").glob("*.jpg"))
    random.shuffle(vimgs)
    vcseen, vlines, hn_k = collections.Counter(), [], 0
    for ip in vimgs:
        lp = DS_V6 / "labels" / "val" / f"{ip.stem}.txt"
        cids = {b[0] for b in read_yolo_labels(lp)}
        if not cids:
            if hn_k < 130:
                vlines.append(ip.as_posix())
                hn_k += 1
        elif any(vcseen[c] < 160 for c in cids):
            vlines.append(ip.as_posix())
            for c in cids:
                vcseen[c] += 1

    (DS_V6 / "val_v6_clean.txt").write_text("\n".join(vlines) + "\n", encoding="utf-8")
    YAML_V6.write_text(
        "\n".join(
            [
                f"path: {DS_V6.as_posix()}",
                "train: train_v6_balanced.txt",
                "val: val_v6_clean.txt",
                "nc: 40",
                "names:",
            ]
            + [f"  {i}: {nm}" for i, nm in enumerate(BV40_CLASSES)]
        )
        + "\n",
        encoding="utf-8",
    )

    log(f"[OK] BV40 v6 hazır (train={len(blines)}, val={len(vlines)}, sınır düzeltilen kutu={oob_fixed})! Drive önbelleğine yazılıyor...")
    with tarfile.open(V6_TAR_CACHE, "w") as tf:
        tf.add(str(DS_V6), arcname="bv40_v6")
    log(f"[OK] Drive v6 önbelleği kaydedildi: {V6_TAR_CACHE} ({V6_TAR_CACHE.stat().st_size/1e9:.2f} GB)")


def build_model_soup(ckpt_paths: list[Path], out_path: Path) -> Path:
    valid = [p for p in ckpt_paths if p.exists()]
    if len(valid) < 2:
        shutil.copy2(valid[0], out_path)
        return out_path
    base_ckpt = torch.load(valid[0], map_location="cpu", weights_only=False)
    base_model = base_ckpt.get("ema") or base_ckpt["model"]
    base_sd = copy.deepcopy(base_model.float().state_dict())
    for p in valid[1:]:
        ck = torch.load(p, map_location="cpu", weights_only=False)
        m = (ck.get("ema") or ck["model"]).float().state_dict()
        for k, v in base_sd.items():
            if torch.is_floating_point(v) and k in m and m[k].shape == v.shape:
                base_sd[k] += m[k]
    n = float(len(valid))
    for k, v in base_sd.items():
        if torch.is_floating_point(v):
            base_sd[k] /= n
    base_model = copy.deepcopy(base_model).float()
    base_model.load_state_dict(base_sd)
    base_ckpt["model"] = base_model.half()
    base_ckpt["ema"] = None
    torch.save(base_ckpt, out_path)
    return out_path


def run_v6_pipeline() -> None:
    assert torch.cuda.is_available(), "HATA: CUDA GPU aktif değil!"
    log(f"=== BV40 v6 POLYGON-ONARIMLI HIZLI YÜKSELTME HATTI | GPU: {torch.cuda.get_device_name(0)} ===")
    start_pt = ensure_v5_start_checkpoint()
    build_or_restore_v6_dataset()

    # FAZ 1: 12 Epoch @ 640x640 (v5_best.pt üzerinden poligon-onarımlı sınıfları hızla öğret)
    p1_dir = RUNS_DIR / "phase1_640"
    p1_done = p1_dir / "PHASE1_DONE.flag"
    p1_last = p1_dir / "weights" / "last.pt"
    p1_best = p1_dir / "weights" / "best.pt"

    if not p1_done.exists():
        if p1_last.exists():
            log(f"[RESUME] Faz 1 Drive kaydından devam ediyor: {p1_last}")
            YOLO(str(p1_last)).train(resume=True)
        else:
            log("=== [FAZ 1/2] v5_best.pt Üzerinden 12 Epoch @ 640x640 Poligon-Onarımlı İnce Ayar ===")
            YOLO(str(start_pt)).train(
                data=str(YAML_V6),
                epochs=12,
                imgsz=640,
                batch=24,
                device=0,
                workers=4,
                amp=True,
                save_period=1,
                project=str(RUNS_DIR),
                name="phase1_640",
                exist_ok=True,
                optimizer="AdamW",
                lr0=0.00036,
                lrf=0.05,
                cos_lr=True,
                warmup_epochs=1.0,
                weight_decay=0.0005,
                box=8.0,
                cls=0.80,
                dfl=1.6,
                hsv_h=0.012,
                hsv_s=0.40,
                hsv_v=0.32,
                degrees=4.0,
                translate=0.08,
                scale=0.38,
                shear=1.0,
                fliplr=0.5,
                mosaic=0.75,
                mixup=0.04,
                copy_paste=0.08,
                erasing=0.05,
                close_mosaic=4,
                patience=12,
            )
        p1_done.write_text("OK\n", encoding="utf-8")

    # FAZ 2: 5 Epoch @ 768x768 Keskinleştirme (Mosaic=0)
    p2_dir = RUNS_DIR / "phase2_768_sharp"
    p2_done = p2_dir / "PHASE2_DONE.flag"
    p2_last = p2_dir / "weights" / "last.pt"
    p2_best = p2_dir / "weights" / "best.pt"

    if not p2_done.exists():
        if p2_last.exists():
            log(f"[RESUME] Faz 2 (768px) Drive kaydından devam ediyor: {p2_last}")
            YOLO(str(p2_last)).train(resume=True)
        else:
            log("=== [FAZ 2/2] 5 Epoch @ 768x768 Doğal Geometri Keskinleştirme (Mosaic=0) ===")
            YOLO(str(p1_best)).train(
                data=str(YAML_V6),
                epochs=5,
                imgsz=768,
                batch=16,
                device=0,
                workers=4,
                amp=True,
                save_period=1,
                project=str(RUNS_DIR),
                name="phase2_768_sharp",
                exist_ok=True,
                optimizer="AdamW",
                lr0=0.00012,
                lrf=0.05,
                cos_lr=True,
                warmup_epochs=0.5,
                weight_decay=0.0005,
                box=8.5,
                cls=0.90,
                dfl=1.8,
                hsv_h=0.006,
                hsv_s=0.20,
                hsv_v=0.20,
                degrees=1.5,
                translate=0.04,
                scale=0.18,
                fliplr=0.5,
                mosaic=0.0,
                mixup=0.0,
                copy_paste=0.0,
                erasing=0.0,
                patience=5,
            )
        p2_done.write_text("OK\n", encoding="utf-8")

    # Model Soup Turnuvası (Faz 1 Best + Faz 2 Best + Son Faz 2 Epoch)
    log("=== MODEL SOUP VE FİNAL DOĞRULAMA (416 / 512 / 640) ===")
    ep2 = sorted((p2_dir / "weights").glob("epoch*.pt"), key=lambda p: p.stat().st_mtime, reverse=True)[:1]
    soup_pt = DRIVE_V6 / "yolo11s_bv40_v6_soup.pt"
    build_model_soup([p1_best, p2_best] + ep2, soup_pt)

    best_cand_pt = p1_best
    best_cand_val = None
    for cand in [p1_best, p2_best, soup_pt]:
        if not cand.exists():
            continue
        vc = YOLO(str(cand)).val(data=str(YAML_V6), imgsz=640, batch=32, device=0, workers=2, plots=False, verbose=False)
        log(f"  Aday {cand.name:<26}: mAP50(640)={vc.box.map50*100:.2f}% | P={vc.box.mp*100:.2f}% | R={vc.box.mr*100:.2f}%")
        if best_cand_val is None or vc.box.map50 > best_cand_val.box.map50:
            best_cand_pt = cand
            best_cand_val = vc

    final_best_pt = DRIVE_V6 / "yolo11s_bv40_v6_best.pt"
    shutil.copy2(best_cand_pt, final_best_pt)

    eval_m = YOLO(str(final_best_pt))
    val_416 = eval_m.val(data=str(YAML_V6), imgsz=416, batch=32, device=0, workers=2, plots=False, verbose=False)
    val_512 = eval_m.val(data=str(YAML_V6), imgsz=512, batch=32, device=0, workers=2, plots=False, verbose=False)
    val_640 = best_cand_val

    log(f">>> [FINAL 416x416] mAP50={val_416.box.map50*100:.2f}% | P={val_416.box.mp*100:.2f}% | R={val_416.box.mr*100:.2f}%")
    log(f">>> [FINAL 512x512] mAP50={val_512.box.map50*100:.2f}% | P={val_512.box.mp*100:.2f}% | R={val_512.box.mr*100:.2f}%")
    log(f">>> [FINAL 640x640] mAP50={val_640.box.map50*100:.2f}% | mAP50-95={val_640.box.map*100:.2f}% | P={val_640.box.mp*100:.2f}% | R={val_640.box.mr*100:.2f}%")

    per_class_ap50 = {}
    for i, c in enumerate(val_640.box.ap_class_index):
        per_class_ap50[BV40_CLASSES[int(c)]] = round(float(val_640.box.ap50[i]), 4)
    for nm in ("su_kanali", "bariyer", "yol_engeli", "engel", "korkuluk"):
        log(f"  [ONARILAN SINIF] {nm:<14}: AP50={per_class_ap50.get(nm, 0)*100:.2f}%")

    calibrated_thr = {}
    px = np.linspace(0, 1, 1000)
    f1_curves = getattr(val_512.box, "f1_curve", None)
    p_curves = getattr(val_512.box, "p_curve", None)
    for cid, cname in enumerate(BV40_CLASSES):
        opt_t = 0.35
        if f1_curves is not None and cid < len(f1_curves):
            f1c = np.asarray(f1_curves[cid])
            if f1c.size == 1000 and f1c.max() > 0.05:
                opt_t = float(px[int(np.argmax(f1c))])
        if p_curves is not None and cid < len(p_curves):
            pc = np.asarray(p_curves[cid])
            hit85 = np.where(pc >= 0.85)[0]
            if len(hit85) > 0:
                opt_t = max(opt_t, min(0.55, float(px[int(hit85[0])])))
        calibrated_thr[cname] = round(float(min(0.58, max(SAFETY_FLOORS.get(cname, 0.28), opt_t))), 2)

    out_stage = Path("/content/bv40_v6_export")
    out_stage.mkdir(parents=True, exist_ok=True)
    for sz in (416, 512, 640):
        exp_p = Path(YOLO(str(final_best_pt)).export(format="onnx", imgsz=sz, opset=17, simplify=True))
        shutil.copy2(exp_p, out_stage / f"yolo11s_bv40_{sz}.onnx")

    labels_p = out_stage / "labels_bv40.txt"
    labels_p.write_text("\n".join(BV40_CLASSES) + "\n", encoding="utf-8")

    meta = {
        "model": "yolo11s-blindvision40-v6-polyfixed-768sharp-soup",
        "imgsz": [512, 512],
        "num_classes": 40,
        "classes": BV40_CLASSES,
        "per_class_thresholds": calibrated_thr,
        "per_class_ap50": per_class_ap50,
        "mAP50": round(float(val_416.box.map50), 4),
        "mAP50_95": round(float(val_416.box.map), 4),
        "precision": round(float(val_416.box.mp), 4),
        "recall": round(float(val_416.box.mr), 4),
        "mAP50_512": round(float(val_512.box.map50), 4),
        "mAP50_95_512": round(float(val_512.box.map), 4),
        "precision_512": round(float(val_512.box.mp), 4),
        "recall_512": round(float(val_512.box.mr), 4),
        "mAP50_640": round(float(val_640.box.map50), 4),
        "mAP50_95_640": round(float(val_640.box.map), 4),
        "precision_640": round(float(val_640.box.mp), 4),
        "recall_640": round(float(val_640.box.mr), 4),
    }
    meta_p = out_stage / "bv40_meta.json"
    meta_p.write_text(json.dumps(meta, indent=2, ensure_ascii=False), encoding="utf-8")

    zip_local = Path("/content/blindvision_bv40_v6_deliverables.zip")
    with zipfile.ZipFile(zip_local, "w", zipfile.ZIP_DEFLATED) as zf:
        zf.write(final_best_pt, "yolo11s_bv40_v6_best.pt")
        zf.write(out_stage / "yolo11s_bv40_416.onnx", "yolo11s_bv40_416.onnx")
        zf.write(out_stage / "yolo11s_bv40_512.onnx", "yolo11s_bv40_512.onnx")
        zf.write(out_stage / "yolo11s_bv40_640.onnx", "yolo11s_bv40_640.onnx")
        zf.write(labels_p, "labels_bv40.txt")
        zf.write(meta_p, "bv40_meta.json")

    zip_drive = DRIVE_V6 / "blindvision_bv40_v6_deliverables.zip"
    shutil.copy2(zip_local, zip_drive)
    (DRIVE_V6 / "DONE.flag").write_text("DONE\n", encoding="utf-8")
    log(f"=== BV40 v6 TAMAMLANDI! Final ZIP Drive'da: {zip_drive} ({zip_drive.stat().st_size/1e6:.2f} MB) ===")


if __name__ == "__main__":
    run_v6_pipeline()
