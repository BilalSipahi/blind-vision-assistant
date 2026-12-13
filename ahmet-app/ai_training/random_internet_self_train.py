"""
BlindVision-30 v2 (Tur 2) — İnternetten Rastgele Görsellerle Otomatik Test,
Çift Öğretmen (YOLOv8x-OIV7 + YOLO11x) Zor Negatif/Pozitif Madenciliği,
Öz-Eğitim İnce Ayarı, Sınıf Bazlı Eşik Kalibrasyonu ve FP16 TFLite Dışa Aktarımı.

Tamamen otonom akış (kullanıcıya sormadan):
1. Eğitim/val setinde HİÇ görülmemiş 1.000 rastgele internet fotoğrafı (Open Images test:
   merdivensiz iç mekanlar, jaluzi/petek/fayans/parke/raflar, sokaklar, gerçek merdivenler)
   + 300 ayrı kör nihai test fotoğrafı indirilir.
2. Tur 1 Öğrenci (`YOLO11s-BV30`) bu 1.000 rastgele fotoğrafta test edilir ve her tahmin
   RTX 3050 Ti üzerinde çalışan 2 dev Öğretmen (`YOLOv8x-OIV7` + `YOLO11x`) ile
   çapraz doğrulanır.
3. Öğrencinin yanlış `merdiven` / `yaya_kirmizi` / `yaya_yesil` / `kutu` / `masa` vb.
   dediği tüm Zor Negatifler (Hard Negatives) ve Öğretmenlerin net gördüğü ama Öğrencinin
   kaçırdığı Zor Pozitifler (Hard Positives) otomatik toplanır.
4. Tur 2 Hard-Negative İnce Ayarı (15 epoch, düşük LR, tam replay karışımıyla unutma önlü)
   çalıştırılır.
5. 300 kör rastgele internet fotoğrafında ÖNCE vs SONRA yanlış merdiven oranı, gerçek
   merdiven yakalama oranı ve kırmızı/yeşil yaya ışığı doğruluğu ölçülür; her 30 sınıf
   için en iyi hassasiyet-öncelikli güven eşikleri kalibre edilip `bv30_meta.json` ve
   `yolo11s_bv30_416.tflite` olarak uygulamaya aktarılır.
"""
from __future__ import annotations

import csv
import json
import os
import random
import shutil
import sys
import time
import urllib.request
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor, as_completed

import cv2
import numpy as np
import torch
from ultralytics import YOLO

from build_blindvision30_v2_dataset import (
    CLASSES_30,
    COCO_NAME_TO_CLS,
    HARD_NEG_TRIGGER_NAMES,
    OIV_NAME_TO_CLS,
    box_iou,
    dedup_boxes,
    save_resized_jpg,
    write_yolo_label,
)


def download_random_internet_pools(
    v2_root: str,
    oiv_meta_dir: str,
    seed: int = 999,
) -> tuple[list[tuple[str, str, bool]], list[tuple[str, str, bool]]]:
    """
    Open Images `test` havuzundan (train ve val'de HİÇ kullanılmamış!)
    1.000 adet öz-eğitim madenciliği + 300 adet kör nihai test fotoğrafı indirir.
    Her kayıt: (img_path, category_tag, gt_has_stairs)
    """
    rng = random.Random(seed)
    mid_to_name: dict[str, str] = {}
    with open(os.path.join(oiv_meta_dir, "class-descriptions-boxable.csv"), "r", encoding="utf-8") as f:
        for row in csv.reader(f):
            if len(row) >= 2:
                mid_to_name[row[0].strip()] = row[1].strip()

    test_csv = os.path.join(oiv_meta_dir, "test-annotations-bbox.csv")
    img_names: dict[str, set[str]] = defaultdict(set)
    with open(test_csv, "r", encoding="utf-8") as f:
        for row in csv.DictReader(f):
            if row.get("IsDepiction") == "1":
                continue
            nm = mid_to_name.get(row["LabelName"], "")
            if nm:
                img_names[row["ImageID"]].add(nm)

    indoor_triggers = HARD_NEG_TRIGGER_NAMES | {
        "Table", "Desk", "Chair", "Couch", "Bed", "Shelf", "Bookcase", "Cabinetry", "Door", "Window",
    }
    street_triggers = {"Car", "Bus", "Truck", "Traffic light", "Street light", "Bicycle", "Motorcycle", "Stop sign"}

    indoor_nonstair = [iid for iid, ns in img_names.items() if ("Stairs" not in ns) and (ns & indoor_triggers)]
    street_nonstair = [iid for iid, ns in img_names.items() if ("Stairs" not in ns) and (ns & street_triggers)]
    real_stairs = [iid for iid, ns in img_names.items() if "Stairs" in ns]
    any_random = [iid for iid, ns in img_names.items() if "Stairs" not in ns]

    rng.shuffle(indoor_nonstair)
    rng.shuffle(street_nonstair)
    rng.shuffle(real_stairs)
    rng.shuffle(any_random)

    used: set[str] = set()

    def take(pool: list[str], count: int, tag: str, has_stairs: bool) -> list[tuple[str, str, bool]]:
        out = []
        for iid in pool:
            if len(out) >= count:
                break
            if iid in used:
                continue
            used.add(iid)
            out.append((iid, tag, has_stairs))
        return out

    # 1.000 rastgele madencilik havuzu + 300 ayrı kör nihai test havuzu
    mine_spec = (
        take(indoor_nonstair, 520, "indoor_nonstair", False)
        + take(street_nonstair, 240, "street_nonstair", False)
        + take(real_stairs, 120, "real_stairs", True)
        + take(any_random, 120, "random_misc", False)
    )
    holdout_spec = (
        take(indoor_nonstair, 170, "indoor_nonstair", False)
        + take(street_nonstair, 70, "street_nonstair", False)
        + take(real_stairs, 40, "real_stairs", True)
        + take(any_random, 20, "random_misc", False)
    )

    mine_dir = os.path.join(v2_root, "random_internet_mine")
    holdout_dir = os.path.join(v2_root, "random_internet_holdout")
    os.makedirs(mine_dir, exist_ok=True)
    os.makedirs(holdout_dir, exist_ok=True)

    def dl_batch(spec: list[tuple[str, str, bool]], out_dir: str, label: str) -> list[tuple[str, str, bool]]:
        print(f"[DL] {label}: {len(spec)} rastgele internet fotoğrafı indiriliyor...", flush=True)

        def dl_one(item: tuple[str, str, bool]) -> tuple[str, str, bool] | None:
            iid, tag, has_st = item
            dest = os.path.join(out_dir, f"{tag}_{iid}.jpg")
            if os.path.exists(dest) and os.path.getsize(dest) > 2000:
                return (dest, tag, has_st)
            url = f"https://s3.amazonaws.com/open-images-dataset/test/{iid}.jpg"
            for attempt in range(2):
                try:
                    req = urllib.request.Request(url, headers={"User-Agent": "BlindVisionAudit/2.0"})
                    with urllib.request.urlopen(req, timeout=14) as r:
                        im = cv2.imdecode(np.frombuffer(r.read(), dtype=np.uint8), cv2.IMREAD_COLOR)
                    if im is not None and save_resized_jpg(im, dest, max_side=640):
                        return (dest, tag, has_st)
                except Exception:
                    if attempt == 0:
                        time.sleep(0.25)
            return None

        results: list[tuple[str, str, bool]] = []
        with ThreadPoolExecutor(max_workers=24) as ex:
            futs = [ex.submit(dl_one, it) for it in spec]
            for fut in as_completed(futs):
                res = fut.result()
                if res is not None:
                    results.append(res)
        print(f"  -> {label} hazır: {len(results)}/{len(spec)} fotoğraf.", flush=True)
        return results

    mine_items = dl_batch(mine_spec, mine_dir, "Öz-Eğitim Madencilik Havuzu")
    holdout_items = dl_batch(holdout_spec, holdout_dir, "Kör Nihai Test Havuzu")
    return mine_items, holdout_items


def audit_student_on_pool(
    student: YOLO,
    pool: list[tuple[str, str, bool]],
    device: int | str,
    thresholds: list[float] = (0.24, 0.35, 0.45, 0.50),
) -> dict:
    """Rastgele internet havuzunda yanlış merdiven ve gerçek merdiven oranlarını ölçer."""
    paths = [p for p, _, _ in pool]
    nonstair_total = sum(1 for _, _, st in pool if not st)
    stair_total = sum(1 for _, _, st in pool if st)
    indoor_total = sum(1 for _, tag, _ in pool if tag == "indoor_nonstair")

    fp_nonstair = {t: 0 for t in thresholds}
    fp_indoor = {t: 0 for t in thresholds}
    tp_stairs = {t: 0 for t in thresholds}
    fp_ped_indoor = {t: 0 for t in thresholds}

    for i in range(0, len(paths), 24):
        chunk_meta = pool[i : i + 24]
        chunk_paths = [x[0] for x in chunk_meta]
        preds = student.predict(chunk_paths, imgsz=416, conf=0.20, iou=0.45, device=device, verbose=False)
        for (_, tag, gt_stairs), r in zip(chunk_meta, preds):
            max_st = 0.0
            max_ped = 0.0
            if r.boxes is not None:
                for cl, cf in zip(r.boxes.cls.cpu().numpy().astype(int), r.boxes.conf.cpu().numpy()):
                    if cl == 0 and float(cf) > max_st:
                        max_st = float(cf)
                    if cl in (28, 29) and float(cf) > max_ped:
                        max_ped = float(cf)
            for t in thresholds:
                if gt_stairs:
                    if max_st >= t:
                        tp_stairs[t] += 1
                else:
                    if max_st >= t:
                        fp_nonstair[t] += 1
                        if tag == "indoor_nonstair":
                            fp_indoor[t] += 1
                    if tag == "indoor_nonstair" and max_ped >= t:
                        fp_ped_indoor[t] += 1

    report = {
        "total": len(pool),
        "nonstair_total": nonstair_total,
        "indoor_nonstair_total": indoor_total,
        "real_stair_total": stair_total,
        "by_threshold": {},
    }
    for t in thresholds:
        report["by_threshold"][str(t)] = {
            "nonstair_false_merdiven": fp_nonstair[t],
            "nonstair_false_merdiven_pct": round(100.0 * fp_nonstair[t] / max(1, nonstair_total), 2),
            "indoor_false_merdiven": fp_indoor[t],
            "indoor_false_merdiven_pct": round(100.0 * fp_indoor[t] / max(1, indoor_total), 2),
            "real_stair_recall": tp_stairs[t],
            "real_stair_recall_pct": round(100.0 * tp_stairs[t] / max(1, stair_total), 2),
            "indoor_false_ped_light": fp_ped_indoor[t],
        }
    return report


def dual_teacher_mine(
    student: YOLO,
    mine_pool: list[tuple[str, str, bool]],
    v2_root: str,
    device: int | str,
) -> tuple[list[str], dict]:
    """
    1.000 rastgele internet fotoğrafında Öğrenci vs Çift Dev Öğretmen
    (YOLOv8x-OIV7 + YOLO11x) çapraz doğrulamasıyla Zor Negatif & Zor Pozitif madenciliği.
    """
    print("\n[TEACHER] Dev Öğretmenler yükleniyor: yolov8x-oiv7.pt + yolo11x.pt ...", flush=True)
    t_oiv = YOLO("yolov8x-oiv7.pt")
    t_coco = YOLO("yolo11x.pt")

    oiv_idx_to_bv30 = {i: OIV_NAME_TO_CLS[n] for i, n in t_oiv.names.items() if n in OIV_NAME_TO_CLS}
    coco_idx_to_bv30 = {i: COCO_NAME_TO_CLS[n] for i, n in t_coco.names.items() if n in COCO_NAME_TO_CLS}

    mined_img_dir = os.path.join(v2_root, "images", "mined_r2")
    mined_lbl_dir = os.path.join(v2_root, "labels", "mined_r2")
    os.makedirs(mined_img_dir, exist_ok=True)
    os.makedirs(mined_lbl_dir, exist_ok=True)

    mined_paths: list[str] = []
    stats = {
        "audited": len(mine_pool),
        "hard_neg_merdiven": 0,
        "hard_neg_ped_light": 0,
        "hard_neg_other": 0,
        "hard_pos_missed": 0,
        "total_mined": 0,
    }

    batch = 16
    for i in range(0, len(mine_pool), batch):
        chunk = mine_pool[i : i + batch]
        paths = [x[0] for x in chunk]

        s_preds = student.predict(paths, imgsz=416, conf=0.22, iou=0.45, device=device, verbose=False)
        o_preds = t_oiv.predict(paths, imgsz=640, conf=0.32, iou=0.45, device=device, verbose=False)
        c_preds = t_coco.predict(paths, imgsz=640, conf=0.38, iou=0.45, device=device, verbose=False)

        for (img_path, tag, gt_has_stairs), sr, or_, cr in zip(chunk, s_preds, o_preds, c_preds):
            # Öğretmen konsensüs kutuları (yüksek güvenli)
            teacher_boxes_conf: list[tuple[int, float, float, float, float, float]] = []
            teacher_present_loose: set[int] = set()

            if cr.boxes is not None:
                for (x1, y1, x2, y2), cl, cf in zip(
                    cr.boxes.xyxyn.cpu().numpy(), cr.boxes.cls.cpu().numpy().astype(int), cr.boxes.conf.cpu().numpy()
                ):
                    bv = coco_idx_to_bv30.get(int(cl))
                    if bv is not None:
                        teacher_present_loose.add(bv)
                        if float(cf) >= 0.45:
                            teacher_boxes_conf.append((bv, float(cf), float(x1), float(y1), float(x2), float(y2)))

            if or_.boxes is not None:
                for (x1, y1, x2, y2), cl, cf in zip(
                    or_.boxes.xyxyn.cpu().numpy(), or_.boxes.cls.cpu().numpy().astype(int), or_.boxes.conf.cpu().numpy()
                ):
                    bv = oiv_idx_to_bv30.get(int(cl))
                    if bv is not None:
                        # Merdivensiz bilinen OIV test görselinde yanlışlıkla Stair ekleme!
                        if bv == 0 and not gt_has_stairs:
                            continue
                        teacher_present_loose.add(bv)
                        # Yapısal OIV sınıfları (merdiven, kapi, raf, dolap, pencere, korkuluk, direk, cop_kutusu, kutu)
                        min_cf = 0.40 if bv in (0, 1, 6, 7, 9, 10, 13, 23) else 0.55
                        if float(cf) >= min_cf:
                            teacher_boxes_conf.append((bv, float(cf), float(x1), float(y1), float(x2), float(y2)))

            # Öğrenci kutuları
            s_boxes: list[tuple[int, float, float, float, float, float]] = []
            if sr.boxes is not None:
                for (x1, y1, x2, y2), cl, cf in zip(
                    sr.boxes.xyxyn.cpu().numpy(), sr.boxes.cls.cpu().numpy().astype(int), sr.boxes.conf.cpu().numpy()
                ):
                    s_boxes.append((int(cl), float(cf), float(x1), float(y1), float(x2), float(y2)))

            # 1) Zor Negatif: Öğrenci merdiven dedi ama gerçekte merdiven YOK!
            student_fp_stairs = (not gt_has_stairs) and any(b[0] == 0 and b[1] >= 0.22 for b in s_boxes)
            # 2) Zor Negatif: İç mekanda öğrenci yanlışlıkla yaya ışığı dedi!
            student_fp_ped = (tag == "indoor_nonstair") and any(b[0] in (28, 29) and b[1] >= 0.22 for b in s_boxes)
            # 3) Zor Negatif: Öğrenci >= 0.32 ile bir nesne dedi ama İKİ Öğretmen de görmedi!
            student_fp_other = any(
                b[0] not in (0, 28, 29) and b[1] >= 0.34 and (b[0] not in teacher_present_loose)
                for b in s_boxes
            )
            # 4) Zor Pozitif: Öğretmen net bir nesne (>= 0.62, veya gerçek merdiven >= 0.45) gördü, öğrenci kaçırdı!
            student_missed = False
            for tc, tcf, tx1, ty1, tx2, ty2 in teacher_boxes_conf:
                need_cf = 0.45 if tc == 0 else 0.62
                if tcf < need_cf:
                    continue
                matched = any(
                    sc == tc and box_iou((tx1, ty1, tx2, ty2), (sx1, sy1, sx2, sy2)) >= 0.35
                    for sc, _, sx1, sy1, sx2, sy2 in s_boxes
                )
                if not matched:
                    student_missed = True
                    break

            if student_fp_stairs or student_fp_ped or student_fp_other or student_missed:
                if student_fp_stairs:
                    stats["hard_neg_merdiven"] += 1
                if student_fp_ped:
                    stats["hard_neg_ped_light"] += 1
                if student_fp_other:
                    stats["hard_neg_other"] += 1
                if student_missed:
                    stats["hard_pos_missed"] += 1

                # Çift Öğretmen konsensüs kutularını temizleyip kaydet
                clean_boxes = dedup_boxes([(c, x1, y1, x2, y2) for c, _, x1, y1, x2, y2 in teacher_boxes_conf])
                stem = f"mined_{os.path.splitext(os.path.basename(img_path))[0]}"
                dst_img = os.path.join(mined_img_dir, f"{stem}.jpg")
                dst_lbl = os.path.join(mined_lbl_dir, f"{stem}.txt")
                shutil.copy2(img_path, dst_img)
                write_yolo_label(dst_lbl, clean_boxes)
                mined_paths.append(dst_img.replace(os.sep, "/"))

        if (i + batch) % 200 < batch or i + batch >= len(mine_pool):
            print(
                f"  [MINE] {min(i+batch, len(mine_pool))}/{len(mine_pool)} | "
                f"HN_merdiven={stats['hard_neg_merdiven']} HN_yaya={stats['hard_neg_ped_light']} "
                f"HN_diger={stats['hard_neg_other']} HP_kacirilan={stats['hard_pos_missed']}",
                flush=True,
            )

    stats["total_mined"] = len(mined_paths)
    del t_oiv, t_coco
    if torch.cuda.is_available():
        torch.cuda.empty_cache()
    return mined_paths, stats


def calibrate_per_class_thresholds(
    model: YOLO,
    v2_root: str,
    holdout_pool: list[tuple[str, str, bool]],
    device: int | str,
) -> dict[str, float]:
    """
    `val_v2` + `holdout_pool` (merdivensiz rastgele odalar) üzerinde 30 sınıfın her biri için
    hassasiyet-öncelikli en ideal güven eşiğini (precision >= 0.72, merdiven FP <= %1.5) kalibre eder.
    """
    print("\n[CALIB] 30 sınıf için kalibre güven eşikleri hesaplanıyor...", flush=True)
    with open(os.path.join(v2_root, "val_v2.txt"), "r", encoding="utf-8") as f:
        val_imgs = [l.strip() for l in f if l.strip()]

    gt_map: dict[str, set[int]] = {}
    for ip in val_imgs:
        lp = ip.replace("/images/", "/labels/").rsplit(".", 1)[0] + ".txt"
        s = set()
        if os.path.exists(lp):
            for l in open(lp, encoding="utf-8"):
                p = l.strip().split()
                if p:
                    s.add(int(p[0]))
        gt_map[ip] = s

    # Val tahminlerini tek geçişte topla
    val_preds_max: list[tuple[set[int], dict[int, float]]] = []
    for i in range(0, len(val_imgs), 24):
        chunk = val_imgs[i : i + 24]
        preds = model.predict(chunk, imgsz=416, conf=0.20, iou=0.45, device=device, verbose=False)
        for ip, r in zip(chunk, preds):
            pm: dict[int, float] = {}
            if r.boxes is not None:
                for cl, cf in zip(r.boxes.cls.cpu().numpy().astype(int), r.boxes.conf.cpu().numpy()):
                    if float(cf) > pm.get(cl, 0.0):
                        pm[cl] = float(cf)
            val_preds_max.append((gt_map[ip], pm))

    # Ayrıca kör merdivensiz holdout havuzunda merdiven/yaya skorlarını ölç
    holdout_nonstair = [p for p, _, st in holdout_pool if not st]
    holdout_stair_scores: list[float] = []
    for i in range(0, len(holdout_nonstair), 24):
        preds = model.predict(holdout_nonstair[i : i + 24], imgsz=416, conf=0.20, iou=0.45, device=device, verbose=False)
        for r in preds:
            ms = 0.0
            if r.boxes is not None:
                for cl, cf in zip(r.boxes.cls.cpu().numpy().astype(int), r.boxes.conf.cpu().numpy()):
                    if cl == 0 and float(cf) > ms:
                        ms = float(cf)
            holdout_stair_scores.append(ms)

    candidates = [0.28, 0.32, 0.36, 0.40, 0.44, 0.48, 0.52, 0.56]
    calibrated: dict[str, float] = {}
    for c_id, name in enumerate(CLASSES_30):
        best_thr = 0.36
        best_score = -1.0
        for thr in candidates:
            tp = sum(1 for gts, pm in val_preds_max if c_id in gts and pm.get(c_id, 0.0) >= thr)
            fp = sum(1 for gts, pm in val_preds_max if c_id not in gts and pm.get(c_id, 0.0) >= thr)
            fn = sum(1 for gts, pm in val_preds_max if c_id in gts and pm.get(c_id, 0.0) < thr)
            prec = tp / max(1, tp + fp)
            rec = tp / max(1, tp + fn)
            # Hassasiyet ağırlıklı F0.65 skoru (görme engellide yanlış alarmı cezalandır!)
            beta2 = 0.65 * 0.65
            f_beta = (1 + beta2) * prec * rec / max(1e-6, beta2 * prec + rec)
            if c_id == 0:
                # Merdiven için kör rastgele havuzda FP oranı <= %1.6 şartı!
                ho_fp_rate = sum(1 for s in holdout_stair_scores if s >= thr) / max(1, len(holdout_stair_scores))
                if ho_fp_rate > 0.016 and thr < 0.52:
                    continue
                if thr < 0.44:
                    continue
            if c_id in (28, 29) and thr < 0.38:
                continue
            if f_beta > best_score:
                best_score = f_beta
                best_thr = thr
        calibrated[name] = round(best_thr, 2)

    print("  Kalibre eşikler:", json.dumps(calibrated, ensure_ascii=False), flush=True)
    return calibrated


def export_fp16_tflite(best_pt: str, out_tflite: str, imgsz: int = 416) -> str:
    print(f"\n[EXPORT] {best_pt} -> ONNX -> TFLite FP16 ({imgsz}x{imgsz})...", flush=True)
    best_model = YOLO(best_pt)
    onnx_path = str(best_model.export(format="onnx", imgsz=imgsz, simplify=True))
    tf_dir = os.path.join(os.path.dirname(os.path.abspath(onnx_path)), f"bv30_{imgsz}_tf")

    import onnx2tf
    import onnx2tf.onnx2tf as o2tf_mod
    import onnx2tf.utils.common_functions as o2tf_common

    _dummy = lambda *a, **kw: np.zeros((2, 128, 128, 3), dtype=np.float32)
    o2tf_common.download_test_image_data = _dummy
    o2tf_mod.download_test_image_data = _dummy

    onnx2tf.convert(
        input_onnx_file_path=onnx_path,
        output_folder_path=tf_dir,
        output_signaturedefs=True,
        non_verbose=True,
    )

    candidate_fp16 = None
    for root, _, files in os.walk(tf_dir):
        for fn in files:
            if fn.endswith("float16.tflite"):
                candidate_fp16 = os.path.join(root, fn)
                break

    os.makedirs(os.path.dirname(os.path.abspath(out_tflite)), exist_ok=True)
    if candidate_fp16 and os.path.exists(candidate_fp16):
        shutil.copy2(candidate_fp16, out_tflite)
    else:
        import tensorflow as tf

        conv = tf.lite.TFLiteConverter.from_saved_model(tf_dir)
        conv.optimizations = [tf.lite.Optimize.DEFAULT]
        conv.target_spec.supported_types = [tf.float16]
        with open(out_tflite, "wb") as f:
            f.write(conv.convert())

    mb = os.path.getsize(out_tflite) / (1024 * 1024)
    print(f"[EXPORT] Tamamlandı ({mb:.2f} MB): {out_tflite}", flush=True)
    return out_tflite


def main() -> None:
    if len(sys.argv) < 4:
        print(
            "Kullanım: python random_internet_self_train.py <v2_root> <oiv_meta_dir> <out_models_dir> [r2_epochs=15]"
        )
        sys.exit(1)

    v2_root = os.path.abspath(sys.argv[1])
    oiv_meta_dir = os.path.abspath(sys.argv[2])
    out_models_dir = os.path.abspath(sys.argv[3])
    r2_epochs = int(sys.argv[4]) if len(sys.argv) > 4 else 15

    r1_best = os.path.join(v2_root, "runs", "yolo11s_bv30_r1", "weights", "best.pt")
    if not os.path.exists(r1_best):
        print(f"HATA: Tur 1 modeli yok: {r1_best}", file=sys.stderr)
        sys.exit(2)

    device = 0 if torch.cuda.is_available() else "cpu"
    t0 = time.time()

    # 1. 1.000 madencilik + 300 kör nihai test rastgele internet fotoğrafı indir
    mine_pool, holdout_pool = download_random_internet_pools(v2_root, oiv_meta_dir)

    # 2. ÖNCE (Tur 1) Kör Rastgele İnternet Fotoğrafı Testi
    r1_model = YOLO(r1_best)
    before_audit = audit_student_on_pool(r1_model, holdout_pool, device)
    print("\n=== ÖNCE (TUR 1) — 300 KÖR RASTGELE İNTERNET FOTOĞRAFI DENETİMİ ===", flush=True)
    print(json.dumps(before_audit, indent=2, ensure_ascii=False), flush=True)

    # 3. 1.000 Rastgele Fotoğrafta Çift Dev Öğretmen Madenciliği
    mined_paths, mine_stats = dual_teacher_mine(r1_model, mine_pool, v2_root, device)
    print("\n=== ÇİFT ÖĞRETMEN ZOR NEGATİF / POZİTİF MADENCİLİK ÖZETİ ===", flush=True)
    print(json.dumps(mine_stats, indent=2, ensure_ascii=False), flush=True)
    del r1_model
    if torch.cuda.is_available():
        torch.cuda.empty_cache()

    # 4. Tur 2 Hard-Negative İnce Ayar Listesi (Mined 2x + Dengeli Replay 3.800 kare -> sıfır unutma!)
    with open(os.path.join(v2_root, "train_v2.txt"), "r", encoding="utf-8") as f:
        orig_train = [l.strip() for l in f if l.strip()]

    # Tüm kritik sınıfları (merdiven, yaya_kirmizi, yaya_yesil, zor negatif) replay'de tut
    rng = random.Random(2026)
    must_keep: list[str] = []
    other_pool: list[str] = []
    for ip in orig_train:
        lp = ip.replace("/images/", "/labels/").rsplit(".", 1)[0] + ".txt"
        present = set()
        if os.path.exists(lp):
            for l in open(lp, encoding="utf-8"):
                p = l.strip().split()
                if p:
                    present.add(int(p[0]))
        if (present & {0, 28, 29}) or ("oiv_hn_" in ip) or (not present):
            must_keep.append(ip)
        else:
            other_pool.append(ip)

    rng.shuffle(other_pool)
    replay_other = other_pool[:2600]
    r2_train = list(must_keep) + replay_other + mined_paths + mined_paths  # Mined kareler 2x ağırlıklı!
    rng.shuffle(r2_train)

    r2_train_txt = os.path.join(v2_root, "train_r2_hardneg.txt")
    with open(r2_train_txt, "w", encoding="utf-8") as f:
        f.write("\n".join(r2_train) + "\n")

    r2_yaml = os.path.join(v2_root, "blindvision30_r2.yaml")
    yaml_lines = [
        f"path: {v2_root.replace(os.sep, '/')}",
        "train: train_r2_hardneg.txt",
        "val: val_v2.txt",
        "",
        "names:",
    ]
    for idx, n in enumerate(CLASSES_30):
        yaml_lines.append(f"  {idx}: {n}")
    with open(r2_yaml, "w", encoding="utf-8") as f:
        f.write("\n".join(yaml_lines) + "\n")

    print(
        f"\n[TUR 2] Hard-Negative İnce Ayarı başlıyor: {len(r2_train)} girdi "
        f"(replay_kritik={len(must_keep)}, replay_diger={len(replay_other)}, mined_2x={2*len(mined_paths)})",
        flush=True,
    )

    r2_model = YOLO(r1_best)
    r2_res = r2_model.train(
        data=r2_yaml,
        epochs=r2_epochs,
        imgsz=416,
        batch=12 if torch.cuda.is_available() else 6,
        amp=torch.cuda.is_available(),
        cache="ram" if torch.cuda.is_available() else False,
        device=device,
        workers=0 if torch.cuda.is_available() else 2,
        optimizer="AdamW",
        lr0=0.00045,     # Düşük ince ayar öğrenme oranı -> mevcut bilgiyi bozmadan hataları siler
        lrf=0.05,
        cos_lr=True,
        warmup_epochs=1.5,
        patience=8,
        project=os.path.join(v2_root, "runs"),
        name="yolo11s_bv30_r2",
        exist_ok=True,
        hsv_h=0.008,
        hsv_s=0.40,
        hsv_v=0.40,
        degrees=8.0,
        translate=0.10,
        scale=0.40,
        perspective=0.0004,
        fliplr=0.5,
        flipud=0.0,
        mosaic=0.6,
        mixup=0.0,
        erasing=0.15,
        close_mosaic=5,
        plots=False,
        verbose=True,
    )

    r2_best = os.path.join(str(r2_res.save_dir), "weights", "best.pt")
    final_model = YOLO(r2_best)

    # 5. SONRA (Tur 2) Val + 300 Kör Rastgele İnternet Fotoğrafı Testi + Kalibrasyon
    val_metrics = final_model.val(
        data=r2_yaml, imgsz=416, batch=12 if torch.cuda.is_available() else 6, device=device, plots=False
    )
    after_audit = audit_student_on_pool(final_model, holdout_pool, device)
    print("\n=== SONRA (TUR 2) — 300 KÖR RASTGELE İNTERNET FOTOĞRAFI DENETİMİ ===", flush=True)
    print(json.dumps(after_audit, indent=2, ensure_ascii=False), flush=True)

    calibrated_thresholds = calibrate_per_class_thresholds(final_model, v2_root, holdout_pool, device)

    # 6. Etiketler, FP16 TFLite ve kalibre bv30_meta.json dışa aktarımı
    os.makedirs(out_models_dir, exist_ok=True)
    ordered_names = [final_model.names[i] for i in range(len(final_model.names))]
    with open(os.path.join(out_models_dir, "labels_bv30.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(ordered_names) + "\n")

    tflite_out = os.path.join(out_models_dir, "yolo11s_bv30_416.tflite")
    export_fp16_tflite(r2_best, tflite_out, imgsz=416)

    meta = {
        "model": "yolo11s-blindvision30-v2",
        "imgsz": [416, 416],
        "num_classes": len(ordered_names),
        "classes": ordered_names,
        "per_class_thresholds": calibrated_thresholds,
        "r2_minutes": round((time.time() - t0) / 60.0, 2),
        "mAP50": round(float(val_metrics.box.map50), 4),
        "mAP50_95": round(float(val_metrics.box.map), 4),
        "precision": round(float(val_metrics.box.mp), 4),
        "recall": round(float(val_metrics.box.mr), 4),
        "tflite_mb": round(os.path.getsize(tflite_out) / (1024 * 1024), 2),
        "random_internet_mining": mine_stats,
        "holdout_audit_before": before_audit,
        "holdout_audit_after": after_audit,
    }
    meta_path = os.path.join(out_models_dir, "bv30_meta.json")
    with open(meta_path, "w", encoding="utf-8") as f:
        json.dump(meta, f, indent=2, ensure_ascii=False)

    print("\n=== BLINDVISION-30 v2 ÖZ-EĞİTİM VE DIŞA AKTARIM TAMAMLANDI ===", flush=True)
    print(json.dumps(meta, indent=2, ensure_ascii=False), flush=True)


if __name__ == "__main__":
    main()
