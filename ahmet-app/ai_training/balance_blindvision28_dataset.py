"""
BlindVision-28 — Nadir Sınıf Tamamlama & Kritik Engel Oversampling Betiği.

1. İlk kotada eksik kalan sınıfları (kamyon, bisiklet, köpek, kedi, ekran_cihaz)
   Open Images V7 havuzundan tamamlayarak her 28 sınıfta sağlıklı eğitim örneği sağlar.
2. `train_balanced.txt` oluşturarak kritik görme engelli engellerini (merdiven 3x,
   trafik_isigi 3x, dur_tabelasi 3x, korkuluk 2x, cop_kutusu 2x, direk 2x)
   diskte kopya üretmeden her epoch farklı veri çoğaltmasıyla daha sık eğitir.
3. `val_clean.txt` doğrulama kümesini %100 tekil ve dengeli tutar.
"""
from __future__ import annotations

import json
import os
import random
import sys
import time
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor, as_completed

from build_blindvision28_dataset import (
    CLASSES_28,
    download_and_save_one,
    load_mid_map,
    parse_annotations,
)

TOPUP_TARGETS: dict[int, int] = {
    17: 160,  # kamyon
    18: 180,  # bisiklet
    20: 160,  # kopek
    21: 140,  # kedi
    26: 180,  # ekran_cihaz
}

# Kritik görme engelli sınıfları için eğitim listesi tekrar (oversampling) katsayıları
OVERSAMPLE_MULTIPLIERS: dict[int, int] = {
    0: 3,   # merdiven
    11: 3,  # trafik_isigi
    12: 3,  # dur_tabelasi
    9: 2,   # korkuluk
    10: 2,  # direk
    13: 2,  # cop_kutusu
}


def scan_existing(ds_root: str) -> tuple[set[str], dict[int, int]]:
    existing_stems: set[str] = set()
    cls_counts: dict[int, int] = defaultdict(int)
    for sub in ("train", "val"):
        lbl_dir = os.path.join(ds_root, "labels", sub)
        if not os.path.isdir(lbl_dir):
            continue
        for fn in os.listdir(lbl_dir):
            if not fn.endswith(".txt"):
                continue
            stem = fn[:-4]
            img_path = os.path.join(ds_root, "images", sub, stem + ".jpg")
            if not os.path.exists(img_path):
                continue
            existing_stems.add(stem)
            present: set[int] = set()
            with open(os.path.join(lbl_dir, fn), "r", encoding="utf-8") as f:
                for line in f:
                    parts = line.strip().split()
                    if parts:
                        present.add(int(parts[0]))
            for c in present:
                cls_counts[c] += 1
    return existing_stems, cls_counts


def main() -> None:
    ds_root = sys.argv[1] if len(sys.argv) > 1 else os.path.abspath("./blindvision28_dataset")
    meta_dir = os.path.join(ds_root, "meta")
    rng = random.Random(123)

    existing_stems, cls_counts = scan_existing(ds_root)
    print(f"Mevcut indirilen görüntü sayısı: {len(existing_stems)}")

    # 1. Eksik kalan 5 sınıfı tamamla
    need_any = any(cls_counts[c] < target for c, target in TOPUP_TARGETS.items())
    if need_any:
        mid_to_cls = load_mid_map(os.path.join(meta_dir, "class-descriptions-boxable.csv"))
        image_boxes = parse_annotations(meta_dir, mid_to_cls)

        cls_pool: dict[int, list[tuple[str, str]]] = defaultdict(list)
        for (split, img_id), boxes in image_boxes.items():
            stem = f"{split}_{img_id}"
            if stem in existing_stems:
                continue
            for c in {b[0] for b in boxes}:
                if c in TOPUP_TARGETS:
                    cls_pool[c].append((split, img_id))

        to_add: list[tuple[str, str]] = []
        added_set: set[tuple[str, str]] = set()
        for c, target in TOPUP_TARGETS.items():
            need = max(0, target - cls_counts[c])
            pool = [k for k in cls_pool[c] if k not in added_set]
            rng.shuffle(pool)
            for key in pool[:need]:
                added_set.add(key)
                to_add.append(key)
                for bc in {b[0] for b in image_boxes[key]}:
                    cls_counts[bc] += 1

        if to_add:
            rng.shuffle(to_add)
            val_n = max(1, int(len(to_add) * 0.15))
            tasks = []
            for idx, (split, img_id) in enumerate(to_add):
                sub = "val" if idx < val_n else "train"
                tasks.append((split, img_id, sub, image_boxes[(split, img_id)], ds_root))

            print(f"Eksik 5 sınıf için {len(tasks)} ek görüntü indiriliyor (8 iş parçacığı)...")
            t0 = time.time()
            ok = 0
            with ThreadPoolExecutor(max_workers=8) as ex:
                futs = [ex.submit(download_and_save_one, t) for t in tasks]
                for i, fut in enumerate(as_completed(futs), 1):
                    if fut.result():
                        ok += 1
                    if i % 150 == 0 or i == len(tasks):
                        print(f"  [{i}/{len(tasks)}] başarılı={ok} ({time.time()-t0:.0f}s)", flush=True)

    # 2. Nihai istatistikleri oku ve train_balanced.txt + val_clean.txt oluştur
    train_lines: list[str] = []
    val_lines: list[str] = []
    final_train_cls: dict[int, int] = defaultdict(int)
    final_val_cls: dict[int, int] = defaultdict(int)
    raw_train_unique = 0

    for sub in ("train", "val"):
        img_dir = os.path.join(ds_root, "images", sub)
        lbl_dir = os.path.join(ds_root, "labels", sub)
        for fn in sorted(os.listdir(img_dir)):
            if not fn.endswith(".jpg"):
                continue
            stem = fn[:-4]
            img_path = os.path.join(img_dir, fn)
            lbl_path = os.path.join(lbl_dir, stem + ".txt")
            if not os.path.exists(lbl_path) or os.path.getsize(img_path) < 2000:
                continue
            present: set[int] = set()
            with open(lbl_path, "r", encoding="utf-8") as f:
                for line in f:
                    parts = line.strip().split()
                    if parts:
                        present.add(int(parts[0]))
            if not present:
                continue

            norm_img = img_path.replace(os.sep, "/")
            if sub == "val":
                val_lines.append(norm_img)
                for c in present:
                    final_val_cls[c] += 1
            else:
                raw_train_unique += 1
                mult = max((OVERSAMPLE_MULTIPLIERS.get(c, 1) for c in present), default=1)
                for _ in range(mult):
                    train_lines.append(norm_img)
                for c in present:
                    final_train_cls[c] += mult

    rng.shuffle(train_lines)
    train_txt = os.path.join(ds_root, "train_balanced.txt")
    val_txt = os.path.join(ds_root, "val_clean.txt")
    with open(train_txt, "w", encoding="utf-8") as f:
        f.write("\n".join(train_lines) + "\n")
    with open(val_txt, "w", encoding="utf-8") as f:
        f.write("\n".join(val_lines) + "\n")

    yaml_path = os.path.join(ds_root, "blindvision28.yaml")
    yaml_lines = [
        f"path: {ds_root.replace(os.sep, '/')}",
        "train: train_balanced.txt",
        "val: val_clean.txt",
        "",
        "names:",
    ]
    for i, name in enumerate(CLASSES_28):
        yaml_lines.append(f"  {i}: {name}")
    with open(yaml_path, "w", encoding="utf-8") as f:
        f.write("\n".join(yaml_lines) + "\n")

    print(f"\n=== Nihai Dengeli BlindVision-28 Veri Seti ===")
    print(f"Tekil Eğitim: {raw_train_unique} -> Oversampled Epoch Girdisi: {len(train_lines)}")
    print(f"Tekil Doğrulama (Val): {len(val_lines)}")
    for c in range(len(CLASSES_28)):
        print(f"  [{c:2d}] {CLASSES_28[c]:<14}: train_eff={final_train_cls[c]:4d} | val={final_val_cls[c]:3d}")

    summary = {
        "unique_train_images": raw_train_unique,
        "effective_train_entries": len(train_lines),
        "val_images": len(val_lines),
        "num_classes": len(CLASSES_28),
        "yaml": yaml_path,
    }
    with open(os.path.join(ds_root, "dataset_summary.json"), "w", encoding="utf-8") as f:
        json.dump(summary, f, indent=2, ensure_ascii=False)


if __name__ == "__main__":
    main()
