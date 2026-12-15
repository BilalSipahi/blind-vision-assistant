"""
7 Sınıflı (5, 10, 20, 50, 100, 200 TL + 'not_money') YOLOv11n-cls Banknot Doğrulayıcı Eğitim Script'i.

Bu script, el/masa/telefon/kart/kitap gibi para-dışı nesneleri reddedebilen yeni bir
Aşama-2 banknot sınıflandırıcısı eğitir, TFLite formatına çevirir ve `--install`
verilirse mevcut 6 sınıflı modeli yedekleyip yerine kurar.

Önce veri toplayın:
  python collect_training_data.py --source 0
  # veya hazır klasörden:
  python collect_training_data.py --import-dir C:\\fotolar\\not_money --label not_money

Sonra eğitin:
  python train_not_money.py --epochs 30 --imgsz 224
  # Eğitip doğrudan models/ klasörüne kurmak için:
  python train_not_money.py --epochs 30 --imgsz 224 --install
"""

from __future__ import annotations

import argparse
import json
import shutil
import sys
from pathlib import Path
from typing import Dict, List, Optional

from yolo_detector import (
    BANKNOTE_CLS_CODES_7,
    DEFAULT_BANKNOTE_CLS_LABELS,
    DEFAULT_BANKNOTE_CLS_TFLITE,
    NOT_MONEY_CODE,
)

BASE_DIR = Path(__file__).resolve().parent
DEFAULT_DATASET_DIR = BASE_DIR / "dataset_banknote_cls"
DEFAULT_RUNS_DIR = BASE_DIR / "runs_not_money_cls"


def validate_dataset(dataset_dir: Path, min_per_class: int = 10) -> tuple[bool, Dict[str, tuple[int, int]]]:
    stats: Dict[str, tuple[int, int]] = {}
    ok = True
    for cls_name in BANKNOTE_CLS_CODES_7:
        tr_dir = dataset_dir / "train" / cls_name
        va_dir = dataset_dir / "val" / cls_name
        tr_n = len([p for p in tr_dir.glob("*") if p.is_file()]) if tr_dir.exists() else 0
        va_n = len([p for p in va_dir.glob("*") if p.is_file()]) if va_dir.exists() else 0
        stats[cls_name] = (tr_n, va_n)
        if tr_n < min_per_class or va_n < max(2, min_per_class // 5):
            ok = False
    return ok, stats


def print_dataset_table(stats: Dict[str, tuple[int, int]]) -> None:
    print("\n=== Veri Seti Dagilimi (7 Sinif) ===")
    tot_tr = tot_va = 0
    for cls_name, (tr_n, va_n) in stats.items():
        tot_tr += tr_n
        tot_va += va_n
        print(f"  {cls_name:<12} | train: {tr_n:>4} | val: {va_n:>4}")
    print(f"  {'TOPLAM':<12} | train: {tot_tr:>4} | val: {tot_va:>4}\n")


def export_to_tflite(best_pt: Path, imgsz: int) -> Optional[Path]:
    from ultralytics import YOLO

    model = YOLO(str(best_pt))
    try:
        exported = model.export(format="tflite", imgsz=imgsz)
        exp_path = Path(str(exported))
        if exp_path.is_dir():
            cands = sorted(exp_path.glob("*float32.tflite")) or sorted(exp_path.glob("*.tflite"))
            return cands[0] if cands else None
        if exp_path.exists():
            return exp_path
    except Exception as exc:
        print(f"[UYARI] Ultralytics TFLite export basarisiz oldu: {exc}")
        print("        Ipucu: TFLite donusumu icin ek paket gerekebilir: pip install onnx2tf tensorflow")
    return None


def train_model(
    dataset_dir: Path,
    base_weights: str,
    epochs: int,
    imgsz: int,
    batch: int,
    min_per_class: int,
    install_model: bool,
) -> int:
    ok, stats = validate_dataset(dataset_dir, min_per_class=min_per_class)
    print_dataset_table(stats)
    if not ok:
        print(f"[HATA] Her sinifta en az {min_per_class} train ve {max(2, min_per_class // 5)} val goruntusu olmalidir!")
        print("       Once 'python collect_training_data.py --source 0' ile eksik siniflari toplayin.")
        return 1

    import torch
    from ultralytics import YOLO

    device = "0" if torch.cuda.is_available() else "cpu"
    print(f"[Egitim] Cihaz: {device} | Taban model: {base_weights} | Epochs: {epochs} | Boyut: {imgsz}x{imgsz}")

    model = YOLO(base_weights)
    results = model.train(
        data=str(dataset_dir),
        epochs=epochs,
        imgsz=imgsz,
        batch=batch,
        device=device,
        project=str(DEFAULT_RUNS_DIR),
        name="banknote_7cls",
        exist_ok=True,
        # Gercek telefon kamerasi isik/aci degisimlerine dayanikli augmentation
        hsv_h=0.015,
        hsv_s=0.35,
        hsv_v=0.35,
        degrees=25.0,
        fliplr=0.5,
        flipud=0.3,
        erasing=0.2,
        patience=10,
        verbose=True,
    )

    save_dir = Path(results.save_dir)
    best_pt = save_dir / "weights" / "best.pt"
    if not best_pt.exists():
        print(f"[HATA] Egitilmis agirlik bulunamadi: {best_pt}")
        return 1

    # Dogrulama ozeti ve sinif sirasi
    trained = YOLO(str(best_pt))
    val_metrics = trained.val(data=str(dataset_dir), imgsz=imgsz, device=device)
    names_map = trained.names
    ordered_labels = [names_map[i] for i in sorted(names_map.keys())]
    print(f"\n[Sonuc] Top-1 Dogruluk: %{val_metrics.top1 * 100:.2f} | Sinif sirasi: {ordered_labels}")
    if NOT_MONEY_CODE not in ordered_labels:
        print(f"[UYARI] '{NOT_MONEY_CODE}' sinifi model etiketlerinde bulunamadi!")

    # TFLite donusumu
    tflite_path = export_to_tflite(best_pt, imgsz=imgsz)
    if tflite_path is None:
        print(f"[Bilgi] PyTorch modeli hazir: {best_pt}")
        return 0

    print(f"[Export] Yeni TFLite modeli olusturuldu: {tflite_path} ({tflite_path.stat().st_size / 1e6:.2f} MB)")

    if install_model:
        backup_path = DEFAULT_BANKNOTE_CLS_TFLITE.with_name("tr_banknotes_cls_yolo11.backup6.tflite")
        if DEFAULT_BANKNOTE_CLS_TFLITE.exists() and not backup_path.exists():
            shutil.copy2(DEFAULT_BANKNOTE_CLS_TFLITE, backup_path)
            print(f"[Yedek] Eski 6 sinifli model yedeklendi: {backup_path.name}")
        shutil.copy2(tflite_path, DEFAULT_BANKNOTE_CLS_TFLITE)
        DEFAULT_BANKNOTE_CLS_LABELS.write_text(
            json.dumps(ordered_labels, indent=2, ensure_ascii=False),
            encoding="utf-8",
        )
        print(f"[KURULDU] Yeni 7 sinifli model aktif: {DEFAULT_BANKNOTE_CLS_TFLITE}")
        print(f"[KURULDU] Etiket haritasi kaydedildi: {DEFAULT_BANKNOTE_CLS_LABELS}")
    else:
        print("[Bilgi] Modeli devreye almak icin '--install' ile tekrar calistirin veya")
        print(f"        {tflite_path} dosyasini {DEFAULT_BANKNOTE_CLS_TFLITE} uzerine kopyalayin.")

    return 0


def build_arg_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description="7 sinifli (not_money dahil) YOLOv11n-cls banknot siniflandirici egitimi.")
    p.add_argument("--dataset", default=str(DEFAULT_DATASET_DIR), help="Veri seti klasoru (varsayilan: dataset_banknote_cls)")
    p.add_argument("--weights", default="yolo11n-cls.pt", help="Baslangic agirliklari (varsayilan: yolo11n-cls.pt)")
    p.add_argument("--epochs", type=int, default=30, help="Epoch sayisi (varsayilan: 30)")
    p.add_argument("--imgsz", type=int, default=224, help="Giris boyutu (varsayilan: 224)")
    p.add_argument("--batch", type=int, default=16, help="Batch boyutu (varsayilan: 16)")
    p.add_argument("--min-per-class", type=int, default=10, help="Sinif basina minimum egitim goruntusu")
    p.add_argument("--install", action="store_true", help="Egitilen TFLite modelini otomatik models/ icine kur")
    p.add_argument("--check-only", action="store_true", help="Egitim baslatmadan sadece veri seti dagilimini kontrol et")
    return p


def main(argv: Optional[List[str]] = None) -> int:
    args = build_arg_parser().parse_args(argv)
    dataset_dir = Path(args.dataset)
    if args.check_only:
        ok, stats = validate_dataset(dataset_dir, min_per_class=args.min_per_class)
        print_dataset_table(stats)
        print("DURUM:", "EGITIME HAZIR" if ok else "EKSIK VERI VAR")
        return 0 if ok else 1
    return train_model(
        dataset_dir=dataset_dir,
        base_weights=args.weights,
        epochs=args.epochs,
        imgsz=args.imgsz,
        batch=args.batch,
        min_per_class=args.min_per_class,
        install_model=args.install,
    )


if __name__ == "__main__":
    sys.exit(main())
