#!/usr/bin/env python3
"""TL banknot taramalarından yapay ölçüm seti üretir (ön ölçüm içindir).

Girdi: `NNN_<on|arka>_<x>.jpg` adlı düz banknot taramaları (ör. Wikimedia
Commons'taki E9 serisi). Çıktı `docs/para-test-protokolu.md` klasör düzeninde:

    iyi/<kupür>/<yüz>_<durum>_<ışık>_NN.jpg   6 x 2 x 3 x 2 x 5 = 360
    kotu/<kupür>/<sorun>_NN.jpg               20 bulanik, 20 kismi, 10 parlama, 10 karanlik
    negatif/<ad>_NN.jpg                       30 (fiş, kart, kapak, zemin; tamamen yapay)
    coklu/<ad>_NN.jpg                         20

Bu set gerçek çekimlerin yerini tutmaz: katlama, buruşma ve ışık yapay olarak
taklit edilir. Kabul ölçütü yine gerçek fotoğraflarla ölçülmelidir.

Kullanım:
    python make_synthetic_currency_set.py para_internet_kaynak para_test_yapay --seed 7
"""
from __future__ import annotations

import argparse
import os
import re
import sys

import cv2
import numpy as np

DENOMS = ["5", "10", "20", "50", "100", "200"]
FACES = ["on", "arka"]
CONDITIONS = ["duz", "katli", "buruk"]
LIGHTS = ["aydinlik", "los"]


def load_sources(src: str) -> dict[tuple[str, str], list[np.ndarray]]:
    out: dict[tuple[str, str], list[np.ndarray]] = {}
    for name in sorted(os.listdir(src)):
        m = re.match(r"^0*(\d+)_(on|arka)_\w+\.jpe?g$", name, re.I)
        if not m:
            continue
        img = cv2.imread(os.path.join(src, name), cv2.IMREAD_COLOR)
        if img is None:
            continue
        # Kenardaki beyaz/şeffaf payı kırp.
        gray = cv2.cvtColor(img, cv2.COLOR_BGR2GRAY)
        ys, xs = np.where(gray < 245)
        if len(xs) > 100:
            img = img[ys.min(): ys.max() + 1, xs.min(): xs.max() + 1]
        out.setdefault((m.group(1), m.group(2).lower()), []).append(img)
    return out


# ---------- zeminler ----------

def background(rng: np.random.Generator, w: int, h: int) -> np.ndarray:
    kind = rng.integers(0, 5)
    base = rng.integers(40, 220, size=3).astype(np.float32)
    if kind == 0:  # ahşap
        y = np.arange(h, dtype=np.float32)[:, None]
        x = np.arange(w, dtype=np.float32)[None, :]
        stripes = np.sin((x * rng.uniform(0.02, 0.06)) + np.sin(y * 0.01) * rng.uniform(2, 6))
        wood = np.array([60, 100, 150], np.float32) * rng.uniform(0.7, 1.2)
        bg = wood[None, None, :] * (0.8 + 0.2 * stripes[..., None])
    elif kind == 1:  # kumaş
        noise = rng.normal(0, 18, (h // 4 + 1, w // 4 + 1, 3)).astype(np.float32)
        noise = cv2.resize(noise, (w, h), interpolation=cv2.INTER_NEAREST)[:h, :w]
        bg = base[None, None, :] + noise
    elif kind == 2:  # düz masa + gradyan
        g = np.linspace(rng.uniform(0.7, 1.0), rng.uniform(0.9, 1.2), w, dtype=np.float32)[None, :, None]
        bg = np.ones((h, w, 3), np.float32) * base[None, None, :] * g
    elif kind == 3:  # el / ten rengi leke
        bg = np.ones((h, w, 3), np.float32) * base[None, None, :]
        skin = np.array([110, 150, 205], np.float32) * rng.uniform(0.7, 1.1)
        cv2.ellipse(bg, (int(w * rng.uniform(0.3, 0.7)), int(h * rng.uniform(0.5, 0.9))),
                    (int(w * 0.45), int(h * 0.3)), float(rng.uniform(0, 180)), 0, 360, skin.tolist(), -1)
    else:  # tezgâh benekli
        bg = np.ones((h, w, 3), np.float32) * base[None, None, :]
        for _ in range(400):
            c = (int(rng.integers(0, w)), int(rng.integers(0, h)))
            cv2.circle(bg, c, int(rng.integers(1, 4)), (base * rng.uniform(0.6, 1.3)).tolist(), -1)
    bg = cv2.GaussianBlur(bg, (0, 0), 1.2)
    return np.clip(bg, 0, 255)


# ---------- banknot dönüşümleri ----------

def fold_half(rng, note: np.ndarray) -> np.ndarray:
    """İkiye katlanmış: notun bir yarısı görünür, katlama çizgisinde gölge."""
    h, w = note.shape[:2]
    half = note[:, : w // 2] if rng.random() < 0.5 else note[:, w // 2:]
    half = half.astype(np.float32)
    hw = half.shape[1]
    shade = np.ones(hw, np.float32)
    edge = int(hw * 0.15)
    ramp = np.linspace(0.65, 1.0, edge, dtype=np.float32)
    if rng.random() < 0.5:
        shade[:edge] = ramp
    else:
        shade[-edge:] = ramp[::-1]
    return np.clip(half * shade[None, :, None], 0, 255).astype(np.uint8)


def crumple(rng, note: np.ndarray) -> np.ndarray:
    """Buruşmuş ve açılmış: düşük frekanslı bükülme + kırışık gölgeleri."""
    h, w = note.shape[:2]
    amp = rng.uniform(0.012, 0.025) * max(w, h)
    def field():
        f = rng.normal(0, 1, (6, 10)).astype(np.float32)
        return cv2.resize(f, (w, h), interpolation=cv2.INTER_CUBIC) * amp
    mx, my = np.meshgrid(np.arange(w, dtype=np.float32), np.arange(h, dtype=np.float32))
    warped = cv2.remap(note, mx + field(), my + field(), cv2.INTER_LINEAR, borderMode=cv2.BORDER_REPLICATE)
    light = cv2.resize(rng.normal(1.0, 0.09, (8, 14)).astype(np.float32), (w, h), interpolation=cv2.INTER_CUBIC)
    for _ in range(int(rng.integers(4, 9))):  # kırışık çizgileri
        p1 = (int(rng.integers(0, w)), int(rng.integers(0, h)))
        p2 = (int(rng.integers(0, w)), int(rng.integers(0, h)))
        cv2.line(light, p1, p2, float(rng.uniform(0.75, 0.9)), int(rng.integers(1, 3)))
    light = cv2.GaussianBlur(light, (0, 0), 1.5)
    return np.clip(warped.astype(np.float32) * light[..., None], 0, 255).astype(np.uint8)


def place(rng, canvas: np.ndarray, note: np.ndarray, *, width_frac, center=None, angle=None,
          persp=0.06, mask_out: list | None = None) -> np.ndarray:
    """Notu döndürüp perspektifle tuvale yapıştırır; dörtgen köşelerini döner."""
    H, W = canvas.shape[:2]
    h, w = note.shape[:2]
    scale = (W * width_frac) / w
    nw, nh = w * scale, h * scale
    if angle is None:
        angle = rng.uniform(-25, 25) + (180 if rng.random() < 0.25 else 0)  # bazen ters
    if center is None:
        center = (W / 2 + rng.uniform(-0.08, 0.08) * W, H / 2 + rng.uniform(-0.08, 0.08) * H)
    a = np.deg2rad(angle)
    rot = np.array([[np.cos(a), -np.sin(a)], [np.sin(a), np.cos(a)]], np.float32)
    corners = np.array([[-nw / 2, -nh / 2], [nw / 2, -nh / 2], [nw / 2, nh / 2], [-nw / 2, nh / 2]], np.float32)
    jitter = rng.uniform(-persp, persp, (4, 2)).astype(np.float32) * np.array([nw, nh], np.float32)
    dst = (corners + jitter) @ rot.T + np.array(center, np.float32)
    src = np.array([[0, 0], [w, 0], [w, h], [0, h]], np.float32)
    M = cv2.getPerspectiveTransform(src, dst)
    warped = cv2.warpPerspective(note, M, (W, H), flags=cv2.INTER_AREA if scale < 1 else cv2.INTER_LINEAR)
    mask = cv2.warpPerspective(np.full((h, w), 255, np.uint8), M, (W, H))
    # Yumuşak gölge
    shadow = cv2.GaussianBlur(mask, (0, 0), 8).astype(np.float32) / 255.0
    off = np.roll(np.roll(shadow, 6, 0), 6, 1)
    canvas = canvas * (1 - 0.35 * off[..., None])
    m = (mask.astype(np.float32) / 255.0)[..., None]
    canvas = canvas * (1 - m) + warped.astype(np.float32) * m
    if mask_out is not None:
        mask_out.append(mask)
    return canvas


def lighting(rng, img: np.ndarray, light: str) -> np.ndarray:
    img = img.astype(np.float32)
    wb = np.array([rng.uniform(0.9, 1.1), 1.0, rng.uniform(0.9, 1.1)], np.float32)
    if light == "los":
        wb *= np.array([0.85, 1.0, 1.15], np.float32)  # sıcak lamba
        img = 255.0 * (img / 255.0) ** rng.uniform(1.5, 2.1) * rng.uniform(0.55, 0.75)
        h, w = img.shape[:2]
        vign = cv2.resize(np.array([[0.6, 0.8, 0.6], [0.8, 1.0, 0.8], [0.6, 0.8, 0.6]], np.float32), (w, h))
        img = img * vign[..., None]
        img = img + rng.normal(0, rng.uniform(4, 8), img.shape).astype(np.float32)
    else:
        img = img * rng.uniform(0.9, 1.1) + rng.normal(0, 2, img.shape).astype(np.float32)
    return np.clip(img * wb[None, None, :], 0, 255)


def camera(rng, img: np.ndarray, blur=0.6) -> np.ndarray:
    img = cv2.GaussianBlur(np.clip(img, 0, 255).astype(np.uint8), (0, 0), max(0.3, blur * rng.uniform(0.5, 1.2)))
    return img


def motion_blur(img: np.ndarray, length: int, angle: float) -> np.ndarray:
    k = np.zeros((length, length), np.float32)
    k[length // 2, :] = 1.0
    R = cv2.getRotationMatrix2D((length / 2 - 0.5, length / 2 - 0.5), angle, 1.0)
    k = cv2.warpAffine(k, R, (length, length))
    k /= k.sum()
    return cv2.filter2D(img, -1, k)


def frame_size(rng) -> tuple[int, int]:
    return (960, 1280) if rng.random() < 0.7 else (1280, 960)  # (W, H) çoğunlukla dikey


def save(path: str, img: np.ndarray, rng) -> None:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    cv2.imwrite(path, np.clip(img, 0, 255).astype(np.uint8), [cv2.IMWRITE_JPEG_QUALITY, int(rng.integers(78, 93))])


def note_for(sources, rng, denom, face=None):
    face = face or FACES[int(rng.integers(0, 2))]
    pool = sources.get((denom, face)) or sources.get((denom, "on")) or sources.get((denom, "arka"))
    return pool[int(rng.integers(0, len(pool)))], face


def render_good(sources, rng, denom, face, cond, light):
    W, H = frame_size(rng)
    note, _ = note_for(sources, rng, denom, face)
    if cond == "katli":
        note = fold_half(rng, note)
        frac = rng.uniform(0.42, 0.62)
    elif cond == "buruk":
        note = crumple(rng, note)
        frac = rng.uniform(0.6, 0.85)
    else:
        frac = rng.uniform(0.6, 0.88)
    canvas = background(rng, W, H)
    canvas = place(rng, canvas, note, width_frac=frac * (1.0 if W < H else 0.75))
    canvas = lighting(rng, canvas, light)
    return camera(rng, canvas)


def render_bad(sources, rng, denom, issue):
    W, H = frame_size(rng)
    note, _ = note_for(sources, rng, denom)
    canvas = background(rng, W, H)
    if issue == "kismi":
        frac = rng.uniform(0.9, 1.3)
        # Merkezi kadraj dışına it: yalnızca bir köşe/kenar görünsün.
        cx = W * (rng.choice([-0.35, 1.35]) + rng.uniform(-0.05, 0.05))
        cy = H * rng.uniform(-0.25, 1.25)
        canvas = place(rng, canvas, note, width_frac=frac, center=(cx, cy))
        canvas = lighting(rng, canvas, "aydinlik")
        return camera(rng, canvas)
    masks: list = []
    canvas = place(rng, canvas, note, width_frac=rng.uniform(0.6, 0.85), mask_out=masks)
    if issue == "karanlik":
        canvas = 255.0 * (canvas / 255.0) ** 2.4 * rng.uniform(0.12, 0.22)
        canvas = canvas + rng.normal(0, 5, canvas.shape)
        return camera(rng, canvas)
    canvas = lighting(rng, canvas, "aydinlik")
    if issue == "parlama":
        ys, xs = np.where(masks[0] > 0)
        c = (int(xs.mean() + rng.uniform(-0.15, 0.15) * (xs.max() - xs.min())), int(ys.mean()))
        glare = np.zeros(canvas.shape[:2], np.float32)
        ax = int((xs.max() - xs.min()) * rng.uniform(0.28, 0.42))
        ay = int((ys.max() - ys.min()) * rng.uniform(0.35, 0.6))
        cv2.ellipse(glare, c, (ax, ay), float(rng.uniform(0, 180)), 0, 360, 1.0, -1)
        glare = cv2.GaussianBlur(glare, (0, 0), ax * 0.25)
        canvas = canvas + glare[..., None] * 400
        return camera(rng, canvas)
    # bulanik
    img = camera(rng, canvas, blur=0.6)
    if rng.random() < 0.5:
        return cv2.GaussianBlur(img, (0, 0), rng.uniform(6, 10))
    return motion_blur(img, int(rng.integers(35, 61)), float(rng.uniform(0, 180)))


def text_lines(rng, img, x0, y0, x1, y1, color=(30, 30, 30), scale=0.8):
    y = y0 + 30
    while y < y1 - 10:
        n = int(rng.integers(8, 30))
        s = "".join(rng.choice(list("ABCDEFGHIKLMNOPRSTUVYZ0123456789 .,:*-")) for _ in range(n))
        cv2.putText(img, s, (x0, y), cv2.FONT_HERSHEY_SIMPLEX, scale, color, 2, cv2.LINE_AA)
        y += int(rng.integers(28, 44))


def render_negative(rng, kind):
    W, H = frame_size(rng)
    canvas = background(rng, W, H)
    if kind == "fis":
        rw, rh = int(W * rng.uniform(0.45, 0.6)), int(H * rng.uniform(0.6, 0.85))
        paper = np.full((rh, rw, 3), 245, np.float32) + rng.normal(0, 3, (rh, rw, 3))
        text_lines(rng, paper, 15, 10, rw - 15, rh, scale=0.6)
        canvas = place(rng, canvas, np.clip(paper, 0, 255).astype(np.uint8), width_frac=rw / W, angle=float(rng.uniform(-15, 15)))
    elif kind == "kart":
        cw, ch = 856, 540
        card = np.ones((ch, cw, 3), np.float32) * rng.integers(30, 220, size=3)
        g = np.linspace(0.7, 1.2, cw, dtype=np.float32)[None, :, None]
        card = card * g
        cv2.rectangle(card, (70, 200), (190, 290), (80, 180, 220), -1)  # çip
        text_lines(rng, card, 70, 330, cw - 50, ch - 20, color=(240, 240, 240), scale=1.1)
        canvas = place(rng, canvas, np.clip(card, 0, 255).astype(np.uint8), width_frac=rng.uniform(0.55, 0.8))
    elif kind == "kapak":
        bw, bh = 700, 1000
        cover = np.ones((bh, bw, 3), np.float32) * rng.integers(20, 230, size=3)
        for _ in range(6):
            p = (int(rng.integers(0, bw)), int(rng.integers(0, bh)))
            cv2.circle(cover, p, int(rng.integers(40, 220)), rng.integers(0, 255, size=3).tolist(), -1)
        text_lines(rng, cover, 40, 60, bw - 40, 300, color=(250, 250, 250), scale=1.6)
        canvas = place(rng, canvas, np.clip(cover, 0, 255).astype(np.uint8), width_frac=rng.uniform(0.5, 0.75), angle=float(rng.uniform(-10, 10)))
    canvas = lighting(rng, canvas, LIGHTS[int(rng.integers(0, 2))])
    return camera(rng, canvas)


def render_multi(sources, rng):
    W, H = frame_size(rng)
    canvas = background(rng, W, H)
    n = 2 if rng.random() < 0.7 else 3
    denoms = [DENOMS[int(rng.integers(0, 6))] for _ in range(n)]
    fan = rng.random() < 0.35
    for i, d in enumerate(denoms):
        note, _ = note_for(sources, rng, d)
        if fan:
            center = (W * 0.5 + (i - (n - 1) / 2) * W * 0.12, H * 0.5 + (i - (n - 1) / 2) * H * 0.05)
            angle = float(-20 + i * 20 + rng.uniform(-5, 5))
            frac = 0.6
        elif W < H:
            center = (W * 0.5 + rng.uniform(-0.05, 0.05) * W, H * (i + 0.5) / n)
            angle = float(rng.uniform(-10, 10))
            frac = 0.75 if n == 2 else 0.6
        else:
            center = (W * (i + 0.5) / n, H * 0.5 + rng.uniform(-0.05, 0.05) * H)
            angle = float(90 + rng.uniform(-10, 10))
            frac = 0.34 if n == 2 else 0.26
        canvas = place(rng, canvas, note, width_frac=frac, center=center, angle=angle)
    canvas = lighting(rng, canvas, "aydinlik")
    return camera(rng, canvas), denoms


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("src")
    ap.add_argument("out")
    ap.add_argument("--seed", type=int, default=7)
    ap.add_argument("--per-cell", type=int, default=5)
    args = ap.parse_args(argv)

    sources = load_sources(args.src)
    missing = [(d, f) for d in DENOMS for f in FACES if (d, f) not in sources]
    if missing:
        print("Eksik kaynak (diğer yüz kullanılacak):", missing, file=sys.stderr)
    if not any(d == k[0] for d in DENOMS for k in sources):
        print("Kaynak bulunamadı", file=sys.stderr)
        return 2
    rng = np.random.default_rng(args.seed)
    n = 0
    for d in DENOMS:
        for f in FACES:
            for c in CONDITIONS:
                for l in LIGHTS:
                    for i in range(args.per_cell):
                        save(os.path.join(args.out, "iyi", d, f"{f}_{c}_{l}_{i + 1:02d}.jpg"), render_good(sources, rng, d, f, c, l), rng)
                        n += 1
    for issue, count in (("bulanik", 20), ("kismi", 20), ("parlama", 10), ("karanlik", 10)):
        for i in range(count):
            d = DENOMS[i % 6]
            save(os.path.join(args.out, "kotu", d, f"{issue}_{i + 1:02d}.jpg"), render_bad(sources, rng, d, issue), rng)
            n += 1
    for kind, count in (("fis", 10), ("kart", 10), ("kapak", 5), ("zemin", 5)):
        for i in range(count):
            img = render_negative(rng, kind) if kind != "zemin" else camera(rng, lighting(rng, background(rng, *frame_size(rng)), "aydinlik"))
            save(os.path.join(args.out, "negatif", f"{kind}_{i + 1:02d}.jpg"), img, rng)
            n += 1
    for i in range(20):
        img, denoms = render_multi(sources, rng)
        save(os.path.join(args.out, "coklu", f"{'_'.join(denoms)}_{i + 1:02d}.jpg"), img, rng)
        n += 1
    print(f"{n} görüntü yazıldı: {args.out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
