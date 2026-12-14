"""
Prepare clean single-class 'yaya_gecidi' (crosswalk) YOLO dataset from CDSet-3434.

- Keeps ONLY class 0 (crosswalk -> yaya_gecidi), dropping class 1 (guide_arrows)
  so road arrows act as hard negatives instead of false positives.
- Adds 400 deterministic hard-negative road images (from binary_testset_1770/negative.txt)
  into train with empty label files to suppress false crosswalk alerts on normal roads.
- Leaves the remaining 1,016 negative images completely unseen for blind false-positive testing.
"""

from __future__ import annotations

import argparse
import random
import shutil
from pathlib import Path


def filter_crosswalk_only(src_label: Path, dst_label: Path) -> int:
    kept: list[str] = []
    if src_label.exists():
        for raw_line in src_label.read_text(encoding="utf-8", errors="ignore").splitlines():
            parts = raw_line.strip().split()
            if len(parts) >= 5 and parts[0] == "0":
                kept.append(" ".join(parts[:5]))
    dst_label.write_text("\n".join(kept) + ("\n" if kept else ""), encoding="utf-8")
    return len(kept)


def prepare_dataset(raw_cdset_dir: Path, out_dir: Path, hard_neg_train_count: int = 400) -> Path:
    yolo_src = raw_cdset_dir / "dataset_YOLO_format_3434"
    bin_src = raw_cdset_dir / "binary_testset_1770"

    for split in ("train", "val"):
        (out_dir / "images" / split).mkdir(parents=True, exist_ok=True)
        (out_dir / "labels" / split).mkdir(parents=True, exist_ok=True)

    train_boxes = 0
    train_images = 0
    for img_path in sorted((yolo_src / "images" / "train").glob("*.jpg")):
        dst_img = out_dir / "images" / "train" / img_path.name
        if not dst_img.exists():
            shutil.copy2(img_path, dst_img)
        lbl_src = yolo_src / "labels" / "train" / f"{img_path.stem}.txt"
        lbl_dst = out_dir / "labels" / "train" / f"{img_path.stem}.txt"
        train_boxes += filter_crosswalk_only(lbl_src, lbl_dst)
        train_images += 1

    val_boxes = 0
    val_images = 0
    for img_path in sorted((yolo_src / "images" / "test").glob("*.jpg")):
        dst_img = out_dir / "images" / "val" / img_path.name
        if not dst_img.exists():
            shutil.copy2(img_path, dst_img)
        lbl_src = yolo_src / "labels" / "test" / f"{img_path.stem}.txt"
        lbl_dst = out_dir / "labels" / "val" / f"{img_path.stem}.txt"
        val_boxes += filter_crosswalk_only(lbl_src, lbl_dst)
        val_images += 1

    # Split hard negatives deterministically: 400 for train, rest for blind evaluation
    neg_names = [
        line.strip()
        for line in (bin_src / "negative.txt").read_text(encoding="utf-8").splitlines()
        if line.strip()
    ]
    rng = random.Random(42)
    rng.shuffle(neg_names)
    train_negs = neg_names[:hard_neg_train_count]
    blind_negs = neg_names[hard_neg_train_count:]

    added_negs = 0
    for name in train_negs:
        src_img = bin_src / "Images" / name
        if not src_img.exists():
            continue
        dst_name = f"hardneg_{name}"
        dst_img = out_dir / "images" / "train" / dst_name
        if not dst_img.exists():
            shutil.copy2(src_img, dst_img)
        (out_dir / "labels" / "train" / f"{Path(dst_name).stem}.txt").write_text("", encoding="utf-8")
        added_negs += 1

    blind_list_path = out_dir / "blind_negatives.txt"
    blind_list_path.write_text("\n".join(blind_negs) + "\n", encoding="utf-8")

    yaml_path = out_dir / "yaya_gecidi.yaml"
    yaml_content = (
        f"path: {out_dir.as_posix()}\n"
        f"train: images/train\n"
        f"val: images/val\n"
        f"names:\n"
        f"  0: yaya_gecidi\n"
    )
    yaml_path.write_text(yaml_content, encoding="utf-8")

    print(
        f"Dataset ready at {out_dir}\n"
        f"  train: {train_images} CDSet + {added_negs} hard-negatives = {train_images + added_negs} images ({train_boxes} crosswalk boxes)\n"
        f"  val:   {val_images} images ({val_boxes} crosswalk boxes)\n"
        f"  blind_negatives held out: {len(blind_negs)} images"
    )
    return yaml_path


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--raw", type=Path, required=True, help="Path to extracted CDSet directory")
    parser.add_argument("--out", type=Path, required=True, help="Output YOLO dataset directory")
    parser.add_argument("--hard-neg", type=int, default=400)
    args = parser.parse_args()
    prepare_dataset(args.raw, args.out, args.hard_neg)
