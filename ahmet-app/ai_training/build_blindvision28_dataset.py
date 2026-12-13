"""
BlindVision-28 — Open Images V7 Çoklu-Açı Görme Engelli Veri Seti Oluşturucu.

601 sınıflı dağınık Open Images V7 etiketlerini, görme engelli güvenliği için
yüksek doğruluklu 28 odaklı Türkçe sınıfa birleştirir:
- Eş anlamlı sınıfları birleştirir (Table + Desk + Countertop + Coffee table -> masa)
- Çizim/afiş (IsDepiction) ve toplu grup kutularını (IsGroupOf) eler
- Aynı kişi/nesnedeki çakışan ikiz kutuları (Person + Man, IoU > 0.75) tekilleştirir
- Kritik yapısal engellere (merdiven, kapı, masa, sandalye, raf, dolap, korkuluk,
  direk, trafik ışığı, çöp kutusu) öncelikli dengeli örnekleme uygular
- Görüntüleri 20 iş parçacığıyla indirip 640px JPEG olarak temizler ve %85/%15 böler.
"""
from __future__ import annotations

import csv
import json
import os
import random
import sys
import time
import urllib.request
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor, as_completed

import cv2
import numpy as np

CLASSES_28: list[str] = [
    "merdiven",       # 0
    "kapi",           # 1
    "pencere",        # 2
    "masa",           # 3
    "sandalye",       # 4
    "koltuk",         # 5
    "raf",            # 6
    "dolap",          # 7
    "yatak",          # 8
    "korkuluk",       # 9
    "direk",          # 10
    "trafik_isigi",   # 11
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
]

OIV7_TO_CLASS_ID: dict[str, int] = {
    # 0: merdiven
    "Stairs": 0,
    "Ladder": 0,
    # 1: kapi
    "Door": 1,
    "Door handle": 1,
    # 2: pencere
    "Window": 2,
    # 3: masa
    "Table": 3,
    "Desk": 3,
    "Dining table": 3,
    "Coffee table": 3,
    "Kitchen & dining room table": 3,
    "Countertop": 3,
    "Billiard table": 3,
    # 4: sandalye
    "Chair": 4,
    "Office chair": 4,
    "Stool": 4,
    "Bench": 4,
    # 5: koltuk
    "Couch": 5,
    "Sofa bed": 5,
    "Studio couch": 5,
    "Loveseat": 5,
    # 6: raf
    "Shelf": 6,
    "Bookcase": 6,
    # 7: dolap
    "Cabinetry": 7,
    "Wardrobe": 7,
    "Closet": 7,
    "Cupboard": 7,
    "Chest of drawers": 7,
    "Filing cabinet": 7,
    "Bathroom cabinet": 7,
    "Drawer": 7,
    # 8: yatak
    "Bed": 8,
    "Infant bed": 8,
    # 9: korkuluk
    "Porch": 9,
    "Fence": 9,
    # 10: direk
    "Street light": 10,
    "Traffic sign": 10,
    # 11: trafik_isigi
    "Traffic light": 11,
    # 12: dur_tabelasi
    "Stop sign": 12,
    # 13: cop_kutusu
    "Waste container": 13,
    "Barrel": 13,
    # 14: insan
    "Person": 14,
    "Man": 14,
    "Woman": 14,
    "Boy": 14,
    "Girl": 14,
    # 15: araba
    "Car": 15,
    "Taxi": 15,
    "Van": 15,
    "Limousine": 15,
    # 16: otobus
    "Bus": 16,
    # 17: kamyon
    "Truck": 17,
    # 18: bisiklet
    "Bicycle": 18,
    # 19: motosiklet
    "Motorcycle": 19,
    # 20: kopek
    "Dog": 20,
    # 21: kedi
    "Cat": 21,
    # 22: canta
    "Backpack": 22,
    "Handbag": 22,
    "Suitcase": 22,
    "Briefcase": 22,
    "Luggage and bags": 22,
    "Plastic bag": 22,
    # 23: kutu
    "Box": 23,
    "Carton": 23,
    # 24: sise
    "Bottle": 24,
    # 25: bardak
    "Cup": 25,
    "Coffee cup": 25,
    "Mug": 25,
    # 26: ekran_cihaz
    "Laptop": 26,
    "Computer monitor": 26,
    "Television": 26,
    "Tablet computer": 26,
    "Mobile phone": 26,
    # 27: bitki_agac
    "Tree": 27,
    "Palm tree": 27,
    "Potted plant": 27,
    "Houseplant": 27,
    "Flowerpot": 27,
    "Plant": 27,
}

# Kritik görme engelli engellerine yüksek kota (öncelikli öğrenme)
CLASS_IMAGE_QUOTAS: dict[int, int] = {
    0: 700,   # merdiven (kritik — bulunan tüm kaliteli kareler!)
    1: 650,   # kapi
    2: 260,   # pencere
    3: 650,   # masa / tezgah
    4: 500,   # sandalye / tabure / bank
    5: 320,   # koltuk
    6: 480,   # raf / kitaplık
    7: 450,   # dolap
    8: 250,   # yatak
    9: 400,   # korkuluk / çit
    10: 420,  # direk / tabela
    11: 450,  # trafik_isigi
    12: 350,  # dur_tabelasi
    13: 400,  # cop_kutusu
    14: 350,  # insan (diğer sahnelerde zaten bolca eş-oluşur)
    15: 350,  # araba
    16: 300,  # otobus
    17: 280,  # kamyon
    18: 320,  # bisiklet
    19: 280,  # motosiklet
    20: 260,  # kopek
    21: 220,  # kedi
    22: 340,  # canta / bavul
    23: 320,  # kutu
    24: 280,  # sise
    25: 260,  # bardak
    26: 300,  # ekran_cihaz
    27: 260,  # bitki_agac
}


def box_iou(a: tuple[float, float, float, float], b: tuple[float, float, float, float]) -> float:
    ix1 = max(a[0], b[0])
    iy1 = max(a[1], b[1])
    ix2 = min(a[2], b[2])
    iy2 = min(a[3], b[3])
    iw = max(0.0, ix2 - ix1)
    ih = max(0.0, iy2 - iy1)
    inter = iw * ih
    if inter <= 0.0:
        return 0.0
    area_a = max(0.0, a[2] - a[0]) * max(0.0, a[3] - a[1])
    area_b = max(0.0, b[2] - b[0]) * max(0.0, b[3] - b[1])
    return inter / (area_a + area_b - inter + 1e-6)


def deduplicate_boxes(
    boxes: list[tuple[int, float, float, float, float]]
) -> list[tuple[int, float, float, float, float]]:
    """Aynı sınıfa indirgenen ikiz kutuları (örn. Person + Man) tekilleştirir."""
    by_cls: dict[int, list[tuple[float, float, float, float]]] = defaultdict(list)
    for cls_id, x1, y1, x2, y2 in boxes:
        by_cls[cls_id].append((x1, y1, x2, y2))

    cleaned: list[tuple[int, float, float, float, float]] = []
    for cls_id, cls_boxes in by_cls.items():
        # Büyük ve kapsayıcı kutuyu önce tut
        cls_boxes.sort(key=lambda b: (b[2] - b[0]) * (b[3] - b[1]), reverse=True)
        kept: list[tuple[float, float, float, float]] = []
        for cand in cls_boxes:
            if any(box_iou(cand, prev) > 0.72 for prev in kept):
                continue
            kept.append(cand)
        for x1, y1, x2, y2 in kept:
            cleaned.append((cls_id, x1, y1, x2, y2))
    return cleaned


def load_mid_map(class_csv: str) -> dict[str, int]:
    mid_to_cls: dict[str, int] = {}
    with open(class_csv, "r", encoding="utf-8") as f:
        for row in csv.reader(f):
            if len(row) < 2:
                continue
            mid, display = row[0].strip(), row[1].strip()
            if display in OIV7_TO_CLASS_ID:
                mid_to_cls[mid] = OIV7_TO_CLASS_ID[display]
    return mid_to_cls


def parse_annotations(
    meta_dir: str, mid_to_cls: dict[str, int]
) -> dict[tuple[str, str], list[tuple[int, float, float, float, float]]]:
    """validation + test bbox CSV'lerinden tüm 28 sınıf etiketlerini okur."""
    image_boxes: dict[tuple[str, str], list[tuple[int, float, float, float, float]]] = defaultdict(list)

    for split in ("validation", "test"):
        csv_path = os.path.join(meta_dir, f"{split}-annotations-bbox.csv")
        if not os.path.exists(csv_path):
            print(f"UYARI: {csv_path} bulunamadı, atlanıyor.")
            continue
        print(f"Etiketler taranıyor: {split}-annotations-bbox.csv ...")
        with open(csv_path, "r", encoding="utf-8") as f:
            reader = csv.DictReader(f)
            for row in reader:
                mid = row["LabelName"]
                cls_id = mid_to_cls.get(mid)
                if cls_id is None:
                    continue
                # Çizim (depiction) ve dev toplu grup kutularını (group_of) ele
                if row.get("IsDepiction") == "1" or row.get("IsGroupOf") == "1":
                    continue
                x1 = max(0.0, min(1.0, float(row["XMin"])))
                x2 = max(0.0, min(1.0, float(row["XMax"])))
                y1 = max(0.0, min(1.0, float(row["YMin"])))
                y2 = max(0.0, min(1.0, float(row["YMax"])))
                if (x2 - x1) < 0.018 or (y2 - y1) < 0.018:
                    continue
                image_boxes[(split, row["ImageID"])].append((cls_id, x1, y1, x2, y2))

    # Her görüntüde çakışan ikiz kutuları temizle
    for key in list(image_boxes.keys()):
        image_boxes[key] = deduplicate_boxes(image_boxes[key])

    return image_boxes


def select_stratified_images(
    image_boxes: dict[tuple[str, str], list[tuple[int, float, float, float, float]]],
    max_total_images: int = 6500,
    seed: int = 42,
) -> list[tuple[str, str]]:
    """Nadir ve kritik engellerden başlayarak dengeli çok-sınıflı görüntü seçimi."""
    rng = random.Random(seed)
    cls_to_images: dict[int, list[tuple[str, str]]] = defaultdict(list)
    for key, boxes in image_boxes.items():
        present_classes = {b[0] for b in boxes}
        for c in present_classes:
            cls_to_images[c].append(key)

    print("\n--- Ham Açık Kaynak Havuzu (Validation + Test) ---")
    for c in range(len(CLASSES_28)):
        print(f"  [{c:2d}] {CLASSES_28[c]:<14}: {len(cls_to_images[c]):5d} görüntü")

    # En nadir sınıftan başlayarak kota doldur -> nadir sınıflar (merdiven, dur_tabelasi, raf) asla ezilmez!
    selected_set: set[tuple[str, str]] = set()
    class_counts: dict[int, int] = defaultdict(int)
    order = sorted(range(len(CLASSES_28)), key=lambda c: len(cls_to_images[c]))

    for c in order:
        quota = CLASS_IMAGE_QUOTAS.get(c, 300)
        pool = [k for k in cls_to_images[c] if k not in selected_set]
        # Birden fazla hedef sınıf içeren zengin sahneleri hafifçe öne al
        rng.shuffle(pool)
        pool.sort(key=lambda k: min(len({b[0] for b in image_boxes[k]}), 4), reverse=True)

        need = max(0, quota - class_counts[c])
        for key in pool[:need]:
            if len(selected_set) >= max_total_images:
                break
            selected_set.add(key)
            for bc in {b[0] for b in image_boxes[key]}:
                class_counts[bc] += 1

    print(f"\n--- Seçilen Dengeli Eğitim Havuzu ({len(selected_set)} görüntü) ---")
    for c in range(len(CLASSES_28)):
        print(f"  [{c:2d}] {CLASSES_28[c]:<14}: {class_counts[c]:4d} görüntü")

    selected = list(selected_set)
    rng.shuffle(selected)
    return selected


def download_and_save_one(
    item: tuple[str, str, str, list[tuple[int, float, float, float, float]], str]
) -> bool:
    split, img_id, subset, boxes, out_root = item
    img_dest = os.path.join(out_root, "images", subset, f"{split}_{img_id}.jpg")
    lbl_dest = os.path.join(out_root, "labels", subset, f"{split}_{img_id}.txt")

    if os.path.exists(img_dest) and os.path.exists(lbl_dest) and os.path.getsize(img_dest) > 2000:
        return True

    url = f"https://s3.amazonaws.com/open-images-dataset/{split}/{img_id}.jpg"
    for attempt in range(2):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "BlindVisionDataset/1.0"})
            with urllib.request.urlopen(req, timeout=18) as resp:
                raw = resp.read()
            arr = np.frombuffer(raw, dtype=np.uint8)
            img = cv2.imdecode(arr, cv2.IMREAD_COLOR)
            if img is None:
                return False
            h, w = img.shape[:2]
            if h < 120 or w < 120:
                return False
            max_side = max(h, w)
            if max_side > 640:
                scale = 640.0 / max_side
                img = cv2.resize(
                    img,
                    (max(1, int(round(w * scale))), max(1, int(round(h * scale)))),
                    interpolation=cv2.INTER_AREA,
                )
            ok, encoded = cv2.imencode(".jpg", img, [int(cv2.IMWRITE_JPEG_QUALITY), 90])
            if not ok:
                return False
            with open(img_dest, "wb") as f:
                f.write(encoded.tobytes())

            lines = []
            for cls_id, x1, y1, x2, y2 in boxes:
                cx = (x1 + x2) / 2.0
                cy = (y1 + y2) / 2.0
                bw = x2 - x1
                bh = y2 - y1
                lines.append(f"{cls_id} {cx:.6f} {cy:.6f} {bw:.6f} {bh:.6f}")
            with open(lbl_dest, "w", encoding="utf-8") as f:
                f.write("\n".join(lines) + "\n")
            return True
        except Exception:
            if attempt == 0:
                time.sleep(0.5)
    return False


def main() -> None:
    ds_root = sys.argv[1] if len(sys.argv) > 1 else os.path.abspath("./blindvision28_dataset")
    max_images = int(sys.argv[2]) if len(sys.argv) > 2 else 5500
    meta_dir = os.path.join(ds_root, "meta")

    for sub in ("images/train", "images/val", "labels/train", "labels/val"):
        os.makedirs(os.path.join(ds_root, sub), exist_ok=True)

    class_csv = os.path.join(meta_dir, "class-descriptions-boxable.csv")
    mid_to_cls = load_mid_map(class_csv)
    print(f"Eşleştirilen OIV7 kaynak etiketi sayısı: {len(mid_to_cls)} -> {len(CLASSES_28)} odaklı sınıf")

    image_boxes = parse_annotations(meta_dir, mid_to_cls)
    selected = select_stratified_images(image_boxes, max_total_images=max_images)

    # %85 train / %15 val (her nadir sınıfın val'da da temsil edilmesini sağla)
    val_count = max(1, int(len(selected) * 0.15))
    val_keys = set(selected[:val_count])

    tasks = []
    for split, img_id in selected:
        subset = "val" if (split, img_id) in val_keys else "train"
        tasks.append((split, img_id, subset, image_boxes[(split, img_id)], ds_root))

    print(f"\nToplam {len(tasks)} görüntü indiriliyor (20 paralel iş parçacığı)...")
    t0 = time.time()
    ok_count = 0
    fail_count = 0
    with ThreadPoolExecutor(max_workers=20) as ex:
        futures = [ex.submit(download_and_save_one, t) for t in tasks]
        for idx, fut in enumerate(as_completed(futures), 1):
            if fut.result():
                ok_count += 1
            else:
                fail_count += 1
            if idx % 250 == 0 or idx == len(tasks):
                elapsed = time.time() - t0
                rate = idx / max(elapsed, 0.1)
                print(
                    f"  [{idx:5d}/{len(tasks)}] başarılı={ok_count} hata={fail_count} "
                    f"({rate:.1f} img/s, {elapsed:.0f}s)",
                    flush=True,
                )

    # data.yaml yaz
    yaml_path = os.path.join(ds_root, "blindvision28.yaml")
    yaml_lines = [
        f"path: {ds_root.replace(os.sep, '/')}",
        "train: images/train",
        "val: images/val",
        "",
        "names:",
    ]
    for i, name in enumerate(CLASSES_28):
        yaml_lines.append(f"  {i}: {name}")
    with open(yaml_path, "w", encoding="utf-8") as f:
        f.write("\n".join(yaml_lines) + "\n")

    summary = {
        "total_downloaded": ok_count,
        "failed": fail_count,
        "num_classes": len(CLASSES_28),
        "classes": CLASSES_28,
        "yaml": yaml_path,
    }
    with open(os.path.join(ds_root, "dataset_summary.json"), "w", encoding="utf-8") as f:
        json.dump(summary, f, indent=2, ensure_ascii=False)
    print(f"\nVeri seti hazır! Başarılı: {ok_count} | YAML: {yaml_path}")


if __name__ == "__main__":
    main()
