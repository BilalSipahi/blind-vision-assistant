import json
import math
import time
from pathlib import Path
import cv2
import numpy as np
import torch
import torch.nn as nn
from torch.utils.data import DataLoader, WeightedRandomSampler
from torchvision import datasets, transforms
import timm

SCRATCH = Path(r"C:\Users\ameli\.gemini\antigravity\brain\c43c4ac1-b237-405c-b3de-560949702d6c\scratch")
BASE = SCRATCH / "currency_v2"
CLS_DS = BASE / "cls_ds"
OUT_DIR = BASE / "stage2_models"
OUT_DIR.mkdir(parents=True, exist_ok=True)

CLASSES_13 = [
    "coin_5", "coin_10", "coin_25", "coin_50", "coin_100", "coin_500",
    "banknote_5", "banknote_10", "banknote_20", "banknote_50", "banknote_100", "banknote_200",
    "NOT_MONEY",
]

class FixedOrderImageFolder(datasets.ImageFolder):
    def find_classes(self, directory):
        return CLASSES_13, {c: i for i, c in enumerate(CLASSES_13)}

def make_loaders(batch_size=48):
    # Note: We use [0, 1] normalization (mean=0, std=1) OR ImageNet norm — let's use exact [0, 1] simple
    # scaling (mean=0.5, std=0.5) or ImageNet norm; Mobile/TFLite is super clean & bug-free with ImageNet norm
    # baked right into the PyTorch wrapper before ONNX/TFLite export so Android feeds plain [0, 1] RGB floats!
    train_tf = transforms.Compose([
        transforms.Resize((224, 224)),
        transforms.RandomApply([transforms.ColorJitter(brightness=0.35, contrast=0.35, saturation=0.30, hue=0.04)], p=0.75),
        transforms.RandomHorizontalFlip(p=0.3),
        transforms.RandomVerticalFlip(p=0.3),
        transforms.RandomRotation(degrees=180, fill=(114, 114, 114)),
        transforms.RandomApply([transforms.GaussianBlur(kernel_size=3, sigma=(0.3, 1.5))], p=0.25),
        transforms.ToTensor(),
        transforms.RandomErasing(p=0.18, scale=(0.02, 0.14), value=0.5),
    ])
    val_tf = transforms.Compose([
        transforms.Resize((224, 224)),
        transforms.ToTensor(),
    ])
    train_ds = FixedOrderImageFolder(str(CLS_DS / "train"), transform=train_tf)
    val_ds = FixedOrderImageFolder(str(CLS_DS / "val"), transform=val_tf)

    # Balanced class sampling so banknotes (~490) and coins (~1300) and NOT_MONEY (4800) get balanced gradients
    targets = np.array(train_ds.targets)
    cls_counts = np.bincount(targets, minlength=len(CLASSES_13)).astype(np.float64)
    # Give NOT_MONEY slightly higher weight (1.8x) so false-positive rejection is rock-solid!
    cls_weights = 1.0 / np.maximum(1.0, cls_counts)
    cls_weights[-1] *= 1.8
    sample_weights = cls_weights[targets]
    sampler = WeightedRandomSampler(weights=torch.from_numpy(sample_weights).double(), num_samples=len(train_ds), replacement=True)

    train_loader = DataLoader(train_ds, batch_size=batch_size, sampler=sampler, num_workers=2, pin_memory=True, drop_last=True)
    val_loader = DataLoader(val_ds, batch_size=batch_size, shuffle=False, num_workers=2, pin_memory=True)
    return train_loader, val_loader

class NormalizedBackbone(nn.Module):
    """Wraps any timm backbone with ImageNet normalization inside the forward graph so TFLite takes raw RGB [0..1]."""
    def __init__(self, arch_name: str, num_classes: int = 13, drop_rate: float = 0.2):
        super().__init__()
        self.register_buffer("mean", torch.tensor([0.485, 0.456, 0.406]).view(1, 3, 1, 1))
        self.register_buffer("std", torch.tensor([0.229, 0.224, 0.225]).view(1, 3, 1, 1))
        self.backbone = timm.create_model(arch_name, pretrained=True, num_classes=num_classes, drop_rate=drop_rate)

    def forward(self, x):
        x = (x - self.mean) / self.std
        return self.backbone(x)

@torch.no_grad()
def eval_ozgurshn_real_test(model, device):
    """Evaluate 100% UNSEEN real hand-held Turkish banknote photos (ozgurshn/test = 180 real photos!)."""
    oz_root = list((BASE / "raw_sources" / "github" / "ozgurshn_TurkishBanknoteDataset").glob("TurkishBanknoteDataset*"))[0]
    test_dir = oz_root / "test"
    model.eval()
    correct, total = 0, 0
    not_money_err = 0
    for denom in ("5", "10", "20", "50", "100", "200"):
        gt_idx = CLASSES_13.index(f"banknote_{denom}")
        for p in sorted((test_dir / denom).glob("*.jpg")):
            data = np.fromfile(str(p), dtype=np.uint8)
            im = cv2.imdecode(data, cv2.IMREAD_COLOR)
            if im is None:
                continue
            rgb = cv2.cvtColor(cv2.resize(im, (224, 224)), cv2.COLOR_BGR2RGB)
            t = torch.from_numpy(rgb).permute(2, 0, 1).float().unsqueeze(0).to(device) / 255.0
            logits = model(t)
            pred = int(logits.argmax(dim=1).item())
            total += 1
            if pred == gt_idx:
                correct += 1
            if pred == 12:
                not_money_err += 1
    return correct / max(1, total), correct, total, not_money_err

@torch.no_grad()
def eval_unseen_random_negatives(model, device):
    """Evaluate on 107 UNSEEN random indoor/outdoor photos (bv30_v2/random_internet_holdout) -> 3 random crops each = ~321 unseen non-money crops."""
    holdout = sorted((SCRATCH / "bv30_v2" / "random_internet_holdout").glob("*.jpg"))
    model.eval()
    rejected, total = 0, 0
    rng = np.random.RandomState(123)
    for p in holdout:
        data = np.fromfile(str(p), dtype=np.uint8)
        im = cv2.imdecode(data, cv2.IMREAD_COLOR)
        if im is None:
            continue
        H, W = im.shape[:2]
        for _ in range(3):
            cw = rng.randint(max(32, int(W * 0.18)), max(33, int(W * 0.75)))
            ch = rng.randint(max(32, int(H * 0.18)), max(33, int(H * 0.75)))
            x0 = rng.randint(0, max(1, W - cw))
            y0 = rng.randint(0, max(1, H - ch))
            crop = im[y0 : y0 + ch, x0 : x0 + cw]
            rgb = cv2.cvtColor(cv2.resize(crop, (224, 224)), cv2.COLOR_BGR2RGB)
            t = torch.from_numpy(rgb).permute(2, 0, 1).float().unsqueeze(0).to(device) / 255.0
            probs = torch.softmax(model(t), dim=1)[0]
            pred = int(probs.argmax().item())
            total += 1
            if pred == 12 or float(probs[pred].item()) < 0.55:
                rejected += 1
    return rejected / max(1, total), rejected, total

def train_one_arch(arch_name: str, short_name: str, epochs: int = 10, lr: float = 3e-4, batch_size: int = 48):
    device = torch.device("cuda" if torch.cuda.is_available() else "cpu")
    print(f"\n============================================================", flush=True)
    print(f"TRAINING STAGE-2 NON-YOLO ARCHITECTURE: {short_name} ({arch_name})", flush=True)
    print(f"============================================================", flush=True)
    train_loader, val_loader = make_loaders(batch_size=batch_size)
    model = NormalizedBackbone(arch_name, num_classes=len(CLASSES_13), drop_rate=0.2).to(device)
    params_m = sum(p.numel() for p in model.parameters()) / 1e6
    print(f"  Parameters: {params_m:.2f}M", flush=True)

    criterion = nn.CrossEntropyLoss(label_smoothing=0.06)
    optimizer = torch.optim.AdamW(model.parameters(), lr=lr, weight_decay=1e-2)
    scheduler = torch.optim.lr_scheduler.CosineAnnealingLR(optimizer, T_max=epochs, eta_min=1e-5)
    scaler = torch.amp.GradScaler("cuda")

    best_score = -1.0
    best_path = OUT_DIR / f"{short_name}_best.pt"
    t0 = time.time()

    for ep in range(1, epochs + 1):
        model.train()
        tr_loss, tr_ok, tr_tot = 0.0, 0, 0
        for imgs, labels in train_loader:
            imgs, labels = imgs.to(device, non_blocking=True), labels.to(device, non_blocking=True)
            optimizer.zero_grad(set_to_none=True)
            with torch.amp.autocast("cuda"):
                logits = model(imgs)
                loss = criterion(logits, labels)
            scaler.scale(loss).backward()
            scaler.step(optimizer)
            scaler.update()
            tr_loss += float(loss.item()) * imgs.size(0)
            tr_ok += int((logits.argmax(1) == labels).sum().item())
            tr_tot += imgs.size(0)
        scheduler.step()

        # Validation
        model.eval()
        v_ok, v_tot = 0, 0
        nm_ok, nm_tot = 0, 0
        coin_ok, coin_tot = 0, 0
        bn_ok, bn_tot = 0, 0
        with torch.no_grad():
            for imgs, labels in val_loader:
                imgs, labels = imgs.to(device, non_blocking=True), labels.to(device, non_blocking=True)
                with torch.amp.autocast("cuda"):
                    preds = model(imgs).argmax(1)
                v_ok += int((preds == labels).sum().item())
                v_tot += labels.size(0)
                m_nm = labels == 12
                nm_ok += int((preds[m_nm] == 12).sum().item()); nm_tot += int(m_nm.sum().item())
                m_c = labels < 6
                coin_ok += int((preds[m_c] == labels[m_c]).sum().item()); coin_tot += int(m_c.sum().item())
                m_b = (labels >= 6) & (labels < 12)
                bn_ok += int((preds[m_b] == labels[m_b]).sum().item()); bn_tot += int(m_b.sum().item())

        val_acc = v_ok / max(1, v_tot)
        nm_acc = nm_ok / max(1, nm_tot)
        c_acc = coin_ok / max(1, coin_tot)
        b_acc = bn_ok / max(1, bn_tot)
        score = 0.45 * val_acc + 0.30 * c_acc + 0.25 * nm_acc
        print(
            f"  Ep {ep:02d}/{epochs} ({time.time()-t0:5.1f}s) | tr_acc={tr_ok/tr_tot*100:5.2f}% | "
            f"val={val_acc*100:5.2f}% (coins={c_acc*100:5.2f}%, bn={b_acc*100:5.2f}%, NOT_MONEY={nm_acc*100:5.2f}%)",
            flush=True,
        )
        if score > best_score:
            best_score = score
            torch.save({"arch": arch_name, "classes": CLASSES_13, "state_dict": model.state_dict()}, best_path)

    # Load best & evaluate on 100% UNSEEN real benchmarks!
    ckpt = torch.load(best_path, map_location=device, weights_only=False)
    model.load_state_dict(ckpt["state_dict"])
    oz_acc, oz_ok, oz_tot, oz_nm = eval_ozgurshn_real_test(model, device)
    neg_rej, neg_ok, neg_tot = eval_unseen_random_negatives(model, device)
    # Benchmark CPU single-crop latency (simulating phone speed ranking)
    model_cpu = model.to("cpu").eval()
    dummy = torch.randn(1, 3, 224, 224)
    for _ in range(3):
        model_cpu(dummy)
    t_lat = time.time()
    for _ in range(15):
        model_cpu(dummy)
    cpu_ms = (time.time() - t_lat) * 1000.0 / 15.0

    res = {
        "short_name": short_name,
        "arch": arch_name,
        "params_m": round(params_m, 2),
        "train_sec": round(time.time() - t0, 1),
        "val_acc": round(val_acc * 100, 2),
        "val_coin_acc": round(c_acc * 100, 2),
        "val_bn_acc": round(b_acc * 100, 2),
        "val_not_money_acc": round(nm_acc * 100, 2),
        "unseen_real_ozgurshn_acc": round(oz_acc * 100, 2),
        "unseen_real_ozgurshn_detail": f"{oz_ok}/{oz_tot} (missed_as_bg={oz_nm})",
        "unseen_random_neg_reject": round(neg_rej * 100, 2),
        "unseen_random_neg_detail": f"{neg_ok}/{neg_tot}",
        "cpu_ms_per_crop": round(cpu_ms, 1),
        "checkpoint": str(best_path),
    }
    print(f"  >>> {short_name} UNSEEN BENCHMARK: Real ozgurshn/test={res['unseen_real_ozgurshn_acc']}% ({res['unseen_real_ozgurshn_detail']}) | Unseen Random Neg Reject={res['unseen_random_neg_reject']}% ({res['unseen_random_neg_detail']}) | CPU={cpu_ms:.1f}ms/crop", flush=True)
    del model, model_cpu
    torch.cuda.empty_cache()
    return res

def main():
    candidates = [
        ("mobilenetv3_large_100", "mobilenetv3_large", 10, 4e-4, 48),
        ("tf_efficientnetv2_b0", "efficientnetv2_b0", 10, 4e-4, 48),
        ("convnext_atto", "convnext_atto", 10, 3e-4, 48),
    ]
    results = []
    for arch, short, ep, lr, bs in candidates:
        results.append(train_one_arch(arch, short, epochs=ep, lr=lr, batch_size=bs))

    (OUT_DIR / "stage2_benchmark.json").write_text(json.dumps(results, indent=2), encoding="utf-8")
    print("\n=== STAGE-2 MULTI-ARCHITECTURE COMPARISON TABLE ===", flush=True)
    for r in results:
        print(
            f"  {r['short_name']:20s} | params={r['params_m']:4.2f}M | val={r['val_acc']:5.2f}% "
            f"(coins={r['val_coin_acc']:5.2f}%, NOT_MONEY={r['val_not_money_acc']:5.2f}%) | "
            f"REAL_UNSEEN_BN={r['unseen_real_ozgurshn_acc']:5.2f}% | UNSEEN_NEG_REJ={r['unseen_random_neg_reject']:5.2f}% | CPU={r['cpu_ms_per_crop']}ms",
            flush=True,
        )

if __name__ == "__main__":
    main()
