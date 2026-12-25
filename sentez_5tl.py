"""
5 TL için eğitim örneği üretimi.

Hazır veri setlerinde 5 TL madeni para yok. Bu yüzden gerçek bir 1 TL kırpıntısının ışığı ve metal
rengi korunur, üzerindeki kabartma 5 TL'ninkiyle değiştirilir (5 TL de sarı halka + gümüş göbektir).
Aynı işlem diğer paralara da uygulanır; yoksa model "yapay görünen = 5 TL" diye ezberlerdi.
Kaynak görseller: veri/5tl_kaynak (Wikimedia Commons, kamu malı / CC0).
"""

from pathlib import Path

import cv2
import numpy as np

KAYNAK = Path(__file__).parent / "veri" / "5tl_kaynak"
KENAR = 144
R0 = KENAR / 2 / 1.08  # crop_coin_for_cls kutuyu %8 büyütür
_y, _x = np.mgrid[:KENAR, :KENAR].astype(np.float32)
_R = np.hypot(_x - KENAR / 2 + 0.5, _y - KENAR / 2 + 0.5) / R0


def _oku(ad: str) -> np.ndarray:
    return cv2.imdecode(np.fromfile(str(KAYNAK / ad), np.uint8), cv2.IMREAD_UNCHANGED)[..., :3]


def _kare(im: np.ndarray, n: int = 256) -> np.ndarray:
    h, w = im.shape[:2]
    s = n / (min(h, w) * 0.985)
    M = np.float32([[s, 0, n / 2 - w / 2 * s], [0, s, n / 2 - h / 2 * s]])
    return cv2.warpAffine(im, M, (n, n), flags=cv2.INTER_CUBIC if s > 1 else cv2.INTER_AREA)


def _yumusat(g: np.ndarray, b: np.ndarray, sigma: float) -> np.ndarray:
    return cv2.GaussianBlur(g * b, (0, 0), sigma) / np.maximum(cv2.GaussianBlur(b, (0, 0), sigma), 1e-3)


def kabartma(im: np.ndarray, gobek: float) -> np.ndarray:
    """Malzeme rengini atıp yalnızca deseni bırakır; halka ve göbek ayrı normalleştirilir."""
    n = im.shape[0]
    g = cv2.cvtColor(im, cv2.COLOR_BGR2GRAY).astype(np.float32)
    y, x = np.mgrid[:n, :n]
    r = np.hypot(x - n / 2 + 0.5, y - n / 2 + 0.5) / (n / 2)
    b = (r < 1).astype(np.float32)
    d = (g - _yumusat(g, b, n * 0.10)) * b
    o = np.zeros_like(g)
    for m in ((r < gobek), (r >= gobek) & (r < 0.99)) if gobek else ((r < 0.99),):
        o[m] = np.clip((d[m] - d[m].mean()) / (d[m].std() + 1e-3), -3, 3)
    return o


def gercekler() -> tuple[np.ndarray, np.ndarray]:
    """Telefon kamerasıyla çekilmiş gerçek 5 TL kırpıntıları (BGR 144x144): eğitim, sınav."""
    z = np.load(KAYNAK / "gercek_kirpinti.npz")
    return z["egitim"], z["sinav"]


def yerlestir(para: np.ndarray, zemin: np.ndarray) -> np.ndarray:
    """Parayı başka bir kırpıntının zeminine koyar; model parayı masanın görünümünden tanımasın diye."""
    a = np.clip((1.02 - _R) * R0 / 1.6 + 0.5, 0, 1)[..., None]
    return (para * a + zemin * (1 - a)).astype(np.uint8)


def kaynaklar() -> dict:
    """Sınıf no -> [(kabartma, göbek yarıçapı)]; sıra 5kr,10kr,25kr,50kr,1TL,5TL."""
    k = {c: [] for c in range(6)}
    for c, ad in enumerate(("5kr", "10kr", "25kr", "50kr", "1TL")):
        for yuz in ("obverse", "reverse"):
            gb = 0.70 if c > 2 else 0.0
            k[c].append((kabartma(_kare(_oku(f"{ad}_{yuz}.png")), gb), gb))
    for ad, kat in (("5_TL_2023_on", 8), ("5_TL_2023_arka", 5), ("15_Temmuz_5_Lira", 1), ("NATO_5_Lira_Coin", 1)):
        im = _kare(_oku(ad + ".png"))
        k[5] += [(kabartma(im, 0.68), 0.68)] * kat
        if "arka" in ad:  # portrenin altında "100" yazan ve yazmayan basımlar var
            m = np.zeros(im.shape[:2], np.uint8)
            cv2.ellipse(m, (128, 212), (46, 20), 0, 0, 360, 255, -1)
            k[5] += [(kabartma(cv2.inpaint(im, m, 5, cv2.INPAINT_TELEA), 0.68), 0.68)] * 2
    pay = (KENAR - int(KENAR / 1.08)) // 2
    k[5] += [(kabartma(_kare(g[pay:-pay, pay:-pay]), 0.68), 0.68) for g in gercekler()[0][::3]]
    return k


def isle(ev: np.ndarray, kaynak, rng: np.random.Generator, bes_tl: bool = False) -> np.ndarray:
    """ev: gerçek para kırpıntısı (BGR 144x144). Aynı ışıkta, deseni `kaynak` olan para döndürür."""
    kab, gb = kaynak
    L = cv2.cvtColor(ev, cv2.COLOR_BGR2LAB).astype(np.float32)
    n = kab.shape[0]
    M = cv2.getRotationMatrix2D((n / 2, n / 2), rng.uniform(0, 360), 2 * R0 / n * rng.uniform(0.98, 1.03))
    M[:, 2] += KENAR / 2 - n / 2
    k = cv2.warpAffine(kab, M, (KENAR, KENAR), flags=cv2.INTER_AREA)
    if rng.random() < 0.6:  # ışık başka yönden: kabartmanın aydınlık/gölge yüzleri değişir
        ac = rng.uniform(0, 2 * np.pi)
        y0 = cv2.GaussianBlur(k, (0, 0), 0.8)
        e = cv2.Sobel(y0, cv2.CV_32F, 1, 0) * np.cos(ac) + cv2.Sobel(y0, cv2.CV_32F, 0, 1) * np.sin(ac)
        e /= e[_R < 0.95].std() + 1e-3
        k = rng.uniform(-0.6, 1.0) * k + rng.uniform(0.4, 1.0) * e
        k = np.clip(k / (k[_R < 0.95].std() + 1e-3), -3, 3)
    lo = _yumusat(L[..., 0], (_R < 0.98).astype(np.float32), 13)
    ic, halka = _R < 0.60, (_R > 0.74) & (_R < 0.95)
    if gb:
        bolge = ((_R < gb - 0.02, ic, halka), ((_R >= gb - 0.02) & (_R < 1.0), halka, ic))
    else:
        bolge = ((_R < 1.0, _R < 0.95, _R < 0.95),)
    # 5 TL'nin halkası ve göbeği 1 TL'dekinden çok daha yakın renktedir (ikisi de soluk sarı)
    yakin = rng.uniform(0.3, 1.0) if bes_tl else 0.0
    ortak = rng.uniform(0.0, 0.7)
    y, guc = L.copy(), rng.uniform(0.5, 1.35)
    for sira, (m, e, o) in enumerate(bolge):
        t = yakin * (ortak if sira else 1 - ortak)
        st = np.clip((L[..., 0] - lo)[e].std(), 5, 26)
        kay = (np.median(L[..., 0][e]) - np.median(lo[e])) * 0.6 * (1 - yakin)
        y[..., 0][m] = lo[m] + kay + k[m] * st * guc
        for c in (1, 2):
            renk = (1 - t) * np.median(L[..., c][e]) + t * np.median(L[..., c][o])
            y[..., c][m] = renk + rng.normal(0, 1.2) + k[m] * rng.uniform(-0.6, 0.6)
    if rng.random() < 0.35:  # metal parlaması
        px, py = rng.uniform(0.2, 0.8, 2) * KENAR
        y[..., 0] += rng.uniform(15, 70) * np.exp(-((_x - px) ** 2 + (_y - py) ** 2) / (2 * rng.uniform(10, 40) ** 2))
    y = cv2.cvtColor(np.clip(y, 0, 255).astype(np.uint8), cv2.COLOR_LAB2BGR).astype(np.float32)
    y = cv2.GaussianBlur(y, (0, 0), rng.uniform(0.3, 1.6)) + rng.normal(0, rng.uniform(0, 4), (KENAR, KENAR, 1))
    a = np.clip((1.0 - _R) * R0 / 1.6 + 0.5, 0, 1)[..., None]
    return np.clip(y * a + ev * (1 - a), 0, 255).astype(np.uint8)
