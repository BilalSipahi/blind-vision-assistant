"""
2. aşama: kırpılmış madeni paranın kupürünü (5/10/25/50 kr, 1 TL, 5 TL) tanıyan sınıflandırıcı.

Dedektör paraların ~%99'unu buluyor ama küçültülmüş karede 5/10/25 kr'yi karıştırıyor;
bu model parayı orijinal çözünürlükten 112x112 kırpar ve karedeki göreli boyutunu da kullanır.
    python egit_siniflandirici.py --veri <repo>/data --cikti <çalışma klasörü>
Test (val) fotoğraflarının kopyaları egit_madeni.py'deki gibi eğitimden çıkarılır.
Veri setinde 5 TL yoktur; 5 TL örnekleri sentez_5tl.py ile üretilir, telefonla çekilmiş gerçek 5 TL kırpıntıları eklenir.
"""

import argparse
import math
import os
import random
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import cv2
import numpy as np

from egit_madeni import MODEL_DIR, teste_benzeyenler
from hizlandir import tam_hiz
from sentez_5tl import gercekler, isle, kaynaklar, yerlestir
from yolo_detector import CoinClsRunner, crop_coin_for_cls, relative_size_features

KENAR = 144  # diske/belleğe alınan kırpma; eğitimde 112'ye rastgele kırpılır
BES_TL = 5
BUYUME = 3 * math.log(28.15 / 26.15)  # 5 TL, yerine konduğu 1 TL'den bu kadar büyük görünür


def kirpintilar(veri: Path, onbellek: Path):
    if onbellek.exists():
        z = np.load(onbellek)
        return z["x"], z["a"], z["y"], z["dev"]
    fotolar = sorted((veri / "train/images").glob("*.jpg"))
    kopya = teste_benzeyenler(fotolar, sorted((veri / "val/images").glob("*.jpg")))
    X, A, Y, D = [], [], [], []
    for i, p in enumerate(fotolar):
        et = veri / "train/labels" / (p.stem + ".txt")
        if p in kopya or not et.exists():
            continue
        im = cv2.imdecode(np.fromfile(str(p), np.uint8), cv2.IMREAD_COLOR)
        H, W = im.shape[:2]
        L = [list(map(float, l.split()[:5])) for l in et.read_text().splitlines() if l.strip()]
        kutu = [((x - w / 2) * W, (y - h / 2) * H, (x + w / 2) * W, (y + h / 2) * H) for _, x, y, w, h in L]
        for (c, *_), k, a in zip(L, kutu, relative_size_features(kutu)):
            X.append(crop_coin_for_cls(im, k, KENAR)); A.append(a); Y.append(int(c)); D.append((i // 20) % 8 == 3)
    out = np.stack(X), np.stack(A).astype(np.float32), np.array(Y), np.array(D)
    np.savez(onbellek, x=out[0], a=out[1], y=out[2], dev=out[3])
    return out


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--veri", type=Path, required=True)
    ap.add_argument("--cikti", type=Path, required=True)
    ap.add_argument("--epoch", type=int, default=24)
    ap.add_argument("--lr", type=float, default=1e-3)
    ap.add_argument("--baslangic", type=Path, help="önceki ağırlıklar (.pt); 5 sınıflıysa 5 TL satırı eklenir")
    ap.add_argument("--hedef", type=Path, default=MODEL_DIR / "tr_coins_sinif.onnx")
    a = ap.parse_args()
    a.cikti.mkdir(parents=True, exist_ok=True)
    tam_hiz()

    import torch
    import torch.nn as nn
    import torch.nn.functional as F
    from torchvision.models import ResNet18_Weights, resnet18

    torch.set_num_threads(8)
    torch.manual_seed(0); random.seed(0); np.random.seed(0)
    X, B, Y, dev = kirpintilar(a.veri, a.cikti / "kirpinti.npz")
    print("kırpıntı", X.shape, "eğitim", (~dev).sum(), "geliştirme", dev.sum(), np.bincount(Y), flush=True)

    class Net(nn.Module):
        def __init__(self):
            super().__init__()
            self.g = resnet18(weights=ResNet18_Weights.DEFAULT)
            self.g.fc = nn.Identity()
            self.b = nn.Sequential(nn.Linear(2, 32), nn.ReLU())
            self.son = nn.Sequential(nn.Dropout(0.3), nn.Linear(544, 6))
            self.register_buffer("o", torch.tensor([0.485, 0.456, 0.406]).view(1, 3, 1, 1))
            self.register_buffer("s", torch.tensor([0.229, 0.224, 0.225]).view(1, 3, 1, 1))

        def forward(self, goruntu, boyut):  # RGB 0..1
            return self.son(torch.cat([self.g((goruntu - self.o) / self.s), self.b(boyut)], 1))

    kaynak = kaynaklar()
    gercek, sinav = gercekler()
    bir_tl = np.where(~dev & (Y == 4))[0]

    def ornek(is_):
        """is_: (kırpıntı no, sınıf, tohum). Rastgele dönme (para her yönde durabilir), ölçek, ışık, bulanıklık, örtülme."""
        i, sinif, tohum = is_
        r = np.random.default_rng(tohum)
        im, bo = X[i], B[i].copy()
        if sinif == BES_TL:
            if r.random() < 0.45:
                g = gercek[r.integers(len(gercek))]
                im = yerlestir(g, im) if r.random() < 0.6 else g
            else:
                im = isle(im, kaynak[BES_TL][r.integers(len(kaynak[BES_TL]))], r, True)
            bo += (BUYUME, 0.0 if bo[1] > -BUYUME else BUYUME)
        elif r.random() < 0.2:  # diğer paraların da bir kısmı aynı yolla üretilir
            im = isle(im, kaynak[sinif][r.integers(len(kaynak[sinif]))], r)
        elif sinif == 4 and r.random() < 0.1:
            bo -= (BUYUME, BUYUME)  # yanında 5 TL duran 1 TL
        if sinif != BES_TL and r.random() < 0.15:
            im = yerlestir(im, gercek[r.integers(len(gercek))])
        s = 112 / KENAR * r.uniform(0.90, 1.22)
        ac, eg = math.radians(r.uniform(0, 360)), r.uniform(0.90, 1.0)
        D = np.array([[math.cos(ac), -math.sin(ac)], [math.sin(ac), math.cos(ac)]])
        ac2 = math.radians(r.uniform(0, 180))
        Q = np.array([[math.cos(ac2), -math.sin(ac2)], [math.sin(ac2), math.cos(ac2)]])
        D = Q @ np.diag([1.0, eg]) @ Q.T @ D * s
        M = np.hstack([D, (56 + r.uniform(-5, 5, 2) - D @ [KENAR / 2, KENAR / 2])[:, None]])
        im = cv2.warpAffine(im, M, (112, 112), flags=cv2.INTER_LINEAR, borderMode=cv2.BORDER_REFLECT)
        if r.random() < 0.15:  # kenardan başka bir para biner
            u = cv2.resize(X[r.integers(len(X))], (112, 112), interpolation=cv2.INTER_AREA)
            ac, uz = r.uniform(0, 2 * math.pi), r.uniform(62, 85)
            mk = np.zeros((112, 112), np.uint8)
            cv2.circle(mk, (56, 56), 51, 255, -1)
            T = np.float32([[1, 0, uz * math.cos(ac)], [0, 1, uz * math.sin(ac)]])
            im = np.where(cv2.warpAffine(mk, T, (112, 112))[..., None] > 127, cv2.warpAffine(u, T, (112, 112)), im)
        if r.random() < 0.3:
            k = r.uniform(0.35, 0.9)
            im = cv2.resize(cv2.resize(im, None, fx=k, fy=k, interpolation=cv2.INTER_AREA), (112, 112))
        im = im.astype(np.float32) * r.uniform(0.85, 1.15, 3) * r.uniform(0.6, 1.4) + r.uniform(-15, 15)
        if r.random() < 0.1:
            im = np.repeat(im.mean(2, keepdims=True), 3, 2)
        return np.clip(im, 0, 255) / 255, bo

    def yig(l):
        return torch.from_numpy(np.stack(l).astype(np.float32)[..., ::-1].transpose(0, 3, 1, 2).copy())

    net = Net()
    if a.baslangic:
        w = torch.load(a.baslangic)
        for ad in ("son.1.weight", "son.1.bias"):
            if len(w[ad]) == 5:  # 5 TL en çok 1 TL'ye benzer; oradan başlar
                w[ad] = torch.cat([w[ad], w[ad][4:5]])
        net.load_state_dict(w)
    net = net.to(memory_format=torch.channels_last)
    tr, de = np.where(~dev)[0], np.where(dev)[0]
    n5 = len(tr) // 5
    adim = (len(tr) + n5) // 64
    opt = torch.optim.AdamW(net.parameters(), a.lr, weight_decay=0.02)
    pl = torch.optim.lr_scheduler.OneCycleLR(opt, a.lr, total_steps=a.epoch * adim, pct_start=0.15)
    # geliştirme: gerçek kırpıntılar + eğitimde hiç görülmeyen 1 TL'lerin üzerine işlenmiş 5 TL'ler
    r = np.random.default_rng(7)
    d5 = [i for i in de if Y[i] == 4]
    x5 = [isle(X[i], kaynak[BES_TL][r.integers(len(kaynak[BES_TL]))], r, True) for i in d5]
    Xd = yig([cv2.resize(x, (112, 112), interpolation=cv2.INTER_AREA) / 255 for x in [X[i] for i in de] + x5])
    Bd = torch.from_numpy(np.concatenate([B[de], np.zeros((len(d5), 2), np.float32)]))
    Yd = np.concatenate([Y[de], np.full(len(d5), BES_TL)])
    Xs = yig([cv2.resize(x, (112, 112), interpolation=cv2.INTER_AREA) / 255 for x in sinav])
    en = 0.0
    with ThreadPoolExecutor(4) as havuz:
        for e in range(a.epoch):
            net.train(); t = time.time(); top = 0.0
            isler = [(i, int(Y[i])) for i in tr] + [(i, BES_TL) for i in np.random.choice(bir_tl, n5)]
            random.shuffle(isler)
            isler = [(i, c, random.getrandbits(48)) for i, c in isler]
            hazir = [havuz.submit(lambda q: [ornek(z) for z in q], isler[b * 64:(b + 1) * 64]) for b in range(adim)]
            for b in range(adim):
                g, bo = zip(*hazir[b].result()); hazir[b] = None
                bo = torch.from_numpy(np.stack(bo)) + 0.03 * torch.randn(len(bo), 2)
                bo[torch.rand(len(bo)) < 0.3] = 0  # tek para varken boyut bilgisi yoktur
                y = torch.tensor([c for _, c, _ in isler[b * 64:(b + 1) * 64]])
                kayip = F.cross_entropy(net(yig(g), bo), y, label_smoothing=0.05)
                opt.zero_grad(); kayip.backward(); opt.step(); pl.step(); top += kayip.item()
                if b == 20 and e == 0:
                    print(f"tur başına yaklaşık {(time.time() - t) / 21 * adim:.0f} sn", flush=True)
            net.eval()
            with torch.no_grad():
                c = torch.cat([net(Xd[j:j + 128], Bd[j:j + 128]) for j in range(0, len(Yd), 128)]).argmax(1).numpy()
                gs = (net(Xs, torch.zeros(len(Xs), 2)).argmax(1) == BES_TL).sum().item()
            d = (c == Yd)[: len(de)].mean()
            print(f"tur {e + 1}/{a.epoch} kayıp {top / adim:.3f} gerçek paralar %{100 * d:.1f}, yapay 5 TL %{100 * (c == Yd)[len(de):].mean():.1f}, gerçek 5 TL {gs}/{len(Xs)}, "
                  f"yanlış 5 TL {(c[:len(de)] == BES_TL).sum()} ({time.time() - t:.0f} sn)", flush=True)
            if d >= en:
                en = d
                torch.save(net.state_dict(), a.cikti / "sinif6.pt")
    net.load_state_dict(torch.load(a.cikti / "sinif6.pt")); net.eval()
    gecici = a.cikti / "sinif6.onnx"
    torch.onnx.export(net, (torch.rand(2, 3, 112, 112), torch.zeros(2, 2)), str(gecici), input_names=["goruntu", "boyut"],
                      output_names=["skor"], dynamic_axes={"goruntu": {0: "n"}, "boyut": {0: "n"}, "skor": {0: "n"}},
                      opset_version=18, dynamo=False)
    a.hedef.write_bytes(gecici.read_bytes())
    print("yazıldı:", a.hedef, "en iyi %", round(100 * en, 1), CoinClsRunner.CODES)


if __name__ == "__main__":
    main()
