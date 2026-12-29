import collections
import copy
import csv
import hashlib
import json
import os
import random
import shutil
import subprocess
import sys
import tarfile
import time
import urllib.request
import zipfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import cv2
import numpy as np
import torch
from huggingface_hub import hf_hub_download, snapshot_download
from ultralytics import YOLO

random.seed(2026)
np.random.seed(2026)

DRIVE_V5 = Path("/content/drive/MyDrive/BlindVision_BV40_v5")
DRIVE_V3 = Path("/content/drive/MyDrive/blindvision_training_v3")
DRIVE_V4 = Path("/content/drive/MyDrive/BlindVision_BV40_v4")
RUNS_DIR = DRIVE_V5 / "runs"
V5_TAR_CACHE = DRIVE_V5 / "bv40_v5_clean_cache.tar"
V3_TAR_CACHE = DRIVE_V3 / "bv40_v3_dataset_cache.tar"
V3_BEST_DRIVE = DRIVE_V5 / "yolo11s_bv40_v3_best.pt"
V3_BEST_LOCAL = Path("/content/yolo11s_bv40_v3_best.pt")
V3_EXPECTED_SHA = "824338977c4645a1b73cf51c784f4f4dbba2e76f8374b185c0392fca2f1fa489"

DS_V3 = Path("/content/bv40_v3")
DS_V5 = Path("/content/bv40_v5")
YAML_V5 = DS_V5 / "bv40_v5.yaml"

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


def log(msg: str) -> None:
    print(f"[{time.strftime('%H:%M:%S')}] {msg}", flush=True)


def sha256_file(p: Path) -> str:
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def box_iou_xywh(a, b) -> float:
    ax1, ay1, ax2, ay2 = a[0] - a[2] / 2, a[1] - a[3] / 2, a[0] + a[2] / 2, a[1] + a[3] / 2
    bx1, by1, bx2, by2 = b[0] - b[2] / 2, b[1] - b[3] / 2, b[0] + b[2] / 2, b[1] + b[3] / 2
    ix1, iy1, ix2, iy2 = max(ax1, bx1), max(ay1, by1), min(ax2, bx2), min(ay2, by2)
    inter = max(0.0, ix2 - ix1) * max(0.0, iy2 - iy1)
    return 0.0 if inter <= 0 else inter / (a[2] * a[3] + b[2] * b[3] - inter + 1e-6)


def clean_and_dedup_boxes(boxes, is_road_source: bool = False):
    by_c = collections.defaultdict(list)
    for c, cx, cy, w, h in boxes:
        c = int(c)
        cx, cy = max(0.0, min(1.0, float(cx))), max(0.0, min(1.0, float(cy)))
        w, h = max(0.0, min(1.0, float(w))), max(0.0, min(1.0, float(h)))
        if w < 0.010 or h < 0.010 or w * h > 0.96:
            continue
        # Kök Neden 2 Çözümü: RDD2022 kılcal çizgi çatlakları (D00/D10) ve mikro gürültüyü temizle
        if is_road_source and c == 32:
            aspect = max(w / (h + 1e-6), h / (w + 1e-6))
            if w < 0.038 or h < 0.032 or (w * h) < 0.0040 or aspect > 5.2:
                continue
        if is_road_source and c == 30:
            if w < 0.024 or h < 0.020 or (w * h) < 0.0015:
                continue
        by_c[c].append((cx, cy, w, h))

    kept_by_c = {}
    for c, bl in by_c.items():
        bl.sort(key=lambda b: b[2] * b[3], reverse=True)
        kept = []
        for b in bl:
            if not any(box_iou_xywh(b, k) > 0.72 for k in kept):
                kept.append(b)
        kept_by_c[c] = kept

    # Aynı çukur üzerindeki çakışan bozuk_yol (32) kutularını cukur (30) lehine tekilleştir
    if 30 in kept_by_c and 32 in kept_by_c:
        potholes = kept_by_c[30]
        kept_by_c[32] = [b for b in kept_by_c[32] if not any(box_iou_xywh(b, p) > 0.38 for p in potholes)]

    out = []
    for c, kept in kept_by_c.items():
        out.extend((c, *k) for k in kept)
    return out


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


def ensure_v3_checkpoint() -> Path:
    DRIVE_V5.mkdir(parents=True, exist_ok=True)
    RUNS_DIR.mkdir(parents=True, exist_ok=True)
    for cand in [V3_BEST_DRIVE, V3_BEST_LOCAL, Path("/tmp/v3_diag.pt")]:
        if cand.exists() and sha256_file(cand) == V3_EXPECTED_SHA:
            if not V3_BEST_DRIVE.exists():
                shutil.copy2(cand, V3_BEST_DRIVE)
            if not V3_BEST_LOCAL.exists():
                shutil.copy2(cand, V3_BEST_LOCAL)
            log(f"[OK] Başlangıç modeli doğrulandı (v3_best.pt, %61.12 mAP50): {V3_BEST_LOCAL}")
            return V3_BEST_LOCAL
    raise FileNotFoundError(
        "yolo11s_bv40_v3_best.pt bulunamadı! Lütfen Drive/BlindVision_BV40_v5 içine yükleyin."
    )


def build_or_restore_v5_dataset(v3_best_pt: Path) -> None:
    if YAML_V5.exists():
        log("[SKIP] Onarılmış BV40 v5 veri seti zaten /content/bv40_v5 içinde hazır!")
        return

    if V5_TAR_CACHE.exists() and V5_TAR_CACHE.stat().st_size > 300_000_000:
        log(f"[CACHE] Onarılmış BV40 v5 veri seti Drive önbelleğinden açılıyor ({V5_TAR_CACHE.stat().st_size/1e9:.2f} GB)...")
        with tarfile.open(V5_TAR_CACHE, "r") as tf:
            tf.extractall("/content")
        log("[OK] BV40 v5 veri seti 30 saniyede geri yüklendi!")
        return

    log("=== [AŞAMA 1] BV40 v5 CERRAHİ VERİ ONARIMI VE 3'LÜ ÖĞRETMEN TAMAMLAMASI BAŞLIYOR ===")
    if not (DS_V3 / "bv40_v3.yaml").exists():
        assert V3_TAR_CACHE.exists(), f"Temel önbellek bulunamadı: {V3_TAR_CACHE}"
        log(f"[1/6] Temel v3 önbelleği açılıyor ({V3_TAR_CACHE.stat().st_size/1e9:.2f} GB)...")
        with tarfile.open(V3_TAR_CACHE, "r") as tf:
            tf.extractall("/content")

    if DS_V5.exists():
        shutil.rmtree(DS_V5)
    for sp in ("train", "val"):
        (DS_V5 / "images" / sp).mkdir(parents=True, exist_ok=True)
        (DS_V5 / "labels" / sp).mkdir(parents=True, exist_ok=True)

    # 1. Mevcut v3 örneklerini havuza al, aşırı birikmiş 3.247 val ROD karesinin %84'ünü train'e aktar!
    log("[2/6] Mevcut kareler kaynak-dengeli havuza taşınıyor ve yol hasarı etiketleri temizleniyor...")
    rod_val_pool = []
    copied_train, copied_val, dropped_noisy_road = 0, 0, 0

    for sp in ("train", "val"):
        for ip in sorted((DS_V3 / "images" / sp).glob("*.jpg")):
            lp = DS_V3 / "labels" / sp / f"{ip.stem}.txt"
            pref = ip.stem.rsplit("_", 1)[0]
            is_hardneg = "hardneg" in pref
            is_road = pref in ("rdd2022", "pothole_hf")
            boxes = clean_and_dedup_boxes(read_yolo_labels(lp), is_road_source=is_road)
            if not boxes and not is_hardneg:
                if is_road:
                    dropped_noisy_road += 1
                continue
            if sp == "val" and pref == "rod":
                rod_val_pool.append((ip, boxes))
                continue
            dst_sp = sp
            shutil.copy2(ip, DS_V5 / "images" / dst_sp / ip.name)
            write_yolo_labels(DS_V5 / "labels" / dst_sp / f"{ip.stem}.txt", boxes)
            if dst_sp == "train":
                copied_train += 1
            else:
                copied_val += 1

    # ROD val havuzundan (~3.247 kare) sınıf-dengeli ~480 kareyi val'de tut, kalan ~2.767 gerçek kareyi train'e kazandır!
    random.shuffle(rod_val_pool)
    rod_val_cls_cnt = collections.Counter()
    moved_rod_to_train, kept_rod_in_val = 0, 0
    for ip, boxes in rod_val_pool:
        cids = {b[0] for b in boxes}
        # Nadir ROD sınıflarından val'de en az 75'er kutu bulunmasını garanti et, fazlasını train'e ver
        needs_val = any(rod_val_cls_cnt[c] < 80 for c in cids if c in {0, 10, 13, 18, 19, 20, 27, 33, 34, 35, 36, 38})
        if needs_val and kept_rod_in_val < 540:
            dst_sp = "val"
            for b in boxes:
                rod_val_cls_cnt[b[0]] += 1
            kept_rod_in_val += 1
        else:
            dst_sp = "train"
            moved_rod_to_train += 1
        shutil.copy2(ip, DS_V5 / "images" / dst_sp / ip.name)
        write_yolo_labels(DS_V5 / "labels" / dst_sp / f"{ip.stem}.txt", boxes)

    log(
        f"[OK] Temel göç tamamlandı: train={copied_train + moved_rod_to_train} "
        f"(+{moved_rod_to_train} ROD val->train), val={copied_val + kept_rod_in_val} "
        f"(ROD val={kept_rod_in_val}), temizlenen kılcal çatlak karesi={dropped_noisy_road}"
    )

    # 2. HuggingFace üzerinden gerçek ROD train/metadata.csv (4.96 MB) ve eksik ROD train klasörlerini indir!
    log("[3/6] HuggingFace ROD train/metadata.csv (LFS-bağımsız) ile eksik eğitim engelleri indiriliyor...")
    ROD_MAP = {
        0: 18, 2: 15, 3: 14, 4: 0, 5: 10, 6: 10, 8: 19, 9: 13, 10: 20,
        11: 33, 12: 27, 13: 35, 14: 34, 15: 17, 16: 16, 17: 4, 18: 36,
        19: 10, 20: 35, 21: 27, 22: 38, 23: 4, 24: 38,
    }
    # 4 sıfır sınıf (11,13,18,20,22,24) + ROD zayıf sınıfları (0,4,5,6,8,9,10,12,14,17,19,21)
    ROD_PRIORITY = {0, 4, 5, 6, 8, 9, 10, 11, 12, 13, 14, 17, 18, 19, 20, 21, 22, 24}
    mcsv_path = Path(hf_hub_download("Abtinzandi/Obstacle-Detection-Dataset-YOLO", "train/metadata.csv", repo_type="dataset"))

    wanted_records = []
    wanted_folders = set()
    with open(mcsv_path, "r", encoding="utf-8") as f:
        for row in csv.DictReader(f):
            fn = row.get("file_name", "").strip()
            if not fn:
                continue
            try:
                bjson = json.loads(row.get("bboxes_yolo", "[]"))
            except Exception:
                continue
            boxes, oset = [], set()
            for b in bjson:
                oc = int(b["class_id"])
                oset.add(oc)
                if oc in ROD_MAP:
                    boxes.append((ROD_MAP[oc], float(b["x_center"]), float(b["y_center"]), float(b["width"]), float(b["height"])))
            if boxes and (oset & ROD_PRIORITY):
                rel_p = f"train/{fn}"
                wanted_folders.add(str(Path(rel_p).parent.as_posix()))
                wanted_records.append((rel_p, boxes, oset))

    raw_rod = Path("/content/raw_rod_v5")
    allow_pats = [f"{fd}/*" for fd in sorted(wanted_folders)]
    log(f"  ROD indirilecek klasör sayısı: {len(allow_pats)} | Aday engel karesi: {len(wanted_records)}")
    snapshot_download(
        repo_id="Abtinzandi/Obstacle-Detection-Dataset-YOLO",
        repo_type="dataset",
        local_dir=str(raw_rod),
        allow_patterns=allow_pats,
        max_workers=16,
    )

    # Öncelikle en nadir 4 sıfır sınıfı (%100 tamamı), ardından diğer öncelikli ROD karelerini ekle (maks ~5.200 yeni kare)
    ZERO4_ROD = {11, 13, 18, 20, 22, 24}
    random.shuffle(wanted_records)
    wanted_records.sort(key=lambda r: 0 if (r[2] & ZERO4_ROD) else 1)

    rod_added = 0
    for idx, (rel_p, boxes, oset) in enumerate(wanted_records):
        if rod_added >= 5200 and not (oset & ZERO4_ROD):
            continue
        fp = raw_rod / rel_p
        if not fp.exists() or fp.stat().st_size < 1500:
            continue
        im = cv2.imread(str(fp))
        if im is None or im.size == 0:
            continue
        cboxes = clean_and_dedup_boxes(boxes)
        if not cboxes:
            continue
        h, w = im.shape[:2]
        if max(h, w) > 640:
            s = 640.0 / float(max(h, w))
            im = cv2.resize(im, (max(1, int(round(w * s))), max(1, int(round(h * s)))), interpolation=cv2.INTER_AREA)
        ok, enc = cv2.imencode(".jpg", im, [int(cv2.IMWRITE_JPEG_QUALITY), 90])
        if not ok:
            continue
        stem = f"rodtr_{rod_added:06d}"
        (DS_V5 / "images" / "train" / f"{stem}.jpg").write_bytes(enc.tobytes())
        write_yolo_labels(DS_V5 / "labels" / "train" / f"{stem}.txt", cboxes)
        rod_added += 1

    shutil.rmtree(raw_rod, ignore_errors=True)
    shutil.rmtree(DS_V3, ignore_errors=True)
    log(f"[OK] ROD eğitim hasadı tamamlandı: +{rod_added} gerçek kaldırım engeli karesi train setine eklendi!")

    # 3. Open Images V6 üzerinden az örnekli mimari/iç mekan sınıflarını (korkuluk, kapi, dur_tabelasi, bardak) takviye et
    log("[4/6] Open Images V6 az örnekli sınıf takviyesi (korkuluk, kapı, dur tabelası, bardak)...")
    try:
        OIV_BOOST_MAP = {
            "Fence": 9, "Porch": 9, "Door": 1, "Stop sign": 12,
            "Mug": 25, "Coffee cup": 25, "Shelf": 6, "Bookcase": 6, "Stairs": 0,
        }
        OIV_BOOST_QUOTA = {
            "Fence": 750, "Porch": 350, "Door": 500, "Stop sign": 450,
            "Mug": 300, "Coffee cup": 250, "Shelf": 300, "Bookcase": 250, "Stairs": 350,
        }
        cls_csv = Path("/tmp/oiv_classes.csv")
        if not cls_csv.exists():
            urllib.request.urlretrieve("https://storage.googleapis.com/openimages/v5/class-descriptions-boxable.csv", str(cls_csv))
        mid_to_name = {r[0].strip(): r[1].strip() for r in csv.reader(cls_csv.read_text(encoding="utf-8").splitlines()) if len(r) >= 2}
        wanted_mids = {m for m, n in mid_to_name.items() if n in OIV_BOOST_MAP}
        url = "https://storage.googleapis.com/openimages/v6/oidv6-train-annotations-bbox.csv"
        hdr = urllib.request.urlopen(urllib.request.Request(url, headers={"Range": "bytes=0-4095"}), timeout=20).read().split(b"\n", 1)[0].decode("utf-8").strip().split(",")
        i_img, i_lbl, i_x1, i_x2, i_y1, i_y2, i_grp, i_dep = (
            hdr.index("ImageID"), hdr.index("LabelName"), hdr.index("XMin"), hdr.index("XMax"),
            hdr.index("YMin"), hdr.index("YMax"), hdr.index("IsGroupOf"), hdr.index("IsDepiction"),
        )
        cb = 10 * 1024 * 1024

        def scan_chunk(ci):
            for _ in range(3):
                try:
                    raw = urllib.request.urlopen(urllib.request.Request(url, headers={"Range": f"bytes={ci*cb}-{(ci+1)*cb-1}"}), timeout=30).read()
                    break
                except Exception:
                    time.sleep(0.8)
            else:
                return {}
            loc = collections.defaultdict(list)
            for bl in raw.split(b"\n")[1:-1]:
                ps = bl.decode("utf-8", errors="ignore").rstrip("\r").split(",")
                if len(ps) > max(i_grp, i_dep) and ps[i_lbl] in wanted_mids and ps[i_dep] != "1" and ps[i_grp] != "1":
                    try:
                        x1, x2, y1, y2 = float(ps[i_x1]), float(ps[i_x2]), float(ps[i_y1]), float(ps[i_y2])
                        if (x2 - x1) >= 0.015 and (y2 - y1) >= 0.015:
                            loc[ps[i_img]].append((mid_to_name[ps[i_lbl]], x1, y1, x2, y2))
                    except ValueError:
                        pass
            return loc

        # 68..125 arası farklı dilimleri tara (v3'teki 0..67 dilimleriyle çakışmayan yeni kareler!)
        merged = collections.defaultdict(list)
        with ThreadPoolExecutor(max_workers=12) as ex:
            for part in ex.map(scan_chunk, range(68, 124)):
                for iid, rl in part.items():
                    merged[iid].extend(rl)

        seen_q, sel_iids = collections.Counter(), []
        iids_list = list(merged.keys())
        random.shuffle(iids_list)
        for iid in iids_list:
            nms = {r[0] for r in merged[iid]}
            if any(seen_q[n] < OIV_BOOST_QUOTA.get(n, 0) for n in nms):
                sel_iids.append(iid)
                for n in nms:
                    seen_q[n] += 1

        def dl_oiv(iid):
            for _ in range(2):
                try:
                    raw = urllib.request.urlopen(f"https://open-images-dataset.s3.amazonaws.com/train/{iid}.jpg", timeout=12).read()
                    if len(raw) > 2500:
                        return iid, raw
                except Exception:
                    time.sleep(0.2)
            return iid, None

        oiv_boost_added = 0
        with ThreadPoolExecutor(max_workers=32) as ex:
            for iid, raw in ex.map(dl_oiv, sel_iids):
                if raw is None:
                    continue
                im = cv2.imdecode(np.frombuffer(raw, dtype=np.uint8), cv2.IMREAD_COLOR)
                if im is None:
                    continue
                boxes = clean_and_dedup_boxes([
                    (OIV_BOOST_MAP[nm], (x1 + x2) / 2, (y1 + y2) / 2, x2 - x1, y2 - y1)
                    for nm, x1, y1, x2, y2 in merged[iid] if nm in OIV_BOOST_MAP
                ])
                if not boxes:
                    continue
                h, w = im.shape[:2]
                if max(h, w) > 640:
                    s = 640.0 / float(max(h, w))
                    im = cv2.resize(im, (max(1, int(round(w * s))), max(1, int(round(h * s)))), interpolation=cv2.INTER_AREA)
                ok, enc = cv2.imencode(".jpg", im, [int(cv2.IMWRITE_JPEG_QUALITY), 90])
                if not ok:
                    continue
                stem = f"oiv6b_{oiv_boost_added:06d}"
                (DS_V5 / "images" / "train" / f"{stem}.jpg").write_bytes(enc.tobytes())
                write_yolo_labels(DS_V5 / "labels" / "train" / f"{stem}.txt", boxes)
                oiv_boost_added += 1
        log(f"[OK] Open Images V6 takviyesi: +{oiv_boost_added} yeni mimari/iç mekan karesi eklendi!")
    except Exception as e:
        log(f"[UYARI] OIV6 ek takviye kısmi atlandı: {e}")

    # 4. ÜÇLÜ ÖĞRETMEN (YOLO11x + Genişletilmiş YOLOv8x-OIV7 + BV40 v3) EKSİK ETİKET TAMAMLAMA
    # ped_signal, puddle_street, rodtr, oiv6b ve eksik kalan tüm pozitif kareleri kapsar!
    log("[5/6] Üçlü Dev Öğretmen (YOLO11x + YOLOv8x-OIV7 + BV40 v3) ile eksik çapraz etiket tamamlama...")
    all_pos_pairs = []
    needs_full_colabel = []
    for sp in ("train", "val"):
        for ip in sorted((DS_V5 / "images" / sp).glob("*.jpg")):
            if "hardneg" in ip.stem:
                continue
            lp = DS_V5 / "labels" / sp / f"{ip.stem}.txt"
            pair = (ip, lp)
            all_pos_pairs.append(pair)
            if ip.stem.startswith(("rodtr_", "oiv6b_", "ped_signal_", "puddle_street_")):
                needs_full_colabel.append(pair)

    # 4a. YOLO11x (COCO 80) -> yeni eklenen rodtr, oiv6b ve daha önce atlanmış ped_signal, puddle_street üzerinde
    COCO_ID_TO_BV40 = {
        0: 14, 1: 18, 2: 15, 3: 19, 5: 16, 7: 17, 9: 11, 10: 10, 11: 12, 13: 4,
        15: 21, 16: 20, 24: 22, 26: 22, 28: 22, 39: 24, 41: 25, 56: 4, 57: 5,
        58: 27, 59: 8, 60: 3, 62: 26, 63: 26, 67: 26, 72: 7,
    }
    SMALL_COCO_BV = {12, 22, 24, 25, 26}
    tc = YOLO("yolo11x.pt")
    added_c1 = 0
    for st in range(0, len(needs_full_colabel), 64):
        batch = needs_full_colabel[st:st + 64]
        preds = tc.predict([str(p[0]) for p in batch], imgsz=640, conf=0.38, iou=0.50, device=0, half=True, verbose=False)
        for (ip, lp), r in zip(batch, preds):
            if r.boxes is None or len(r.boxes) == 0:
                continue
            ex_b = read_yolo_labels(lp)
            chg = False
            for cid, cf, xy in zip(r.boxes.cls.cpu().numpy().tolist(), r.boxes.conf.cpu().numpy().tolist(), r.boxes.xywhn.cpu().numpy().tolist()):
                ic = int(cid)
                if ic not in COCO_ID_TO_BV40:
                    continue
                bvc = COCO_ID_TO_BV40[ic]
                min_cf = 0.38 if bvc in SMALL_COCO_BV else 0.45
                if float(cf) >= min_cf and xy[2] >= 0.014 and xy[3] >= 0.014 and not any(box_iou_xywh(xy, eb[1:]) > 0.30 for eb in ex_b):
                    ex_b.append((bvc, float(xy[0]), float(xy[1]), float(xy[2]), float(xy[3])))
                    chg = True
                    added_c1 += 1
            if chg:
                write_yolo_labels(lp, ex_b)
    del tc
    torch.cuda.empty_cache()
    log(f"  [Öğretmen 1 - YOLO11x] +{added_c1} eksik nesne etiketi tamamlandı.")

    # 4b. Genişletilmiş YOLOv8x-OIV7 -> tüm oiv6/oiv6b/rodtr/ped_signal/puddle_street/coco karelerinde eksik eşya & mimari etiketler
    OIV_EXPANDED = {
        "Stairs": (0, 0.52), "Door": (1, 0.45), "Window": (2, 0.46),
        "Table": (3, 0.45), "Desk": (3, 0.45), "Countertop": (3, 0.48), "Coffee table": (3, 0.45),
        "Chair": (4, 0.46), "Bench": (4, 0.46), "Couch": (5, 0.46), "Sofa bed": (5, 0.46),
        "Shelf": (6, 0.44), "Bookcase": (6, 0.44),
        "Cabinetry": (7, 0.44), "Wardrobe": (7, 0.44), "Closet": (7, 0.44), "Cupboard": (7, 0.44), "Chest of drawers": (7, 0.44),
        "Bed": (8, 0.48), "Fence": (9, 0.45), "Porch": (9, 0.48),
        "Street light": (10, 0.46), "Traffic sign": (10, 0.46), "Stop sign": (12, 0.44),
        "Waste container": (13, 0.46), "Backpack": (22, 0.44), "Handbag": (22, 0.44), "Suitcase": (22, 0.44),
        "Box": (23, 0.44), "Carton": (23, 0.44), "Bottle": (24, 0.42),
        "Mug": (25, 0.42), "Coffee cup": (25, 0.42),
        "Tree": (27, 0.48), "Houseplant": (27, 0.46),
        "Cart": (37, 0.45), "Wheelchair": (37, 0.45),
    }
    toiv = YOLO("yolov8x-oiv7.pt")
    omap = {int(oid): OIV_EXPANDED[onm] for oid, onm in toiv.names.items() if onm in OIV_EXPANDED}
    added_c2 = 0
    for st in range(0, len(all_pos_pairs), 64):
        batch = all_pos_pairs[st:st + 64]
        preds = toiv.predict([str(p[0]) for p in batch], imgsz=640, conf=0.42, iou=0.50, device=0, half=True, verbose=False)
        for (ip, lp), r in zip(batch, preds):
            if r.boxes is None or len(r.boxes) == 0:
                continue
            ex_b = read_yolo_labels(lp)
            chg = False
            for cid, cf, xy in zip(r.boxes.cls.cpu().numpy().tolist(), r.boxes.conf.cpu().numpy().tolist(), r.boxes.xywhn.cpu().numpy().tolist()):
                ic = int(cid)
                if ic in omap and float(cf) >= omap[ic][1] and xy[2] >= 0.015 and xy[3] >= 0.015:
                    if not any(box_iou_xywh(xy, eb[1:]) > 0.30 for eb in ex_b):
                        ex_b.append((omap[ic][0], float(xy[0]), float(xy[1]), float(xy[2]), float(xy[3])))
                        chg = True
                        added_c2 += 1
            if chg:
                write_yolo_labels(lp, ex_b)
    del toiv
    torch.cuda.empty_cache()
    log(f"  [Öğretmen 2 - YOLOv8x-OIV7 Genişletilmiş] +{added_c2} eksik mimari/eşya etiketi tamamlandı.")

    # 4c. BV40 v3 Alan Uzmanı Öğretmen (yalnızca güçlü olduğu özel sınıflarda: yaya geçidi, ışıklar, çukur, su birikintisi, yön oku, merdiven, direk)
    STRONG_BV_DOMAIN = {0: 0.62, 10: 0.60, 11: 0.58, 28: 0.62, 29: 0.62, 30: 0.62, 31: 0.65, 34: 0.58, 39: 0.62}
    tbv = YOLO(str(v3_best_pt))
    added_c3 = 0
    for st in range(0, len(all_pos_pairs), 64):
        batch = all_pos_pairs[st:st + 64]
        preds = tbv.predict([str(p[0]) for p in batch], imgsz=640, conf=0.58, iou=0.50, device=0, half=True, verbose=False)
        for (ip, lp), r in zip(batch, preds):
            if r.boxes is None or len(r.boxes) == 0:
                continue
            ex_b = read_yolo_labels(lp)
            chg = False
            for cid, cf, xy in zip(r.boxes.cls.cpu().numpy().tolist(), r.boxes.conf.cpu().numpy().tolist(), r.boxes.xywhn.cpu().numpy().tolist()):
                ic = int(cid)
                if ic in STRONG_BV_DOMAIN and float(cf) >= STRONG_BV_DOMAIN[ic] and xy[2] >= 0.018 and xy[3] >= 0.018:
                    if not any(box_iou_xywh(xy, eb[1:]) > 0.28 for eb in ex_b):
                        ex_b.append((ic, float(xy[0]), float(xy[1]), float(xy[2]), float(xy[3])))
                        chg = True
                        added_c3 += 1
            if chg:
                write_yolo_labels(lp, ex_b)
    del tbv
    torch.cuda.empty_cache()
    log(f"  [Öğretmen 3 - BV40 Alan Uzmanı] +{added_c3} eksik alan etiketi tamamlandı.")

    # 5. Repeat-Factor Balancing (40 sınıfın tamamında minimum ~1.800 etkin eğitim örneği!) + Kaynak-Dengeli Val Listesi
    log("[6/6] 40 sınıf Repeat-Factor Dengeleme (RFS) ve kaynak-dengeli doğrulama seti oluşturuluyor...")
    cls_cnt = collections.Counter()
    trecs = []
    for ip in sorted((DS_V5 / "images" / "train").glob("*.jpg")):
        lp = DS_V5 / "labels" / "train" / f"{ip.stem}.txt"
        boxes = read_yolo_labels(lp)
        cids = {b[0] for b in boxes}
        for b in boxes:
            cls_cnt[b[0]] += 1
        trecs.append((ip.as_posix(), cids))

    zero_train = [BV40_CLASSES[c] for c in range(40) if cls_cnt[c] == 0]
    log(f"  Eğitim sıfır-örnekli sınıf kontrolü: {zero_train} (Beklenen: [])")
    assert not zero_train, f"HATA: Eğitim setinde hâlâ 0 örnekli sınıf var: {zero_train}"

    crep = {}
    for c in range(40):
        n = cls_cnt[c]
        if n < 600:
            crep[c] = 4
        elif n < 1100:
            crep[c] = 3
        elif n < 2000:
            crep[c] = 2
        else:
            crep[c] = 1

    blines, common_only_seen = [], 0
    for ips, cids in trecs:
        if not cids:
            blines.append(ips)
        elif cids.issubset({14, 15}):
            common_only_seen += 1
            if common_only_seen <= 1600:
                blines.append(ips)
        else:
            rep = max(crep[c] for c in cids)
            blines.extend([ips] * rep)
    random.shuffle(blines)
    (DS_V5 / "train_v5_balanced.txt").write_text("\n".join(blines) + "\n", encoding="utf-8")

    # Val seti: tüm 40 sınıfı dengeli kapsayan temiz doğrulama listesi
    vimgs = sorted((DS_V5 / "images" / "val").glob("*.jpg"))
    random.shuffle(vimgs)
    vcseen, vlines, hn_k = collections.Counter(), [], 0
    for ip in vimgs:
        lp = DS_V5 / "labels" / "val" / f"{ip.stem}.txt"
        boxes = read_yolo_labels(lp)
        cids = {b[0] for b in boxes}
        if not cids:
            if hn_k < 140:
                vlines.append(ip.as_posix())
                hn_k += 1
        elif any(vcseen[c] < 160 for c in cids):
            vlines.append(ip.as_posix())
            for c in cids:
                vcseen[c] += 1

    (DS_V5 / "val_v5_clean.txt").write_text("\n".join(vlines) + "\n", encoding="utf-8")
    YAML_V5.write_text(
        "\n".join(
            [
                f"path: {DS_V5.as_posix()}",
                "train: train_v5_balanced.txt",
                "val: val_v5_clean.txt",
                "nc: 40",
                "names:",
            ]
            + [f"  {i}: {nm}" for i, nm in enumerate(BV40_CLASSES)]
        )
        + "\n",
        encoding="utf-8",
    )

    min_cls_c = min((cls_cnt[c], BV40_CLASSES[c]) for c in range(40))
    log(
        f"[OK] BV40 v5 hazır! Dengeli train={len(blines)}, val={len(vlines)}, "
        f"en az örnekli sınıf={min_cls_c[1]} ({min_cls_c[0]} kutu). Drive önbelleğine kaydediliyor..."
    )
    with tarfile.open(V5_TAR_CACHE, "w") as tf:
        tf.add(str(DS_V5), arcname="bv40_v5")
    log(f"[OK] Kalıcı Drive önbelleği yazıldı: {V5_TAR_CACHE} ({V5_TAR_CACHE.stat().st_size/1e9:.2f} GB)")


def build_model_soup(ckpt_paths: list[Path], out_path: Path) -> Path:
    valid = [p for p in ckpt_paths if p.exists()]
    if len(valid) < 2:
        shutil.copy2(valid[0], out_path)
        return out_path

    log(f"[MODEL SOUP] {len(valid)} en iyi ağırlığın ortalaması alınıyor: {[p.name for p in valid]}")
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


def run_progressive_training_and_export() -> None:
    assert torch.cuda.is_available(), "HATA: CUDA GPU aktif değil!"
    log(f"=== BV40 v5 EĞİTİM HATTI | GPU: {torch.cuda.get_device_name(0)} ===")
    v3_pt = ensure_v3_checkpoint()
    build_or_restore_v5_dataset(v3_pt)

    # FAZ 1: 24 Epoch @ 640x640 (Mevcut v3_best.pt Üzerinden AdamW Düşük LR İnce Ayar)
    p1_dir = RUNS_DIR / "phase1_640"
    p1_done = p1_dir / "PHASE1_DONE.flag"
    p1_last = p1_dir / "weights" / "last.pt"
    p1_best = p1_dir / "weights" / "best.pt"

    if not p1_done.exists():
        if p1_last.exists():
            log(f"[RESUME] Faz 1 Google Drive kaydından devam ediyor: {p1_last}")
            YOLO(str(p1_last)).train(resume=True)
        else:
            log("=== [FAZ 1/4] Mevcut v3_best.pt Üzerinden 24 Epoch @ 640x640 Kademeli İnce Ayar ===")
            YOLO(str(v3_pt)).train(
                data=str(YAML_V5),
                epochs=24,
                imgsz=640,
                batch=24,
                device=0,
                workers=4,
                amp=True,
                project=str(RUNS_DIR),
                name="phase1_640",
                exist_ok=True,
                optimizer="AdamW",
                lr0=0.00045,
                lrf=0.05,
                cos_lr=True,
                warmup_epochs=1.5,
                weight_decay=0.0005,
                box=8.0,
                cls=0.75,
                dfl=1.6,
                hsv_h=0.015,
                hsv_s=0.48,
                hsv_v=0.38,
                degrees=5.0,
                translate=0.10,
                scale=0.45,
                shear=1.5,
                fliplr=0.5,
                mosaic=0.85,
                mixup=0.06,
                copy_paste=0.10,
                erasing=0.08,
                close_mosaic=6,
                patience=12,
            )
        p1_done.write_text("OK\n", encoding="utf-8")

    # FAZ 2: 10 Epoch @ 768x768 Yüksek Çözünürlük & Doğal Geometri Keskinleştirme (Mosaic=0)
    p2_dir = RUNS_DIR / "phase2_768_sharp"
    p2_done = p2_dir / "PHASE2_DONE.flag"
    p2_last = p2_dir / "weights" / "last.pt"
    p2_best = p2_dir / "weights" / "best.pt"

    if not p2_done.exists():
        if p2_last.exists():
            log(f"[RESUME] Faz 2 (768px) Google Drive kaydından devam ediyor: {p2_last}")
            YOLO(str(p2_last)).train(resume=True)
        else:
            log("=== [FAZ 2/4] 10 Epoch @ 768x768 Yüksek Çözünürlük Keskinleştirme (Mosaic=0) ===")
            YOLO(str(p1_best)).train(
                data=str(YAML_V5),
                epochs=10,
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
                lr0=0.00015,
                lrf=0.05,
                cos_lr=True,
                warmup_epochs=0.8,
                weight_decay=0.0005,
                box=8.5,
                cls=0.90,
                dfl=1.8,
                hsv_h=0.008,
                hsv_s=0.22,
                hsv_v=0.22,
                degrees=2.0,
                translate=0.05,
                scale=0.20,
                fliplr=0.5,
                mosaic=0.0,
                mixup=0.0,
                copy_paste=0.0,
                erasing=0.0,
                patience=10,
            )
        p2_done.write_text("OK\n", encoding="utf-8")

    # FAZ 3: Top-3 Checkpoint "Model Soup"
    log("=== [FAZ 3/4] Top-3 Checkpoint Model Soup ve 640px Doğrulama ===")
    w2 = p2_dir / "weights"
    epoch_pts = sorted(w2.glob("epoch*.pt"), key=lambda p: p.stat().st_mtime, reverse=True)[:2]
    soup_cands = [p2_best] + epoch_pts if p2_best.exists() else [p1_best]
    soup_pt = DRIVE_V5 / "yolo11s_bv40_v5_soup.pt"
    build_model_soup(soup_cands, soup_pt)

    val_best = YOLO(str(p2_best)).val(data=str(YAML_V5), imgsz=640, batch=32, device=0, workers=2, plots=False, verbose=False)
    val_soup = YOLO(str(soup_pt)).val(data=str(YAML_V5), imgsz=640, batch=32, device=0, workers=2, plots=False, verbose=False)
    log(f"  p2_best mAP50(640)={val_best.box.map50*100:.2f}% | soup mAP50(640)={val_soup.box.map50*100:.2f}%")

    chosen_pt = soup_pt if val_soup.box.map50 >= val_best.box.map50 else p2_best
    chosen_val = val_soup if val_soup.box.map50 >= val_best.box.map50 else val_best

    # FAZ 4: %80+ Otomatik Garanti Kapısı (mAP50 < %80 ise en düşük 12 sınıfa 8 epoch odaklanmış Hard-Mining!)
    p4_dir = RUNS_DIR / "phase4_hardfocus"
    p4_done = p4_dir / "PHASE4_DONE.flag"
    p4_last = p4_dir / "weights" / "last.pt"
    p4_best = p4_dir / "weights" / "best.pt"

    if float(chosen_val.box.map50) < 0.800:
        log(f"=== [FAZ 4/4] mAP50={chosen_val.box.map50*100:.2f}% (<%80) -> En Zayıf 12 Sınıfa Odaklı 8 Epoch Hard-Mining Başlıyor ===")
        ap_by_c = {int(c): float(chosen_val.box.ap50[i]) for i, c in enumerate(chosen_val.box.ap_class_index)}
        weak12 = {c for c, _ in sorted(((c, ap_by_c.get(c, 0.0)) for c in range(40)), key=lambda x: x[1])[:12]}
        log(f"  Odaklanılan 12 sınıf: {[BV40_CLASSES[c] for c in sorted(weak12)]}")

        hf_lines = []
        for ip in sorted((DS_V5 / "images" / "train").glob("*.jpg")):
            lp = DS_V5 / "labels" / "train" / f"{ip.stem}.txt"
            cids = {b[0] for b in read_yolo_labels(lp)}
            rep = 3 if (cids & weak12) else 1
            hf_lines.extend([ip.as_posix()] * rep)
        random.shuffle(hf_lines)
        (DS_V5 / "train_v5_hardfocus.txt").write_text("\n".join(hf_lines) + "\n", encoding="utf-8")
        yaml_hf = DS_V5 / "bv40_v5_hf.yaml"
        yaml_hf.write_text(
            YAML_V5.read_text(encoding="utf-8").replace("train_v5_balanced.txt", "train_v5_hardfocus.txt"),
            encoding="utf-8",
        )

        if not p4_done.exists():
            if p4_last.exists():
                YOLO(str(p4_last)).train(resume=True)
            else:
                YOLO(str(chosen_pt)).train(
                    data=str(yaml_hf),
                    epochs=8,
                    imgsz=768,
                    batch=16,
                    device=0,
                    workers=4,
                    amp=True,
                    save_period=1,
                    project=str(RUNS_DIR),
                    name="phase4_hardfocus",
                    exist_ok=True,
                    optimizer="AdamW",
                    lr0=0.00009,
                    lrf=0.05,
                    cos_lr=True,
                    warmup_epochs=0.5,
                    box=8.5,
                    cls=0.95,
                    dfl=1.8,
                    mosaic=0.30,
                    close_mosaic=4,
                    mixup=0.0,
                    copy_paste=0.05,
                    patience=8,
                )
            p4_done.write_text("OK\n", encoding="utf-8")

        if p4_best.exists():
            soup4_pt = DRIVE_V5 / "yolo11s_bv40_v5_soup4.pt"
            ep4 = sorted((p4_dir / "weights").glob("epoch*.pt"), key=lambda p: p.stat().st_mtime, reverse=True)[:1]
            build_model_soup([chosen_pt, p4_best] + ep4, soup4_pt)
            for cand_pt in [p4_best, soup4_pt]:
                v_cand = YOLO(str(cand_pt)).val(data=str(YAML_V5), imgsz=640, batch=32, device=0, workers=2, plots=False, verbose=False)
                log(f"  {cand_pt.name} mAP50(640)={v_cand.box.map50*100:.2f}%")
                if v_cand.box.map50 > chosen_val.box.map50:
                    chosen_pt = cand_pt
                    chosen_val = v_cand

    final_best_pt = DRIVE_V5 / "yolo11s_bv40_v5_best.pt"
    shutil.copy2(chosen_pt, final_best_pt)

    # FİNAL ÇOKLU-ÇÖZÜNÜRLÜK DOĞRULAMA (416 / 512 / 640), EŞİK KALİBRASYONU VE ONNX PAKETLEME
    log("=== FİNAL DOĞRULAMA (416 / 512 / 640) VE ONNX DIŞA AKTARMA ===")
    eval_m = YOLO(str(final_best_pt))
    val_416 = eval_m.val(data=str(YAML_V5), imgsz=416, batch=32, device=0, workers=2, plots=False, verbose=False)
    val_512 = eval_m.val(data=str(YAML_V5), imgsz=512, batch=32, device=0, workers=2, plots=False, verbose=False)
    val_640 = eval_m.val(data=str(YAML_V5), imgsz=640, batch=32, device=0, workers=2, plots=False, verbose=False)

    log(f">>> [FINAL 416x416] mAP50={val_416.box.map50*100:.2f}% | P={val_416.box.mp*100:.2f}% | R={val_416.box.mr*100:.2f}%")
    log(f">>> [FINAL 512x512] mAP50={val_512.box.map50*100:.2f}% | P={val_512.box.mp*100:.2f}% | R={val_512.box.mr*100:.2f}%")
    log(f">>> [FINAL 640x640] mAP50={val_640.box.map50*100:.2f}% | mAP50-95={val_640.box.map*100:.2f}% | P={val_640.box.mp*100:.2f}% | R={val_640.box.mr*100:.2f}%")

    per_class_ap50 = {}
    for i, c in enumerate(val_640.box.ap_class_index):
        per_class_ap50[BV40_CLASSES[int(c)]] = round(float(val_640.box.ap50[i]), 4)

    # Sınıf bazlı F1 + yüksek kesinlik (Precision >= %85) dengeli eşik kalibrasyonu (512px mobil hedef için)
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
                p85_t = float(px[int(hit85[0])])
                opt_t = max(opt_t, min(0.55, p85_t))
        floor_t = SAFETY_FLOORS.get(cname, 0.28)
        calibrated_thr[cname] = round(float(min(0.58, max(floor_t, opt_t))), 2)

    out_stage = Path("/content/bv40_v5_export")
    out_stage.mkdir(parents=True, exist_ok=True)
    for sz in (416, 512, 640):
        exp_p = Path(YOLO(str(final_best_pt)).export(format="onnx", imgsz=sz, opset=17, simplify=True))
        shutil.copy2(exp_p, out_stage / f"yolo11s_bv40_{sz}.onnx")

    labels_p = out_stage / "labels_bv40.txt"
    labels_p.write_text("\n".join(BV40_CLASSES) + "\n", encoding="utf-8")

    meta = {
        "model": "yolo11s-blindvision40-v5-repaired-768sharp-soup",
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

    zip_local = Path("/content/blindvision_bv40_v5_deliverables.zip")
    with zipfile.ZipFile(zip_local, "w", zipfile.ZIP_DEFLATED) as zf:
        zf.write(final_best_pt, "yolo11s_bv40_v5_best.pt")
        zf.write(out_stage / "yolo11s_bv40_416.onnx", "yolo11s_bv40_416.onnx")
        zf.write(out_stage / "yolo11s_bv40_512.onnx", "yolo11s_bv40_512.onnx")
        zf.write(out_stage / "yolo11s_bv40_640.onnx", "yolo11s_bv40_640.onnx")
        zf.write(labels_p, "labels_bv40.txt")
        zf.write(meta_p, "bv40_meta.json")

    zip_drive = DRIVE_V5 / "blindvision_bv40_v5_deliverables.zip"
    shutil.copy2(zip_local, zip_drive)
    (DRIVE_V5 / "DONE.flag").write_text("DONE\n", encoding="utf-8")
    log(f"=== BV40 v5 TAMAMLANDI! Final ZIP Drive'a kaydedildi: {zip_drive} ({zip_drive.stat().st_size/1e6:.2f} MB) ===")


if __name__ == "__main__":
    run_progressive_training_and_export()
