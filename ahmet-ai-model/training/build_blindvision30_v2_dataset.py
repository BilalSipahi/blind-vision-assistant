"""
BlindVision-30 v2 — Hızlı, Kopmaya Dayanıklı Çoklu-Kaynak Veri Seti Oluşturucu
(COCO 2017 Yoğun + 4-Paralel Range Open Images V6 Train + HuggingFace Gerçek Sokak
 Trafik Işıkları + Türkiye/Avrupa 2-Lensli Kırmızı/Yeşil Yaya Işığı + Zor Negatif Odalar).

v1'deki hataların kökten çözümü:
1. `Ladder` (el merdiveni) `merdiven` sınıfından çıkarıldı -> YALNIZCA gerçek `Stairs`!
2. `Door handle` `kapi` sınıfından çıkarıldı -> YALNIZCA tam kapılar!
3. Open Images V6 `train` havuzundan 4 paralel Range iş parçacığıyla ~850-1.000 tekil gerçek
   `Stairs` (v1'de sadece 204 vardı ve %37'si Ladder'dı!) + yapısal engeller + 1.000+ zor negatif oda!
4. COCO 2017 yoğun etiketli 4.100 kare (sıfır eksik etiket kirliliği!).
5. İKİ YENİ KRİTİK SINIF:
   - [28] `yaya_kirmizi`: Kırmızı yaya trafik ışığı (Dur — kırmızı duran adam)
   - [29] `yaya_yesil`:   Yeşil yaya trafik ışığı (Geç — yeşil yürüyen adam)
   (3 farklı gerçekçi Türkiye/Avrupa kasa & LED stili + gerçek sokak trafik ışıkları hard-negative ayrımı).
6. Open Images `test` havuzu %100 DOKUNULMADAN bırakılır -> sonraki 1.000+300 rastgele internet
   fotoğrafı öz-eğitim ve kör denetimi sıfır veri sızıntısıyla çalışır!
"""
from __future__ import annotations

import csv
import json
import os
import random
import subprocess
import sys
import time
import urllib.error
import urllib.request
import zipfile
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor, as_completed

import cv2
import numpy as np

CLASSES_30: list[str] = [
    "merdiven",       # 0  (YALNIZCA gerçek Stairs — Ladder YOK!)
    "kapi",           # 1  (YALNIZCA gerçek Door — Door handle YOK!)
    "pencere",        # 2
    "masa",           # 3
    "sandalye",       # 4
    "koltuk",         # 5
    "raf",            # 6
    "dolap",          # 7
    "yatak",          # 8
    "korkuluk",       # 9
    "direk",          # 10
    "trafik_isigi",   # 11 (araç trafik ışığı)
    "dur_tabelasi",   # 12
    "cop_kutusu",     # 13
    "insan",          # 14
    "araba",          # 15
    "otobus",         # 16
    "kamyon",         # 17
    "bisiklet",       # 18
    "motosiklet",     # 19
    "kopek",          # 20
    "kedi",           # 21
    "canta",          # 22
    "kutu",           # 23
    "sise",           # 24
    "bardak",         # 25
    "ekran_cihaz",    # 26
    "bitki_agac",     # 27
    "yaya_kirmizi",   # 28 (YENİ: Kırmızı yaya ışığı — Dur!)
    "yaya_yesil",     # 29 (YENİ: Yeşil yaya ışığı — Geç!)
]

COCO_NAME_TO_CLS: dict[str, int] = {
    "person": 14,
    "bicycle": 18,
    "car": 15,
    "motorcycle": 19,
    "bus": 16,
    "truck": 17,
    "traffic light": 11,
    "fire hydrant": 10,
    "stop sign": 12,
    "bench": 4,
    "cat": 21,
    "dog": 20,
    "backpack": 22,
    "handbag": 22,
    "suitcase": 22,
    "bottle": 24,
    "cup": 25,
    "chair": 4,
    "couch": 5,
    "potted plant": 27,
    "bed": 8,
    "dining table": 3,
    "tv": 26,
    "laptop": 26,
    "cell phone": 26,
    "refrigerator": 7,
}

OIV_NAME_TO_CLS: dict[str, int] = {
    "Stairs": 0,  # YALNIZCA gerçek merdiven — Ladder KESİNLİKLE HARİÇ!
    "Door": 1,    # YALNIZCA tam kapı — Door handle HARİÇ!
    "Window": 2,
    "Table": 3,
    "Desk": 3,
    "Dining table": 3,
    "Coffee table": 3,
    "Kitchen & dining room table": 3,
    "Countertop": 3,
    "Chair": 4,
    "Office chair": 4,
    "Stool": 4,
    "Bench": 4,
    "Couch": 5,
    "Sofa bed": 5,
    "Studio couch": 5,
    "Loveseat": 5,
    "Shelf": 6,
    "Bookcase": 6,
    "Cabinetry": 7,
    "Wardrobe": 7,
    "Closet": 7,
    "Cupboard": 7,
    "Chest of drawers": 7,
    "Filing cabinet": 7,
    "Bathroom cabinet": 7,
    "Refrigerator": 7,
    "Bed": 8,
    "Fence": 9,
    "Porch": 9,
    "Street light": 10,
    "Traffic sign": 10,
    "Fire hydrant": 10,
    "Traffic light": 11,
    "Stop sign": 12,
    "Waste container": 13,
    "Barrel": 13,
    "Person": 14,
    "Man": 14,
    "Woman": 14,
    "Boy": 14,
    "Girl": 14,
    "Car": 15,
    "Taxi": 15,
    "Van": 15,
    "Bus": 16,
    "Truck": 17,
    "Bicycle": 18,
    "Motorcycle": 19,
    "Dog": 20,
    "Cat": 21,
    "Backpack": 22,
    "Handbag": 22,
    "Suitcase": 22,
    "Briefcase": 22,
    "Luggage and bags": 22,
    "Box": 23,
    "Carton": 23,
    "Bottle": 24,
    "Cup": 25,
    "Coffee cup": 25,
    "Mug": 25,
    "Laptop": 26,
    "Computer monitor": 26,
    "Television": 26,
    "Tablet computer": 26,
    "Mobile phone": 26,
    "Tree": 27,
    "Palm tree": 27,
    "Potted plant": 27,
    "Houseplant": 27,
    "Flowerpot": 27,
}

HARD_NEG_TRIGGER_NAMES: set[str] = {
    "Window blind",
    "Curtain",
    "Heater",
    "Radiator",
    "Brick",
    "Office building",
    "Kitchen",
    "Bathroom",
    "Living room",
    "Ceiling fan",
    "Ladder",  # Artık pozitif merdiven DEĞİL, zor negatif!
    "Wall clock",
    "Picture frame",
    "Mirror",
    "Sink",
    "Toilet",
    "Oven",
    "Microwave oven",
    "Washing machine",
    "Dishwasher",
}


def box_iou(a: tuple[float, float, float, float], b: tuple[float, float, float, float]) -> float:
    ix1, iy1 = max(a[0], b[0]), max(a[1], b[1])
    ix2, iy2 = min(a[2], b[2]), min(a[3], b[3])
    iw, ih = max(0.0, ix2 - ix1), max(0.0, iy2 - iy1)
    inter = iw * ih
    if inter <= 0.0:
        return 0.0
    aa = max(0.0, a[2] - a[0]) * max(0.0, a[3] - a[1])
    ab = max(0.0, b[2] - b[0]) * max(0.0, b[3] - b[1])
    return inter / (aa + ab - inter + 1e-6)


def dedup_boxes(boxes: list[tuple[int, float, float, float, float]]) -> list[tuple[int, float, float, float, float]]:
    by_cls: dict[int, list[tuple[float, float, float, float]]] = defaultdict(list)
    for c, x1, y1, x2, y2 in boxes:
        by_cls[c].append((x1, y1, x2, y2))
    out: list[tuple[int, float, float, float, float]] = []
    for c, blist in by_cls.items():
        blist.sort(key=lambda b: (b[2] - b[0]) * (b[3] - b[1]), reverse=True)
        kept: list[tuple[float, float, float, float]] = []
        for b in blist:
            if any(box_iou(b, k) > 0.70 for k in kept):
                continue
            kept.append(b)
        for x1, y1, x2, y2 in kept:
            out.append((c, x1, y1, x2, y2))
    return out


def write_yolo_label(path: str, boxes: list[tuple[int, float, float, float, float]]) -> None:
    lines = []
    for c, x1, y1, x2, y2 in boxes:
        x1, x2 = max(0.0, min(1.0, x1)), max(0.0, min(1.0, x2))
        y1, y2 = max(0.0, min(1.0, y1)), max(0.0, min(1.0, y2))
        bw, bh = x2 - x1, y2 - y1
        if bw < 0.008 or bh < 0.008:
            continue
        lines.append(f"{c} {(x1 + x2) / 2:.6f} {(y1 + y2) / 2:.6f} {bw:.6f} {bh:.6f}")
    with open(path, "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + ("\n" if lines else ""))


def save_resized_jpg(img: np.ndarray, dest: str, max_side: int = 640) -> bool:
    h, w = img.shape[:2]
    if h < 120 or w < 120:
        return False
    m = max(h, w)
    if m > max_side:
        s = max_side / float(m)
        img = cv2.resize(img, (max(1, int(round(w * s))), max(1, int(round(h * s)))), interpolation=cv2.INTER_AREA)
    ok, enc = cv2.imencode(".jpg", img, [int(cv2.IMWRITE_JPEG_QUALITY), 90])
    if not ok:
        return False
    with open(dest, "wb") as f:
        f.write(enc.tobytes())
    return True


def ensure_coco_annotations(dest: str) -> str:
    if os.path.exists(dest) and os.path.getsize(dest) > 200_000_000:
        print(f"[SKIP] COCO-2017 Annotations zaten hazır: {dest} ({os.path.getsize(dest)/1e6:.1f} MB)", flush=True)
        return dest
    tmp = dest + ".part"
    cmd = [
        "curl.exe", "-L", "-C", "-", "--retry", "20", "--retry-all-errors", "--retry-delay", "3",
        "--connect-timeout", "20", "--max-time", "1200", "-sS", "-o", tmp,
        "http://images.cocodataset.org/annotations/annotations_trainval2017.zip",
    ]
    res = subprocess.run(cmd)
    if res.returncode != 0:
        raise RuntimeError(f"COCO curl indirme hatası: {res.returncode}")
    os.replace(tmp, dest)
    return dest


def parallel_range_scan_oiv6_train(
    oiv_class_csv: str,
    filtered_csv_dest: str,
    target_names: set[str],
    max_per_name: dict[str, int],
    scan_megabytes: int = 520,
) -> str:
    """
    Open Images V6 `train` CSV'sinin ilk `scan_megabytes` MB'ını (yaklaşık 3.2 milyon satır ->
    ~850-1.000 tekil gerçek Stairs + tüm yapısal sınıflar ve zor negatifler)
    4 paralel HTTP Range iş parçacığıyla yüksek hızda tarayıp süzgeçten geçirir.
    """
    if os.path.exists(filtered_csv_dest) and os.path.getsize(filtered_csv_dest) > 500_000:
        print(f"[SKIP] Filtrelenmiş OIV6 train CSV zaten hazır: {filtered_csv_dest}", flush=True)
        return filtered_csv_dest

    mid_to_name: dict[str, str] = {}
    with open(oiv_class_csv, "r", encoding="utf-8") as f:
        for row in csv.reader(f):
            if len(row) >= 2:
                mid_to_name[row[0].strip()] = row[1].strip()
    wanted_mids = {m for m, n in mid_to_name.items() if n in target_names}

    url = "https://storage.googleapis.com/openimages/v6/oidv6-train-annotations-bbox.csv"
    # Başlığı ilk 4 KB'dan oku (geçici DNS/Wi-Fi kopmalarına karşı 10 deneme)
    head_line = ""
    for attempt in range(10):
        try:
            req0 = urllib.request.Request(url, headers={"User-Agent": "BV/2.0", "Range": "bytes=0-4095"})
            with urllib.request.urlopen(req0, timeout=20) as r0:
                head_line = r0.read().split(b"\n", 1)[0].decode("utf-8").strip()
            break
        except Exception as e:
            print(f"  [OIV6-HEAD] deneme {attempt+1}/10 başarısız: {e}", flush=True)
            time.sleep(3.0 * (attempt + 1))
    if not head_line:
        raise RuntimeError("OIV6-train başlık satırı alınamadı (internet/DNS bağlantısı yok).")
    header = head_line.split(",")
    idx_img = header.index("ImageID")
    idx_lbl = header.index("LabelName")
    idx_x1 = header.index("XMin")
    idx_x2 = header.index("XMax")
    idx_y1 = header.index("YMin")
    idx_y2 = header.index("YMax")
    idx_grp = header.index("IsGroupOf")
    idx_dep = header.index("IsDepiction")

    # 8 MB'lık 65 blok = 520 MB (4 paralel bağlantıyla ~4-5 dk!)
    chunk_mb = 8
    chunk_bytes = chunk_mb * 1024 * 1024
    num_chunks = scan_megabytes // chunk_mb
    print(
        f"[1/5] OIV6-train 4-paralel Range taraması ({num_chunks} x {chunk_mb} MB = {scan_megabytes} MB) başlıyor...",
        flush=True,
    )

    def fetch_and_parse_chunk(ci: int) -> dict[str, list[tuple[str, str, float, float, float, float]]]:
        start = ci * chunk_bytes
        end = start + chunk_bytes - 1
        raw = None
        for attempt in range(6):
            try:
                req = urllib.request.Request(
                    url,
                    headers={"User-Agent": "BV/2.0", "Range": f"bytes={start}-{end}"},
                )
                with urllib.request.urlopen(req, timeout=45) as resp:
                    raw = resp.read()
                break
            except Exception:
                time.sleep(1.5 * (attempt + 1))
        if not raw:
            return {}
        lines = raw.split(b"\n")
        # Sınır kesilen ilk ve son yarım satırları güvenle atla (ci==0 başlık satırı zaten atlanır)
        lines = lines[1:-1] if len(lines) > 2 else []
        local_rows: dict[str, list[tuple[str, str, float, float, float, float]]] = defaultdict(list)
        for bl in lines:
            parts = bl.decode("utf-8", errors="ignore").rstrip("\r").split(",")
            if len(parts) <= max(idx_dep, idx_grp):
                continue
            mid = parts[idx_lbl]
            if mid not in wanted_mids:
                continue
            if parts[idx_dep] == "1" or parts[idx_grp] == "1":
                continue
            try:
                x1, x2 = float(parts[idx_x1]), float(parts[idx_x2])
                y1, y2 = float(parts[idx_y1]), float(parts[idx_y2])
            except ValueError:
                continue
            if (x2 - x1) < 0.015 or (y2 - y1) < 0.015:
                continue
            local_rows[parts[idx_img]].append((mid, mid_to_name[mid], x1, y1, x2, y2))
        return local_rows

    merged_rows: dict[str, list[tuple[str, str, float, float, float, float]]] = defaultdict(list)
    t0 = time.time()
    done_chunks = 0
    with ThreadPoolExecutor(max_workers=4) as ex:
        futs = [ex.submit(fetch_and_parse_chunk, ci) for ci in range(num_chunks)]
        for fut in as_completed(futs):
            part = fut.result()
            for iid, rlist in part.items():
                merged_rows[iid].extend(rlist)
            done_chunks += 1
            if done_chunks % 10 == 0 or done_chunks == num_chunks:
                st_cnt = sum(1 for rl in merged_rows.values() if any(r[1] == "Stairs" for r in rl))
                print(
                    f"  [OIV6-RANGE] {done_chunks:2d}/{num_chunks} blok ({done_chunks*chunk_mb} MB) | "
                    f"havuz={len(merged_rows)} kare | gerçek Stairs={st_cnt} ({time.time()-t0:.0f}s)",
                    flush=True,
                )

    # Kotalara göre görüntü seç (tüm Stairs önce + yapısal + zor negatif odalar)
    rng = random.Random(2026)
    all_iids = list(merged_rows.keys())
    rng.shuffle(all_iids)
    # Stairs içerenleri en başa al ki tek bir gerçek Stairs bile kaçmasın!
    all_iids.sort(key=lambda k: 0 if any(r[1] == "Stairs" for r in merged_rows[k]) else 1)

    name_seen: dict[str, int] = defaultdict(int)
    selected_iids: list[str] = []
    for iid in all_iids:
        present = {r[1] for r in merged_rows[iid]}
        want = any(max_per_name.get(nm, 0) > 0 and name_seen[nm] < max_per_name[nm] for nm in present)
        if not want:
            continue
        selected_iids.append(iid)
        for nm in present:
            if max_per_name.get(nm, 0) > 0:
                name_seen[nm] += 1

    os.makedirs(os.path.dirname(filtered_csv_dest), exist_ok=True)
    with open(filtered_csv_dest, "w", encoding="utf-8", newline="") as f:
        w = csv.writer(f)
        w.writerow(["ImageID", "LabelName", "XMin", "YMin", "XMax", "YMax"])
        for iid in selected_iids:
            for mid, _, x1, y1, x2, y2 in merged_rows[iid]:
                w.writerow([iid, mid, f"{x1:.5f}", f"{y1:.5f}", f"{x2:.5f}", f"{y2:.5f}"])

    print(
        f"[OK] OIV6-train süzüldü: {len(selected_iids)} kare | Stairs={name_seen['Stairs']} | "
        f"Door={name_seen['Door']} | Shelf={name_seen['Shelf']} | Blind={name_seen['Window blind']} ({time.time()-t0:.0f}s)",
        flush=True,
    )
    return filtered_csv_dest


# ---------------------------------------------------------------------------
# Türkiye / Avrupa 2-Lensli Kırmızı Duran Adam & Yeşil Yürüyen Adam Yaya Işığı
# Çoklu-Stil Fotogerçekçi Alan-Rastgeleleştirilmiş (Domain-Randomized) Sentezleyici
# ---------------------------------------------------------------------------
def draw_pedestrian_signal_patch(is_green: bool, rng: random.Random, height_px: int) -> tuple[np.ndarray, np.ndarray]:
    """
    Türkiye ve Avrupa standartlarında 3 gerçekçi kasa stiliyle (klasik yuvarlak vizörlü,
    modern ince LED kutu, geri sayımlı LED) 2-lensli yaya trafik ışığı üretir:
    - Üst lens: Kırmızı duran adam (`yaya_kirmizi`)
    - Alt lens: Yeşil yürüyen adam (`yaya_yesil`)
    """
    style = rng.choice(["classic_round", "modern_square", "led_countdown"])
    h = max(38, int(height_px))
    aspect = rng.uniform(0.42, 0.56) if style != "modern_square" else rng.uniform(0.46, 0.60)
    w = max(20, int(round(h * aspect)))
    img = np.zeros((h, w, 3), dtype=np.uint8)
    mask = np.zeros((h, w), dtype=np.float32)

    body_val = int(rng.uniform(20, 56))
    body_col = (
        body_val,
        int(min(255, body_val * rng.uniform(0.96, 1.04))),
        int(min(255, body_val * rng.uniform(0.95, 1.05))),
    )
    pad = max(1, int(w * 0.05))
    cv2.rectangle(img, (pad, pad), (w - pad - 1, h - pad - 1), body_col, -1)
    cv2.rectangle(mask, (pad, pad), (w - pad - 1, h - pad - 1), 1.0, -1)

    # Kenar bordürü (bazı Türk yaya ışıklarında beyaz/gri kontrast çerçeve olur)
    if rng.random() < 0.45:
        bv = int(rng.uniform(135, 210))
        cv2.rectangle(img, (pad, pad), (w - pad - 1, h - pad - 1), (bv, bv, bv), max(1, w // 18))
    else:
        bv = int(min(120, body_val + rng.uniform(15, 38)))
        cv2.rectangle(img, (pad, pad), (w - pad - 1, h - pad - 1), (bv, bv, bv), max(1, w // 22))

    cx = w // 2
    cy_top = int(h * 0.28)
    cy_bot = int(h * 0.72)
    r = max(6, int(min(w * 0.37, h * 0.185)))

    off_col = (12, 12, 12)
    if style == "modern_square":
        cv2.rectangle(img, (cx - r, cy_top - r), (cx + r, cy_top + r), off_col, -1)
        cv2.rectangle(img, (cx - r, cy_bot - r), (cx + r, cy_bot + r), off_col, -1)
    else:
        cv2.circle(img, (cx, cy_top), r, off_col, -1, cv2.LINE_AA)
        cv2.circle(img, (cx, cy_bot), r, off_col, -1, cv2.LINE_AA)
        # Üst gölgelik vizörü
        cv2.ellipse(img, (cx, cy_top - max(1, r // 6)), (r + 1, max(2, r // 2)), 0, 185, 355, (15, 15, 15), max(1, r // 4))
        cv2.ellipse(img, (cx, cy_bot - max(1, r // 6)), (r + 1, max(2, r // 2)), 0, 185, 355, (15, 15, 15), max(1, r // 4))

    glow = np.zeros((h, w, 3), dtype=np.float32)
    if not is_green:
        cy = cy_top
        core_col = (int(rng.uniform(15, 65)), int(rng.uniform(15, 65)), int(rng.uniform(225, 255)))
        halo_col = (12.0, 16.0, rng.uniform(145, 215))
        cv2.circle(glow, (cx, cy), r, halo_col, -1, cv2.LINE_AA)
        lw = max(1, int(round(r * 0.22)))
        head_r = max(1, int(round(r * 0.21)))
        # Duran adam silueti
        cv2.circle(img, (cx, cy - int(r * 0.48)), head_r, core_col, -1, cv2.LINE_AA)
        cv2.line(img, (cx, cy - int(r * 0.24)), (cx, cy + int(r * 0.22)), core_col, max(2, int(lw * 1.4)), cv2.LINE_AA)
        cv2.line(img, (cx - int(r * 0.28), cy - int(r * 0.16)), (cx + int(r * 0.28), cy - int(r * 0.16)), core_col, lw, cv2.LINE_AA)
        cv2.line(img, (cx - int(r * 0.28), cy - int(r * 0.16)), (cx - int(r * 0.28), cy + int(r * 0.18)), core_col, lw, cv2.LINE_AA)
        cv2.line(img, (cx + int(r * 0.28), cy - int(r * 0.16)), (cx + int(r * 0.28), cy + int(r * 0.18)), core_col, lw, cv2.LINE_AA)
        cv2.line(img, (cx - int(r * 0.13), cy + int(r * 0.20)), (cx - int(r * 0.14), cy + int(r * 0.68)), core_col, lw, cv2.LINE_AA)
        cv2.line(img, (cx + int(r * 0.13), cy + int(r * 0.20)), (cx + int(r * 0.14), cy + int(r * 0.68)), core_col, lw, cv2.LINE_AA)
        # LED geri sayım çubuğu (bazı Türk yaya ışıklarında altta kırmızı sayaç)
        if style == "led_countdown" and r >= 9:
            cv2.putText(
                img,
                str(rng.randint(5, 35)),
                (max(2, cx - int(r * 0.65)), min(h - 3, cy_bot + int(r * 0.35))),
                cv2.FONT_HERSHEY_SIMPLEX,
                max(0.28, r / 26.0),
                core_col,
                max(1, lw // 2),
                cv2.LINE_AA,
            )
    else:
        cy = cy_bot
        core_col = (int(rng.uniform(85, 175)), int(rng.uniform(225, 255)), int(rng.uniform(12, 72)))
        halo_col = (rng.uniform(55, 120), rng.uniform(155, 220), 12.0)
        cv2.circle(glow, (cx, cy), r, halo_col, -1, cv2.LINE_AA)
        lw = max(1, int(round(r * 0.22)))
        head_r = max(1, int(round(r * 0.21)))
        d = rng.choice([-1, 1])
        cv2.circle(img, (cx + d * int(r * 0.08), cy - int(r * 0.48)), head_r, core_col, -1, cv2.LINE_AA)
        cv2.line(img, (cx + d * int(r * 0.05), cy - int(r * 0.24)), (cx - d * int(r * 0.05), cy + int(r * 0.20)), core_col, max(2, int(lw * 1.35)), cv2.LINE_AA)
        cv2.line(img, (cx + d * int(r * 0.04), cy - int(r * 0.15)), (cx + d * int(r * 0.42), cy + int(r * 0.05)), core_col, lw, cv2.LINE_AA)
        cv2.line(img, (cx + d * int(r * 0.04), cy - int(r * 0.15)), (cx - d * int(r * 0.36), cy + int(r * 0.12)), core_col, lw, cv2.LINE_AA)
        cv2.line(img, (cx - d * int(r * 0.05), cy + int(r * 0.18)), (cx + d * int(r * 0.38), cy + int(r * 0.68)), core_col, lw, cv2.LINE_AA)
        cv2.line(img, (cx - d * int(r * 0.05), cy + int(r * 0.18)), (cx - d * int(r * 0.38), cy + int(r * 0.66)), core_col, lw, cv2.LINE_AA)
        if style == "led_countdown" and r >= 9:
            cv2.putText(
                img,
                str(rng.randint(4, 24)),
                (max(2, cx - int(r * 0.65)), min(h - 3, cy_top + int(r * 0.35))),
                cv2.FONT_HERSHEY_SIMPLEX,
                max(0.28, r / 26.0),
                core_col,
                max(1, lw // 2),
                cv2.LINE_AA,
            )

    k = max(3, (r // 2) * 2 + 1)
    glow_blur = cv2.GaussianBlur(glow, (k, k), 0)
    img_f = np.clip(img.astype(np.float32) + glow_blur * rng.uniform(0.45, 0.90), 0, 255)

    # Hafif perspektif & dönme (göğüs kamerası açısı)
    angle = rng.uniform(-7.5, 7.5)
    M = cv2.getRotationMatrix2D((w / 2.0, h / 2.0), angle, 1.0)
    img_f = cv2.warpAffine(img_f, M, (w, h), borderMode=cv2.BORDER_CONSTANT, borderValue=(0, 0, 0))
    mask = cv2.warpAffine(mask, M, (w, h), borderMode=cv2.BORDER_CONSTANT, borderValue=0.0)
    mask = cv2.GaussianBlur(mask, (3, 3), 0)
    return img_f.astype(np.uint8), mask


def composite_turkish_pedestrian_light(
    bg_img: np.ndarray,
    existing_boxes: list[tuple[int, float, float, float, float]],
    is_green: bool,
    rng: random.Random,
) -> tuple[np.ndarray, list[tuple[int, float, float, float, float]]] | None:
    out = bg_img.copy()
    H, W = out.shape[:2]
    ph = int(H * rng.uniform(0.10, 0.32))
    patch, mask = draw_pedestrian_signal_patch(is_green, rng, ph)
    ph, pw = patch.shape[:2]

    for _ in range(18):
        x1 = rng.randint(int(W * 0.05), max(int(W * 0.05) + 1, W - pw - int(W * 0.05)))
        y1 = rng.randint(int(H * 0.04), max(int(H * 0.04) + 1, min(H - ph - 8, int(H * 0.56))))
        x2, y2 = x1 + pw, y1 + ph
        cand = (x1 / W, y1 / H, x2 / W, y2 / H)
        if any(box_iou(cand, (b[1], b[2], b[3], b[4])) > 0.22 for b in existing_boxes):
            continue

        pole_w = max(2, pw // 6)
        pole_x = x1 + pw // 2
        pole_col = int(rng.uniform(42, 100))
        cv2.line(out, (pole_x, y2 - 2), (pole_x, H - 1), (pole_col, pole_col, pole_col), pole_w)

        roi = out[y1:y2, x1:x2].astype(np.float32)
        gain = np.clip(0.75 + (float(roi.mean()) / 255.0) * 0.45, 0.72, 1.20)
        p_adj = np.clip(patch.astype(np.float32) * gain, 0, 255)
        if rng.random() < 0.35:
            p_adj = cv2.GaussianBlur(p_adj, (3, 3), 0)

        m3 = mask[:, :, None]
        out[y1:y2, x1:x2] = np.clip(roi * (1.0 - m3) + p_adj * m3, 0, 255).astype(np.uint8)
        cls_id = 29 if is_green else 28
        return out, list(existing_boxes) + [(cls_id, cand[0], cand[1], cand[2], cand[3])]
    return None


def main() -> None:
    if len(sys.argv) < 3:
        print("Kullanım: python build_blindvision30_v2_dataset.py <v2_ds_dir> <old_oiv_meta_dir>")
        sys.exit(1)

    v2_root = os.path.abspath(sys.argv[1])
    old_meta = os.path.abspath(sys.argv[2])
    src_dir = os.path.join(v2_root, "sources")
    for sub in ("images/train", "images/val", "labels/train", "labels/val", "sources"):
        os.makedirs(os.path.join(v2_root, sub), exist_ok=True)

    rng = random.Random(2026)

    # 1. COCO-2017 Annotations (zaten hazır!) + OIV6-train 4-paralel Range taraması (520 MB -> ~4-5 dk)
    coco_zip = ensure_coco_annotations(os.path.join(src_dir, "annotations_trainval2017.zip"))
    oiv_class_csv = os.path.join(old_meta, "class-descriptions-boxable.csv")
    oiv_train_filtered = os.path.join(src_dir, "oiv6_train_filtered.csv")

    oiv_train_caps = {
        "Stairs": 1100,
        "Door": 580,
        "Shelf": 520,
        "Bookcase": 280,
        "Cabinetry": 450,
        "Wardrobe": 240,
        "Waste container": 400,
        "Fence": 360,
        "Street light": 360,
        "Box": 360,
        "Window": 260,
        "Desk": 360,
        "Countertop": 320,
        "Traffic light": 360,
        # Zor negatif iç mekan tetikleyicileri (merdivensiz!)
        "Window blind": 360,
        "Curtain": 320,
        "Heater": 200,
        "Radiator": 200,
        "Ladder": 220,
        "Bathroom": 200,
        "Kitchen": 200,
        "Living room": 200,
    }
    all_target_oiv_names = set(OIV_NAME_TO_CLS.keys()) | HARD_NEG_TRIGGER_NAMES
    parallel_range_scan_oiv6_train(
        oiv_class_csv, oiv_train_filtered, all_target_oiv_names, oiv_train_caps, scan_megabytes=520
    )

    # 2. COCO 2017 yoğun etiketli kareler (~3.400 train + 480 val)
    print("\n[2/5] COCO 2017 yoğun etiketli kareler seçiliyor...", flush=True)
    with zipfile.ZipFile(coco_zip, "r") as zf:
        coco_train_json = json.loads(zf.read("annotations/instances_train2017.json").decode("utf-8"))
        coco_val_json = json.loads(zf.read("annotations/instances_val2017.json").decode("utf-8"))

    def parse_coco_split(coco_data: dict, split_name: str, target_total: int):
        cat_to_cls = {c["id"]: COCO_NAME_TO_CLS[c["name"]] for c in coco_data["categories"] if c["name"] in COCO_NAME_TO_CLS}
        img_info = {im["id"]: (im["file_name"], im["width"], im["height"]) for im in coco_data["images"]}
        img_boxes: dict[int, list[tuple[int, float, float, float, float]]] = defaultdict(list)

        for ann in coco_data["annotations"]:
            if ann.get("iscrowd", 0) == 1:
                continue
            cls_id = cat_to_cls.get(ann["category_id"])
            if cls_id is None:
                continue
            _, iw, ih = img_info[ann["image_id"]]
            x, y, bw, bh = ann["bbox"]
            x1, y1 = max(0.0, x / iw), max(0.0, y / ih)
            x2, y2 = min(1.0, (x + bw) / iw), min(1.0, (y + bh) / ih)
            if (x2 - x1) < 0.014 or (y2 - y1) < 0.014:
                continue
            img_boxes[ann["image_id"]].append((cls_id, x1, y1, x2, y2))

        cls_pool: dict[int, list[int]] = defaultdict(list)
        for iid, blist in img_boxes.items():
            for c in {b[0] for b in blist}:
                cls_pool[c].append(iid)

        selected: set[int] = set()
        cls_cnt: dict[int, int] = defaultdict(int)
        quota = max(90, target_total // 11)
        for c in sorted(cls_pool.keys(), key=lambda k: len(cls_pool[k])):
            pool = [iid for iid in cls_pool[c] if iid not in selected]
            rng.shuffle(pool)
            need = max(0, quota - cls_cnt[c])
            for iid in pool[:need]:
                if len(selected) >= target_total:
                    break
                selected.add(iid)
                for bc in {b[0] for b in img_boxes[iid]}:
                    cls_cnt[bc] += 1

        return [
            (f"coco_{split_name}_{iid}", f"http://images.cocodataset.org/{split_name}/{img_info[iid][0]}", dedup_boxes(img_boxes[iid]))
            for iid in selected
        ]

    coco_train_items = parse_coco_split(coco_train_json, "train2017", target_total=3400)
    coco_val_items = parse_coco_split(coco_val_json, "val2017", target_total=480)
    print(f"  COCO seçildi: train={len(coco_train_items)}, val={len(coco_val_items)}", flush=True)

    # 3. Open Images V6 train (temiz Stairs + yapısal + zor negatif odalar) + OIV validation
    print("\n[3/5] Open Images V6 temiz Stairs, yapısal engeller ve zor negatif odalar seçiliyor...", flush=True)
    mid_to_name: dict[str, str] = {}
    with open(oiv_class_csv, "r", encoding="utf-8") as f:
        for row in csv.reader(f):
            if len(row) >= 2:
                mid_to_name[row[0].strip()] = row[1].strip()

    def load_oiv_boxes(csv_path: str):
        boxes_map: dict[str, list[tuple[int, float, float, float, float]]] = defaultdict(list)
        raw_names_map: dict[str, set[str]] = defaultdict(set)
        with open(csv_path, "r", encoding="utf-8") as f:
            for row in csv.DictReader(f):
                if row.get("IsDepiction") == "1" or row.get("IsGroupOf") == "1":
                    continue
                iid = row["ImageID"]
                name = mid_to_name.get(row["LabelName"], "")
                if not name:
                    continue
                raw_names_map[iid].add(name)
                cls_id = OIV_NAME_TO_CLS.get(name)
                if cls_id is None:
                    continue
                x1, x2 = float(row["XMin"]), float(row["XMax"])
                y1, y2 = float(row["YMin"]), float(row["YMax"])
                if (x2 - x1) < 0.018 or (y2 - y1) < 0.018:
                    continue
                boxes_map[iid].append((cls_id, x1, y1, x2, y2))
        for iid in list(boxes_map.keys()):
            boxes_map[iid] = dedup_boxes(boxes_map[iid])
        return boxes_map, raw_names_map

    oiv_tr_boxes, oiv_tr_names = load_oiv_boxes(oiv_train_filtered)
    oiv_va_boxes, oiv_va_names = load_oiv_boxes(os.path.join(old_meta, "validation-annotations-bbox.csv"))

    oiv_train_items = []
    oiv_used: set[str] = set()

    # 3a. TÜM temiz Stairs (train'den ~750-1000, ayrıca ~100 tanesini val'a ayır ki val'da gerçek Stairs bol olsun!)
    stair_ids = [iid for iid, ns in oiv_tr_names.items() if "Stairs" in ns and iid in oiv_tr_boxes]
    rng.shuffle(stair_ids)
    extra_val_stairs = stair_ids[:90]
    train_stairs = stair_ids[90:1050]
    for iid in train_stairs:
        oiv_used.add(iid)
        oiv_train_items.append((f"oiv_tr_{iid}", f"https://s3.amazonaws.com/open-images-dataset/train/{iid}.jpg", oiv_tr_boxes[iid]))
    for iid in extra_val_stairs:
        oiv_used.add(iid)
    print(f"  OIV6-train temiz Stairs (Ladder YOK): train={len(train_stairs)}, ek_val={len(extra_val_stairs)}", flush=True)

    # 3b. Yapısal engeller
    struct_targets = {1: 480, 6: 440, 7: 400, 9: 340, 10: 340, 13: 360, 23: 340, 2: 240, 3: 320, 11: 300}
    struct_cnt: dict[int, int] = defaultdict(int)
    for _, _, bl in oiv_train_items:
        for c in {b[0] for b in bl}:
            struct_cnt[c] += 1
    tr_ids = [iid for iid in oiv_tr_boxes.keys() if iid not in oiv_used]
    rng.shuffle(tr_ids)
    for c_id, target in struct_targets.items():
        for iid in tr_ids:
            if struct_cnt[c_id] >= target:
                break
            if iid in oiv_used:
                continue
            present = {b[0] for b in oiv_tr_boxes[iid]}
            if c_id in present:
                oiv_used.add(iid)
                oiv_train_items.append((f"oiv_tr_{iid}", f"https://s3.amazonaws.com/open-images-dataset/train/{iid}.jpg", oiv_tr_boxes[iid]))
                for bc in present:
                    struct_cnt[bc] += 1

    # 3c. ZOR NEGATİFLER (merdivensiz jaluzi/perde/petek/el merdiveni/oda — 1.000 kare!)
    hard_neg_ids = [
        iid for iid, ns in oiv_tr_names.items()
        if iid not in oiv_used and ("Stairs" not in ns) and (ns & HARD_NEG_TRIGGER_NAMES)
    ]
    rng.shuffle(hard_neg_ids)
    hn_added, pure_bg_added = 0, 0
    for iid in hard_neg_ids:
        if hn_added >= 1000:
            break
        blist = oiv_tr_boxes.get(iid, [])
        if not blist:
            if pure_bg_added >= 260:
                continue
            pure_bg_added += 1
        oiv_used.add(iid)
        oiv_train_items.append((f"oiv_hn_{iid}", f"https://s3.amazonaws.com/open-images-dataset/train/{iid}.jpg", blist))
        hn_added += 1
    print(f"  OIV6-train toplam: {len(oiv_train_items)} (Zor Negatif={hn_added}, Saf Boş Arkaplan={pure_bg_added})", flush=True)

    # 3d. OIV val (ek temiz Stairs + OIV validation)
    oiv_val_items = [
        (f"oiv_trval_{iid}", f"https://s3.amazonaws.com/open-images-dataset/train/{iid}.jpg", oiv_tr_boxes[iid])
        for iid in extra_val_stairs
    ]
    val_used: set[str] = set()
    val_stairs = [iid for iid, ns in oiv_va_names.items() if "Stairs" in ns and iid in oiv_va_boxes]
    for iid in val_stairs:
        val_used.add(iid)
        oiv_val_items.append((f"oiv_va_{iid}", f"https://s3.amazonaws.com/open-images-dataset/validation/{iid}.jpg", oiv_va_boxes[iid]))
    val_struct = [iid for iid, bl in oiv_va_boxes.items() if iid not in val_used and ({b[0] for b in bl} & {1, 6, 7, 9, 10, 13, 23})]
    rng.shuffle(val_struct)
    for iid in val_struct[:240]:
        val_used.add(iid)
        oiv_val_items.append((f"oiv_va_{iid}", f"https://s3.amazonaws.com/open-images-dataset/validation/{iid}.jpg", oiv_va_boxes[iid]))
    val_hn = [iid for iid, ns in oiv_va_names.items() if iid not in val_used and ("Stairs" not in ns) and (ns & HARD_NEG_TRIGGER_NAMES)]
    rng.shuffle(val_hn)
    for iid in val_hn[:150]:
        val_used.add(iid)
        oiv_val_items.append((f"oiv_va_{iid}", f"https://s3.amazonaws.com/open-images-dataset/validation/{iid}.jpg", oiv_va_boxes.get(iid, [])))
    print(f"  OIV-val toplam: {len(oiv_val_items)} (gerçek Stairs={len(extra_val_stairs)+len(val_stairs)}, zor negatif={len(val_hn[:150])})", flush=True)

    # 4. Tüm COCO + OIV karelerini 24 paralel iş parçacığıyla indir (+ mevcut yerel v1 karelerini kopyala!)
    # Not: Sadece `validation` yerel kopyaları (test'ten ASLA kopyalama -> sıfır veri sızıntısı!)
    old_val_dir = os.path.join(os.path.dirname(old_meta), "images", "val")
    old_tr_dir = os.path.join(os.path.dirname(old_meta), "images", "train")
    local_val_cache: dict[str, str] = {}
    for d in (old_val_dir, old_tr_dir):
        if os.path.isdir(d):
            for fn in os.listdir(d):
                if fn.startswith("validation_") and fn.endswith(".jpg"):
                    local_val_cache[fn[len("validation_"):-4]] = os.path.join(d, fn)

    all_dl_tasks = (
        [(stem, url, bl, "train") for stem, url, bl in coco_train_items]
        + [(stem, url, bl, "val") for stem, url, bl in coco_val_items]
        + [(stem, url, bl, "train") for stem, url, bl in oiv_train_items]
        + [(stem, url, bl, "val") for stem, url, bl in oiv_val_items]
    )
    print(f"\n[4/5] Toplam {len(all_dl_tasks)} COCO + OIV görüntüsü indiriliyor (24 iş parçacığı)...", flush=True)

    def fetch_and_write(task) -> bool:
        stem, url, boxes, subset = task
        img_dest = os.path.join(v2_root, "images", subset, f"{stem}.jpg")
        lbl_dest = os.path.join(v2_root, "labels", subset, f"{stem}.txt")
        if os.path.exists(img_dest) and os.path.exists(lbl_dest) and os.path.getsize(img_dest) > 2000:
            return True
        # Validation yerel önbelleği varsa ağdan çekmeden doğrudan kullan
        if stem.startswith("oiv_va_"):
            iid = stem[len("oiv_va_"):]
            if iid in local_val_cache:
                im = cv2.imread(local_val_cache[iid])
                if im is not None and save_resized_jpg(im, img_dest, max_side=640):
                    write_yolo_label(lbl_dest, boxes)
                    return True
        for attempt in range(3):
            try:
                req = urllib.request.Request(url, headers={"User-Agent": "BlindVisionResearch/2.0"})
                with urllib.request.urlopen(req, timeout=16) as r:
                    raw = r.read()
                im = cv2.imdecode(np.frombuffer(raw, dtype=np.uint8), cv2.IMREAD_COLOR)
                if im is not None and save_resized_jpg(im, img_dest, max_side=640):
                    write_yolo_label(lbl_dest, boxes)
                    return True
            except Exception:
                time.sleep(0.35 * (attempt + 1))
        return False

    skip_dl = "--skip-dl" in sys.argv
    if not skip_dl:
        t0 = time.time()
        ok_dl, fail_dl = 0, 0
        with ThreadPoolExecutor(max_workers=24) as ex:
            futs = [ex.submit(fetch_and_write, t) for t in all_dl_tasks]
            for idx, fut in enumerate(as_completed(futs), 1):
                if fut.result():
                    ok_dl += 1
                else:
                    fail_dl += 1
                if idx % 500 == 0 or idx == len(all_dl_tasks):
                    dt = max(0.1, time.time() - t0)
                    print(f"  [{idx:5d}/{len(all_dl_tasks)}] ok={ok_dl} hata={fail_dl} ({idx/dt:.1f} img/s, {dt:.0f}s)", flush=True)
    else:
        print("\n[4/5] --skip-dl: Mevcut indirilmiş görüntüler doğrudan kullanılıyor.", flush=True)

    # 5. GERÇEK SOKAK TRAFİK IŞIKLARI (HuggingFace lincolnn2026) + TÜRKİYE/AVRUPA 2-LENSLİ
    #    KIRMIZI DURAN ADAM (`yaya_kirmizi`: 28) & YEŞİL YÜRÜYEN ADAM (`yaya_yesil`: 29)
    print("\n[5/5] Gerçek sokak trafik ışıkları ve Kırmızı/Yeşil Yaya Işığı (28 & 29) oluşturuluyor...", flush=True)

    # 5a. HuggingFace `lincolnn2026/traffic_light_dataset` (200 gerçek sokak araç trafik ışığı hard-negative!)
    def fetch_hf_tl(i: int) -> bool:
        sub = "val" if i < 30 else "train"
        stem = f"hftl_{sub}_{i:06d}"
        img_dest = os.path.join(v2_root, "images", sub, f"{stem}.jpg")
        lbl_dest = os.path.join(v2_root, "labels", sub, f"{stem}.txt")
        if os.path.exists(img_dest) and os.path.exists(lbl_dest):
            return True
        lurl = f"https://huggingface.co/datasets/lincolnn2026/traffic_light_dataset/resolve/main/labels/train/{i:06d}.txt"
        iurl = f"https://huggingface.co/datasets/lincolnn2026/traffic_light_dataset/resolve/main/images/train/{i:06d}.jpg"
        try:
            with urllib.request.urlopen(urllib.request.Request(lurl, headers={"User-Agent": "BV/2.0"}), timeout=12) as r:
                lines = r.read().decode("utf-8", "ignore").strip().splitlines()
            with urllib.request.urlopen(urllib.request.Request(iurl, headers={"User-Agent": "BV/2.0"}), timeout=14) as r:
                im = cv2.imdecode(np.frombuffer(r.read(), dtype=np.uint8), cv2.IMREAD_COLOR)
            if im is None:
                return False
            boxes = []
            for l in lines:
                p = l.split()
                if len(p) == 5:
                    _, cx, cy, bw, bh = map(float, p)
                    # Tüm araç trafik ışıkları -> sınıf 11 (`trafik_isigi`) -> yaya ışığından temiz ayrım!
                    boxes.append((11, cx - bw / 2, cy - bh / 2, cx + bw / 2, cy + bh / 2))
            if boxes and save_resized_jpg(im, img_dest, max_side=640):
                write_yolo_label(lbl_dest, dedup_boxes(boxes))
                return True
        except Exception:
            pass
        return False

    with ThreadPoolExecutor(max_workers=16) as ex:
        hf_ok = sum(1 for ok in ex.map(fetch_hf_tl, range(180)) if ok)
    print(f"  HF gerçek sokak trafik ışığı eklendi: {hf_ok}/180", flush=True)

    # 5b. Gerçek dış mekan sokak karelerini toplayıp 3 farklı Türkiye/Avrupa 2-lensli yaya ışığı üret
    for sub, per_color in [("train", 500), ("val", 90)]:
        lbl_dir = os.path.join(v2_root, "labels", sub)
        img_dir = os.path.join(v2_root, "images", sub)
        street_pool = []
        for fn in os.listdir(lbl_dir):
            if not fn.endswith(".txt") or fn.startswith("trped_"):
                continue
            lp = os.path.join(lbl_dir, fn)
            bl = []
            with open(lp, "r", encoding="utf-8") as f:
                for line in f:
                    p = line.strip().split()
                    if len(p) == 5:
                        c, cx, cy, bw, bh = int(p[0]), float(p[1]), float(p[2]), float(p[3]), float(p[4])
                        bl.append((c, cx - bw / 2, cy - bh / 2, cx + bw / 2, cy + bh / 2))
            present = {b[0] for b in bl}
            if present & {10, 11, 12, 15, 16, 17, 18, 19}:
                ip = os.path.join(img_dir, fn[:-4] + ".jpg")
                if os.path.exists(ip):
                    street_pool.append((ip, bl))

        rng.shuffle(street_pool)
        made_r, made_g = 0, 0
        idx = 0
        while (made_r < per_color or made_g < per_color) and street_pool:
            bg_path, bg_boxes = street_pool[idx % len(street_pool)]
            is_green = (made_g < per_color) and (made_r >= per_color or idx % 2 == 1)
            idx += 1
            if idx > per_color * 4:
                break
            bg = cv2.imread(bg_path)
            if bg is None:
                continue
            res = composite_turkish_pedestrian_light(bg, bg_boxes, is_green=is_green, rng=rng)
            if res is None:
                continue
            comp_img, comp_boxes = res
            tag = "green" if is_green else "red"
            stem = f"trped_{sub}_{tag}_{idx:04d}"
            img_dest = os.path.join(v2_root, "images", sub, f"{stem}.jpg")
            lbl_dest = os.path.join(v2_root, "labels", sub, f"{stem}.txt")
            if save_resized_jpg(comp_img, img_dest, max_side=640):
                write_yolo_label(lbl_dest, comp_boxes)
                if is_green:
                    made_g += 1
                else:
                    made_r += 1
        print(f"  Türkiye/Avrupa 2-lensli yaya ışığı ({sub}): yaya_kirmizi={made_r}, yaya_yesil={made_g}", flush=True)

    # 6. Nihai train_v2.txt, val_v2.txt ve blindvision30_v2.yaml
    train_list, val_list = [], []
    tr_cls_cnt: dict[int, int] = defaultdict(int)
    va_cls_cnt: dict[int, int] = defaultdict(int)
    tr_bg, va_bg = 0, 0

    for sub, target_list, cnt_map in [("train", train_list, tr_cls_cnt), ("val", val_list, va_cls_cnt)]:
        img_dir = os.path.join(v2_root, "images", sub)
        lbl_dir = os.path.join(v2_root, "labels", sub)
        for fn in sorted(os.listdir(img_dir)):
            if not fn.endswith(".jpg"):
                continue
            ip = os.path.join(img_dir, fn)
            lp = os.path.join(lbl_dir, fn[:-4] + ".txt")
            if not os.path.exists(lp) or os.path.getsize(ip) < 2000:
                continue
            present = set()
            with open(lp, "r", encoding="utf-8") as f:
                for line in f:
                    p = line.strip().split()
                    if p:
                        present.add(int(p[0]))
            target_list.append(ip.replace(os.sep, "/"))
            if not present:
                if sub == "train":
                    tr_bg += 1
                else:
                    va_bg += 1
            for c in present:
                cnt_map[c] += 1

    rng.shuffle(train_list)
    with open(os.path.join(v2_root, "train_v2.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(train_list) + "\n")
    with open(os.path.join(v2_root, "val_v2.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(val_list) + "\n")

    yaml_path = os.path.join(v2_root, "blindvision30_v2.yaml")
    yaml_lines = [
        f"path: {v2_root.replace(os.sep, '/')}",
        "train: train_v2.txt",
        "val: val_v2.txt",
        "",
        "names:",
    ]
    for i, n in enumerate(CLASSES_30):
        yaml_lines.append(f"  {i}: {n}")
    with open(yaml_path, "w", encoding="utf-8") as f:
        f.write("\n".join(yaml_lines) + "\n")

    print("\n=== NİHAİ BLINDVISION-30 v2 VERİ SETİ ===", flush=True)
    print(f"Train: {len(train_list)} görüntü (saf boş negatif: {tr_bg}) | Val: {len(val_list)} (boş: {va_bg})", flush=True)
    for c in range(len(CLASSES_30)):
        print(f"  [{c:2d}] {CLASSES_30[c]:<14}: train={tr_cls_cnt[c]:4d} | val={va_cls_cnt[c]:4d}", flush=True)

    summary = {
        "train_images": len(train_list),
        "val_images": len(val_list),
        "train_pure_bg": tr_bg,
        "num_classes": len(CLASSES_30),
        "classes": CLASSES_30,
        "train_class_counts": {CLASSES_30[c]: tr_cls_cnt[c] for c in range(len(CLASSES_30))},
        "val_class_counts": {CLASSES_30[c]: va_cls_cnt[c] for c in range(len(CLASSES_30))},
        "yaml": yaml_path,
    }
    with open(os.path.join(v2_root, "dataset_v2_summary.json"), "w", encoding="utf-8") as f:
        json.dump(summary, f, indent=2, ensure_ascii=False)
    print(f"\nYAML hazır: {yaml_path}", flush=True)


if __name__ == "__main__":
    main()
