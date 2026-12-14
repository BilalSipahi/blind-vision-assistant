import math
import os
import random
import shutil
import time
from pathlib import Path
import cv2
import numpy as np

random.seed(42)
np.random.seed(42)

SCRATCH = Path(r"C:\Users\ameli\.gemini\antigravity\brain\c43c4ac1-b237-405c-b3de-560949702d6c\scratch")
BASE = SCRATCH / "currency_v2"
RAW = BASE / "raw_sources"
YOLO_DS = BASE / "yolo_ds"
CLS_DS = BASE / "cls_ds"

CLASSES = [
    "coin_5",
    "coin_10",
    "coin_25",
    "coin_50",
    "coin_100",
    "coin_500",
    "banknote_5",
    "banknote_10",
    "banknote_20",
    "banknote_50",
    "banknote_100",
    "banknote_200",
]
CLS_NAMES_13 = CLASSES + ["NOT_MONEY"]
CLASS_TO_ID = {c: i for i, c in enumerate(CLASSES)}

COIN_DIAM_MM = {
    "coin_5": 17.50,
    "coin_10": 18.50,
    "coin_25": 20.50,
    "coin_50": 23.85,
    "coin_100": 26.15,
    "coin_500": 28.15,
}
BANKNOTE_MM = {
    "banknote_5": (130.0, 64.0),
    "banknote_10": (136.0, 64.0),
    "banknote_20": (142.0, 68.0),
    "banknote_50": (148.0, 68.0),
    "banknote_100": (154.0, 72.0),
    "banknote_200": (160.0, 72.0),
}

def imread_unicode(path: Path, flags=cv2.IMREAD_UNCHANGED):
    try:
        data = np.fromfile(str(path), dtype=np.uint8)
        if data.size == 0:
            return None
        return cv2.imdecode(data, flags)
    except Exception:
        return None

def imwrite_jpg(path: Path, img: np.ndarray, quality: int = 86):
    path.parent.mkdir(parents=True, exist_ok=True)
    ok, buf = cv2.imencode(".jpg", img, [int(cv2.IMWRITE_JPEG_QUALITY), quality])
    if ok:
        buf.tofile(str(path))

def make_circular_rgba(img: np.ndarray) -> np.ndarray:
    if img is None:
        return None
    if img.ndim == 2:
        img = cv2.cvtColor(img, cv2.COLOR_GRAY2BGRA)
    elif img.shape[2] == 3:
        h, w = img.shape[:2]
        gray = cv2.cvtColor(img, cv2.COLOR_BGR2GRAY)
        mask_fg = (gray < 246).astype(np.uint8)
        if 0.25 < mask_fg.mean() < 0.92:
            ys, xs = np.where(mask_fg > 0)
            img = img[max(0, ys.min()):min(h, ys.max() + 1), max(0, xs.min()):min(w, xs.max() + 1)]
        bgra = cv2.cvtColor(img, cv2.COLOR_BGR2BGRA)
    else:
        bgra = img.copy()
        ys, xs = np.where(bgra[:, :, 3] > 20)
        if len(xs) > 10:
            bgra = bgra[ys.min():ys.max() + 1, xs.min():xs.max() + 1]

    bgra = cv2.resize(bgra, (256, 256), interpolation=cv2.INTER_AREA)
    yy, xx = np.ogrid[:256, :256]
    dist = np.sqrt((xx - 127.5) ** 2 + (yy - 127.5) ** 2)
    circle_alpha = np.clip((125.0 - dist) / 2.2, 0.0, 1.0)
    if img.shape[2] == 4:
        final_a = np.minimum(bgra[:, :, 3].astype(np.float32) / 255.0, circle_alpha)
    else:
        final_a = circle_alpha
    bgra[:, :, 3] = (final_a * 255.0).astype(np.uint8)
    return bgra

def make_rect_rgba(img: np.ndarray) -> np.ndarray:
    if img is None:
        return None
    if img.ndim == 2:
        img = cv2.cvtColor(img, cv2.COLOR_GRAY2BGRA)
    elif img.shape[2] == 3:
        bgra = cv2.cvtColor(img, cv2.COLOR_BGR2BGRA)
        bgra[:, :, 3] = 255
    else:
        bgra = img.copy()
        ys, xs = np.where(bgra[:, :, 3] > 20)
        if len(xs) > 10:
            bgra = bgra[ys.min():ys.max() + 1, xs.min():xs.max() + 1]
    h, w = bgra.shape[:2]
    if h > w:
        bgra = cv2.rotate(bgra, cv2.ROTATE_90_CLOCKWISE)
        h, w = bgra.shape[:2]
    target_w = 480
    target_h = max(110, int(round(h * target_w / float(w))))
    bgra = cv2.resize(bgra, (target_w, target_h), interpolation=cv2.INTER_AREA)
    a = bgra[:, :, 3].astype(np.float32)
    a[:2, :] *= 0.4; a[-2:, :] *= 0.4; a[:, :2] *= 0.4; a[:, -2:] *= 0.4
    bgra[:, :, 3] = np.clip(a, 0, 255).astype(np.uint8)
    return bgra

def load_templates():
    templates = {c: [] for c in CLASSES}
    wm_root = RAW / "wikimedia_templates"
    for cls in CLASSES:
        cdir = wm_root / cls
        if not cdir.exists():
            continue
        for p in sorted(cdir.glob("*")):
            im = imread_unicode(p)
            if im is None:
                continue
            h, w = im.shape[:2]
            if cls.startswith("coin_"):
                if w > h * 1.55:
                    for half in (im[:, : w // 2], im[:, w // 2 :]):
                        c_rgba = make_circular_rgba(half)
                        if c_rgba is not None:
                            templates[cls].append(c_rgba)
                else:
                    c_rgba = make_circular_rgba(im)
                    if c_rgba is not None:
                        templates[cls].append(c_rgba)
            else:
                r_rgba = make_rect_rgba(im)
                if r_rgba is not None:
                    templates[cls].append(r_rgba)

    mp_map = {
        "5_kurus_coin_new.png": "coin_5", "10_kurus_coin_new.png": "coin_10",
        "25_kurus_coin_new.png": "coin_25", "50_kurus_coin_new.png": "coin_50",
        "1_tl_coin_new.png": "coin_100", "5_tl_new.png": "banknote_5",
        "10_tl_new.png": "banknote_10", "20_tl_new.png": "banknote_20",
        "50_tl_new.png": "banknote_50", "100_tl_new.png": "banknote_100",
        "200_tl_new.png": "banknote_200",
    }
    for p in (RAW / "github" / "mesutpeker_para").rglob("*.png"):
        cls = mp_map.get(p.name)
        if not cls:
            continue
        im = imread_unicode(p)
        if im is not None:
            templates[cls].append(make_circular_rgba(im) if cls.startswith("coin_") else make_rect_rgba(im))

    at_dir = list((RAW / "github" / "AlperenTaskin_turkish_lira_banknotes_recognition").rglob("banknotes"))
    if at_dir:
        for p in sorted(at_dir[0].glob("*.jpg")):
            cls = f"banknote_{p.stem.split('-')[0]}"
            if cls in templates:
                im = imread_unicode(p)
                if im is not None:
                    templates[cls].append(make_rect_rgba(im))
    return templates

def build_procedural_bg_bank(n=90):
    """Pre-generate 90 diverse wood/marble/matte/granite/cloth 640x640 textures ONCE (~1.5 sec total!)."""
    bank = []
    h, w = 640, 640
    y = np.linspace(0, 1, h, dtype=np.float32)[:, None]
    x = np.linspace(0, 1, w, dtype=np.float32)[None, :]
    for i in range(n):
        kind = ["wood_v", "wood_h", "marble", "matte_dark", "granite", "skin_cloth"][i % 6]
        if kind in ("wood_v", "wood_h"):
            base_b = random.uniform(70, 165)
            base_g = base_b + random.uniform(14, 38)
            base_r = base_g + random.uniform(12, 36)
            axis = x if kind == "wood_v" else y
            ortho = y if kind == "wood_v" else x
            warp = 0.03 * np.sin(ortho * random.uniform(4, 14) + random.uniform(0, 6.28))
            grain = (
                17.0 * np.sin((axis + warp) * random.uniform(28, 78) * math.pi)
                + 8.5 * np.sin((axis * 1.3 - warp) * random.uniform(88, 175) * math.pi)
                + 9.0 * np.sin(axis * random.uniform(5, 16) * math.pi)
            )
            bg = np.stack([base_b + grain * 0.75, base_g + grain * 0.90, base_r + grain], axis=2)
            grad = np.linspace(random.uniform(-22, 8), random.uniform(-8, 24), w, dtype=np.float32)[None, :, None]
            bg = np.clip(bg + grad, 0, 255).astype(np.uint8)
        elif kind == "marble":
            base = random.uniform(165, 228)
            low = cv2.GaussianBlur(np.random.normal(0, 1, (80, 80)).astype(np.float32), (0, 0), 2.5)
            low = cv2.resize(low, (w, h))
            vein = np.power(np.abs(np.sin((x * random.uniform(5, 16) + y * random.uniform(4, 14)) + low * 5.5)), 0.25)
            shade = (0.55 + 0.45 * vein) * base
            bg = np.stack([shade * random.uniform(0.96, 1.03), shade, shade * random.uniform(0.95, 1.03)], axis=2)
            bg = np.clip(bg, 0, 255).astype(np.uint8)
        elif kind == "matte_dark":
            val = random.uniform(25, 85)
            bg = np.full((h, w, 3), val, dtype=np.uint8)
        elif kind == "granite":
            small = np.random.randint(75, 215, (160, 160, 3), dtype=np.uint8)
            bg = cv2.GaussianBlur(cv2.resize(small, (w, h), interpolation=cv2.INTER_CUBIC), (3, 3), 0)
        else:
            b = random.uniform(105, 175)
            g = b + random.uniform(16, 42)
            r = g + random.uniform(16, 45)
            bg = np.empty((h, w, 3), dtype=np.uint8)
            bg[:, :, 0] = int(b); bg[:, :, 1] = int(g); bg[:, :, 2] = int(r)
        bank.append(bg)
    return bank

def draw_hard_distractors(bg: np.ndarray) -> np.ndarray:
    h, w = bg.shape[:2]
    out = bg.copy()
    for _ in range(random.randint(1, 3)):
        dtype = random.choice(["dark_mouse", "blank_cap", "paper_card"])
        if dtype == "dark_mouse":
            cx, cy = random.randint(0, w), random.randint(0, h)
            ax, ay = random.randint(int(w * 0.14), int(w * 0.36)), random.randint(int(h * 0.18), int(h * 0.42))
            ang = random.uniform(0, 180)
            col = random.randint(24, 70)
            cv2.ellipse(out, (cx, cy), (ax, ay), ang, 0, 360, (col, col, col), -1)
            cv2.ellipse(out, (cx - ax // 4, cy - ay // 4), (ax // 2, ay // 2), ang, 0, 360, (col + 28, col + 28, col + 28), -1)
            out = cv2.GaussianBlur(out, (3, 3), 0.6)
        elif dtype == "blank_cap":
            cx, cy = random.randint(int(w * 0.12), int(w * 0.88)), random.randint(int(h * 0.12), int(h * 0.88))
            r = random.randint(int(min(h, w) * 0.05), int(min(h, w) * 0.15))
            col = (random.randint(30, 230), random.randint(30, 230), random.randint(30, 230))
            cv2.circle(out, (cx + 4, cy + 5), r, (28, 28, 28), -1)
            cv2.circle(out, (cx, cy), r, col, -1)
            cv2.circle(out, (cx, cy), int(r * 0.80), (max(0, col[0] - 28), max(0, col[1] - 28), max(0, col[2] - 28)), 2)
        else:
            rw, rh = random.randint(int(w * 0.18), int(w * 0.45)), random.randint(int(h * 0.10), int(h * 0.28))
            x0, y0 = random.randint(0, max(1, w - rw)), random.randint(0, max(1, h - rh))
            col = (random.randint(185, 245), random.randint(185, 245), random.randint(185, 245))
            cv2.rectangle(out, (x0, y0), (x0 + rw, y0 + rh), col, -1)
            for li in range(random.randint(2, 5)):
                ly = y0 + int((li + 1) * rh / 7)
                cv2.line(out, (x0 + 8, ly), (x0 + rw - random.randint(8, rw // 2), ly), (75, 75, 75), 2)
    return out

# Precompute normalized grids for fast glare/sheen ops on 256x256 coin sprites
_G256_Y, _G256_X = np.mgrid[0:256, 0:256].astype(np.float32) / 256.0

def augment_coin_photometric(rgba: np.ndarray) -> np.ndarray:
    out = rgba.copy()
    bgr = out[:, :, :3].astype(np.float32)
    mode = random.choices(
        ["normal", "overexposed_glare", "pale_2023_mint", "worn_tarnished", "directional_sheen"],
        weights=[0.22, 0.32, 0.18, 0.14, 0.14],
    )[0]
    if mode == "pale_2023_mint":
        hsv = cv2.cvtColor(out[:, :, :3], cv2.COLOR_BGR2HSV).astype(np.float32)
        hsv[:, :, 1] *= random.uniform(0.30, 0.65)
        hsv[:, :, 2] = np.clip(hsv[:, :, 2] * random.uniform(1.12, 1.38) + random.uniform(12, 34), 0, 255)
        bgr = cv2.cvtColor(hsv.astype(np.uint8), cv2.COLOR_HSV2BGR).astype(np.float32)
    elif mode == "overexposed_glare":
        hsv = cv2.cvtColor(out[:, :, :3], cv2.COLOR_BGR2HSV).astype(np.float32)
        hsv[:, :, 1] *= random.uniform(0.20, 0.60)
        bgr = cv2.cvtColor(hsv.astype(np.uint8), cv2.COLOR_HSV2BGR).astype(np.float32)
        bgr = bgr * random.uniform(0.38, 0.78) + random.uniform(62, 138)
        gx, gy = random.uniform(0.15, 0.85), random.uniform(0.15, 0.85)
        rad = random.uniform(0.35, 0.85)
        spot = np.exp(-((_G256_X - gx) ** 2 + (_G256_Y - gy) ** 2) / (2.0 * rad * rad))
        bgr += spot[:, :, None] * random.uniform(35, 92)
    elif mode == "worn_tarnished":
        hsv = cv2.cvtColor(out[:, :, :3], cv2.COLOR_BGR2HSV).astype(np.float32)
        hsv[:, :, 1] *= random.uniform(0.55, 0.92)
        hsv[:, :, 2] *= random.uniform(0.58, 0.92)
        bgr = cv2.cvtColor(hsv.astype(np.uint8), cv2.COLOR_HSV2BGR).astype(np.float32)
        if random.random() < 0.5:
            bgr = cv2.GaussianBlur(bgr, (3, 3), 0.7)
    elif mode == "directional_sheen":
        ang = random.uniform(0, 2 * math.pi)
        proj = (_G256_X - 0.5) * math.cos(ang) + (_G256_Y - 0.5) * math.sin(ang)
        bgr = bgr * (1.0 + proj[:, :, None] * random.uniform(0.35, 0.85)) + random.uniform(-10, 32)
    else:
        bgr = bgr * random.uniform(0.82, 1.24) + random.uniform(-16, 24)

    bgr[:, :, 0] *= random.uniform(0.88, 1.14)
    bgr[:, :, 2] *= random.uniform(0.88, 1.14)
    out[:, :, :3] = np.clip(bgr, 0, 255).astype(np.uint8)
    return out

def augment_banknote_photometric(rgba: np.ndarray) -> np.ndarray:
    out = rgba.copy()
    hsv = cv2.cvtColor(out[:, :, :3], cv2.COLOR_BGR2HSV).astype(np.float32)
    hsv[:, :, 1] *= random.uniform(0.68, 1.25)
    hsv[:, :, 2] *= random.uniform(0.62, 1.28)
    bgr = cv2.cvtColor(np.clip(hsv, 0, 255).astype(np.uint8), cv2.COLOR_HSV2BGR).astype(np.float32)
    h, w = bgr.shape[:2]
    if random.random() < 0.65:
        x1d = np.linspace(-0.5, 0.5, w, dtype=np.float32)
        fold = 1.0 + random.uniform(0.10, 0.28) * np.sin(x1d * random.uniform(5.0, 13.0) + random.uniform(0, 6.28))
        bgr *= fold[None, :, None]
    bgr[:, :, 0] *= random.uniform(0.88, 1.14)
    bgr[:, :, 2] *= random.uniform(0.88, 1.14)
    out[:, :, :3] = np.clip(bgr, 0, 255).astype(np.uint8)
    return out

def warp_sprite_3d(rgba: np.ndarray, target_w: int, target_h: int, angle_deg: float, tilt_strength: float = 0.16) -> np.ndarray:
    resized = cv2.resize(rgba, (max(14, target_w), max(14, target_h)), interpolation=cv2.INTER_AREA)
    h, w = resized.shape[:2]
    diag = int(math.ceil(math.hypot(w, h) * 1.18)) + 6
    canvas = np.zeros((diag, diag, 4), dtype=np.uint8)
    ox, oy = (diag - w) // 2, (diag - h) // 2
    canvas[oy : oy + h, ox : ox + w] = resized
    M = cv2.getRotationMatrix2D((diag / 2.0, diag / 2.0), angle_deg, 1.0)
    rot = cv2.warpAffine(canvas, M, (diag, diag), flags=cv2.INTER_LINEAR, borderMode=cv2.BORDER_CONSTANT, borderValue=(0, 0, 0, 0))
    if tilt_strength > 0.02:
        s = diag
        src = np.float32([[0, 0], [s, 0], [s, s], [0, s]])
        dx, dy = s * random.uniform(-tilt_strength, tilt_strength), s * random.uniform(-tilt_strength, tilt_strength)
        sq_x, sq_y = random.uniform(1.0 - tilt_strength * 0.85, 1.0), random.uniform(1.0 - tilt_strength * 0.85, 1.0)
        dst = np.float32([
            [s * (1 - sq_x) * 0.5 + max(0, dx), s * (1 - sq_y) * 0.5 + max(0, dy)],
            [s * (1 + sq_x) * 0.5 + min(0, dx), s * (1 - sq_y) * 0.5 - min(0, dy)],
            [s * (1 + sq_x) * 0.5 - max(0, dx), s * (1 + sq_y) * 0.5 - max(0, dy)],
            [s * (1 - sq_x) * 0.5 - min(0, dx), s * (1 + sq_y) * 0.5 + min(0, dy)],
        ])
        rot = cv2.warpPerspective(rot, cv2.getPerspectiveTransform(src, dst), (s, s), flags=cv2.INTER_LINEAR, borderMode=cv2.BORDER_CONSTANT, borderValue=(0, 0, 0, 0))
    ys, xs = np.where(rot[:, :, 3] > 24)
    if len(xs) < 8:
        return resized
    return rot[ys.min() : ys.max() + 1, xs.min() : xs.max() + 1]

def composite_with_shadow(bg: np.ndarray, sprite: np.ndarray, cx: int, cy: int):
    H, W = bg.shape[:2]
    sh, sw = sprite.shape[:2]
    x0, y0 = cx - sw // 2, cy - sh // 2
    x1, y1 = x0 + sw, y0 + sh
    ix0, iy0, ix1, iy1 = max(0, x0), max(0, y0), min(W, x1), min(H, y1)
    if ix1 - ix0 < 12 or iy1 - iy0 < 12:
        return None
    if ((ix1 - ix0) * (iy1 - iy0)) / float(max(1, sw * sh)) < 0.42:
        return None

    sdx, sdy = random.randint(-6, 8), random.randint(2, 9)
    sx0, sy0, sx1, sy1 = max(0, x0 + sdx), max(0, y0 + sdy), min(W, x1 + sdx), min(H, y1 + sdy)
    if sx1 > sx0 and sy1 > sy0:
        a_sh = sprite[sy0 - (y0 + sdy) : sy1 - (y0 + sdy), sx0 - (x0 + sdx) : sx1 - (x0 + sdx), 3]
        k = max(5, min(15, (min(sw, sh) // 16) | 1))
        a_sh = cv2.GaussianBlur(a_sh, (k, k), 0).astype(np.float32) * (random.uniform(0.18, 0.38) / 255.0)
        bg[sy0:sy1, sx0:sx1] = (bg[sy0:sy1, sx0:sx1].astype(np.float32) * (1.0 - a_sh[:, :, None])).astype(np.uint8)

    sub = sprite[iy0 - y0 : iy1 - y0, ix0 - x0 : ix1 - x0]
    a = sub[:, :, 3:4].astype(np.float32) * (1.0 / 255.0)
    fg = sub[:, :, :3].astype(np.float32)
    dst = bg[iy0:iy1, ix0:ix1].astype(np.float32)
    bg[iy0:iy1, ix0:ix1] = np.clip(fg * a + dst * (1.0 - a), 0, 255).astype(np.uint8)

    ys, xs = np.where(sub[:, :, 3] > 24)
    if len(xs) < 10:
        return None
    return ix0 + int(xs.min()), iy0 + int(ys.min()), ix0 + int(xs.max()) + 1, iy0 + int(ys.max()) + 1

def apply_camera_video_effects(img: np.ndarray, force_motion: bool = False) -> np.ndarray:
    out = img
    if force_motion or random.random() < 0.25:
        k = random.choice([3, 5, 7])
        kernel = np.zeros((k, k), dtype=np.float32)
        ang = random.uniform(0, math.pi)
        c = k // 2
        for i in range(k):
            x = int(round(c + (i - c) * math.cos(ang)))
            y = int(round(c + (i - c) * math.sin(ang)))
            if 0 <= x < k and 0 <= y < k:
                kernel[y, x] = 1.0
        kernel /= max(1.0, kernel.sum())
        out = cv2.filter2D(out, -1, kernel)
    elif random.random() < 0.16:
        out = cv2.GaussianBlur(out, (3, 3), random.uniform(0.5, 1.3))

    if random.random() < 0.35:
        alpha = random.uniform(0.86, 1.16)
        beta = random.uniform(-12, 16)
        out = cv2.convertScaleAbs(out, alpha=alpha, beta=beta)
    return out

def boxes_overlap_too_much(b1, b2, max_iou=0.16):
    x0, y0, x1, y1 = max(b1[0], b2[0]), max(b1[1], b2[1]), min(b1[2], b2[2]), min(b1[3], b2[3])
    inter = max(0, x1 - x0) * max(0, y1 - y0)
    if inter == 0:
        return False
    a1 = max(1, (b1[2] - b1[0]) * (b1[3] - b1[1]))
    a2 = max(1, (b2[2] - b2[0]) * (b2[3] - b2[1]))
    return (inter / float(min(a1, a2))) > max_iou

def save_crop_for_cls(img: np.ndarray, box, cls_name: str, split: str, cls_counts: dict, max_per_cls: int):
    if cls_counts[split][cls_name] >= max_per_cls:
        return
    H, W = img.shape[:2]
    x0, y0, x1, y1 = box
    bw, bh = x1 - x0, y1 - y0
    if bw < 20 or bh < 20:
        return
    pad_x = int(bw * random.uniform(0.03, 0.14))
    pad_y = int(bh * random.uniform(0.03, 0.14))
    crop = img[max(0, y0 - pad_y):min(H, y1 + pad_y), max(0, x0 - pad_x):min(W, x1 + pad_x)]
    if crop.size == 0:
        return
    ch, cw = crop.shape[:2]
    side = max(ch, cw)
    sq = np.full((side, side, 3), 114, dtype=np.uint8)
    oy, ox = (side - ch) // 2, (side - cw) // 2
    sq[oy : oy + ch, ox : ox + cw] = crop
    sq = cv2.resize(sq, (224, 224), interpolation=cv2.INTER_AREA)
    cnum = cls_counts[split][cls_name]
    cls_counts[split][cls_name] += 1
    imwrite_jpg(CLS_DS / split / cls_name / f"{cls_name}_{cnum:05d}.jpg", sq, quality=random.randint(76, 92))

def main():
    t0 = time.time()
    if YOLO_DS.exists():
        shutil.rmtree(YOLO_DS)
    if CLS_DS.exists():
        shutil.rmtree(CLS_DS)

    for sp in ("train", "val"):
        (YOLO_DS / "images" / sp).mkdir(parents=True, exist_ok=True)
        (YOLO_DS / "labels" / sp).mkdir(parents=True, exist_ok=True)
        for cname in CLS_NAMES_13:
            (CLS_DS / sp / cname).mkdir(parents=True, exist_ok=True)

    templates = load_templates()
    proc_bank = build_procedural_bg_bank(90)
    print(f"Loaded templates & 90 procedural textures in {time.time()-t0:.1f}s", flush=True)

    # Pre-cache 450 real train BGs + 150 real val BGs + ALL 123 real Wikimedia video frames in RAM (~150 MB -> 10x faster!)
    bg_train_paths = list((SCRATCH / "bv30_v2" / "images" / "train").glob("*.jpg"))
    bg_val_paths = list((SCRATCH / "bv30_v2" / "images" / "val").glob("*.jpg"))
    random.shuffle(bg_train_paths)
    random.shuffle(bg_val_paths)
    vid_frames = sorted((RAW / "real_video_frames").glob("*.jpg"))
    v_cut = int(len(vid_frames) * 0.8)

    def preload_imgs(paths, limit):
        out = []
        for p in paths[:limit]:
            im = imread_unicode(p, cv2.IMREAD_COLOR)
            if im is not None and min(im.shape[:2]) >= 160:
                out.append(cv2.resize(im, (640, 640), interpolation=cv2.INTER_AREA))
        return out

    real_bg_train = preload_imgs(bg_train_paths, 520)
    real_bg_val = preload_imgs(bg_val_paths, 160)
    vid_bg_train = preload_imgs(vid_frames[:v_cut], 120)
    vid_bg_val = preload_imgs(vid_frames[v_cut:], 40)
    print(f"Preloaded real BGs in {time.time()-t0:.1f}s: train={len(real_bg_train)}, val={len(real_bg_val)}, real_vid={len(vid_bg_train)}/{len(vid_bg_val)}", flush=True)

    oz_root = list((RAW / "github" / "ozgurshn_TurkishBanknoteDataset").glob("TurkishBanknoteDataset*"))[0]
    oz_train_items = []
    for denom in ("5", "10", "20", "50", "100", "200"):
        cdir = oz_root / "train" / denom
        if cdir.exists():
            for p in sorted(cdir.glob("*.jpg")) + sorted(cdir.glob("*.png")):
                oz_train_items.append((p, f"banknote_{denom}"))
    random.shuffle(oz_train_items)
    oz_cut = int(len(oz_train_items) * 0.88)
    oz_splits = {"train": oz_train_items[:oz_cut], "val": oz_train_items[oz_cut:]}

    cls_counts = {"train": {c: 0 for c in CLS_NAMES_13}, "val": {c: 0 for c in CLS_NAMES_13}}
    MAX_CLS_TRAIN = 1400
    MAX_CLS_VAL = 220

    def sample_bg(split: str):
        r = random.random()
        if r < 0.38:
            im = random.choice(proc_bank).copy()
            if random.random() < 0.5:
                im = cv2.flip(im, random.choice([0, 1, -1]))
            im = cv2.convertScaleAbs(im, alpha=random.uniform(0.84, 1.18), beta=random.uniform(-16, 16))
        elif r < 0.50 and len(vid_bg_train) > 0:
            im = random.choice(vid_bg_train if split == "train" else vid_bg_val).copy()
        else:
            im = random.choice(real_bg_train if split == "train" else real_bg_val).copy()
        if random.random() < 0.42:
            # Portrait phone aspect (480x640)
            im = im[:, 80:560].copy()
        return im

    def write_yolo_sample(split: str, name: str, img: np.ndarray, annos: list):
        H, W = img.shape[:2]
        imwrite_jpg(YOLO_DS / "images" / split / f"{name}.jpg", img, quality=random.randint(74, 92))
        lines = []
        for cls_name, (x0, y0, x1, y1) in annos:
            cid = CLASS_TO_ID[cls_name]
            bw, bh = (x1 - x0) / W, (y1 - y0) / H
            if bw >= 0.025 and bh >= 0.025:
                lines.append(f"{cid} {((x0+x1)*0.5)/W:.6f} {((y0+y1)*0.5)/H:.6f} {bw:.6f} {bh:.6f}")
        (YOLO_DS / "labels" / split / f"{name}.txt").write_text("\n".join(lines), encoding="utf-8")

    # PART A: Real Hand-Held Banknotes (ozgurshn/train — ozgurshn/test 180 imgs KEPT 100% UNSEEN!)
    print("=== Part A: REAL hand-held Turkish banknotes (ozgurshn/train) ===", flush=True)
    for split, items in oz_splits.items():
        max_c = MAX_CLS_TRAIN if split == "train" else MAX_CLS_VAL
        for i, (img_p, cls_name) in enumerate(items):
            im = imread_unicode(img_p, cv2.IMREAD_COLOR)
            if im is None:
                continue
            for rot_i in range(2 if split == "train" else 1):
                rim = im if rot_i == 0 else cv2.rotate(im, random.choice([cv2.ROTATE_90_CLOCKWISE, cv2.ROTATE_180, cv2.ROTATE_90_COUNTERCLOCKWISE]))
                save_crop_for_cls(rim, (0, 0, rim.shape[1], rim.shape[0]), cls_name, split, cls_counts, max_c)
            for r in range(2 if split == "train" else 1):
                bg = sample_bg(split)
                H, W = bg.shape[:2]
                if r == 0 and random.random() < 0.45:
                    scene = cv2.resize(im, (W, H), interpolation=cv2.INTER_CUBIC)
                    annos = [(cls_name, (int(W * 0.04), int(H * 0.04), int(W * 0.96), int(H * 0.96)))]
                else:
                    scale = random.uniform(0.38, 0.78)
                    nw = int(W * scale)
                    nh = min(H - 16, int(W * scale * random.uniform(0.75, 1.12)))
                    patch = cv2.resize(im, (nw, nh), interpolation=cv2.INTER_CUBIC)
                    if random.random() < 0.5:
                        patch = cv2.flip(patch, random.choice([0, 1]))
                    rgba_p = cv2.cvtColor(patch, cv2.COLOR_BGR2BGRA)
                    mask = np.zeros((nh, nw), dtype=np.uint8)
                    cv2.rectangle(mask, (5, 5), (nw - 6, nh - 6), 255, -1)
                    rgba_p[:, :, 3] = cv2.GaussianBlur(mask, (13, 13), 0)
                    cx = random.randint(nw // 2, max(nw // 2, W - nw // 2))
                    cy = random.randint(nh // 2, max(nh // 2, H - nh // 2))
                    box = composite_with_shadow(bg, rgba_p, cx, cy)
                    if box is None:
                        continue
                    scene = bg
                    annos = [(cls_name, box)]
                write_yolo_sample(split, f"real_oz_{i:04d}_{r}", apply_camera_video_effects(scene), annos)

    # PART B: Photorealistic Multi-Scale Coins, Banknotes & Mixed Scenes
    print(f"=== Part B: Multi-scale Glare/360/Macro/Clipped scenes ({time.time()-t0:.1f}s) ===", flush=True)
    coin_classes = [c for c in CLASSES if c.startswith("coin_")]
    bn_classes = [c for c in CLASSES if c.startswith("banknote_")]
    for split, n_scenes in (("train", 3400), ("val", 460)):
        max_c = MAX_CLS_TRAIN if split == "train" else MAX_CLS_VAL
        for idx in range(n_scenes):
            bg = sample_bg(split)
            H, W = bg.shape[:2]
            min_dim = min(H, W)
            if random.random() < 0.22:
                bg = draw_hard_distractors(bg)
            scen = random.choices(["multi_coin", "macro_coin", "banknotes", "mixed"], weights=[0.40, 0.22, 0.24, 0.14])[0]
            annos, placed = [], []
            if scen in ("banknotes", "mixed"):
                for _ in range(1 if (scen == "mixed" or random.random() < 0.68) else 2):
                    cls = random.choice(bn_classes)
                    aug = augment_banknote_photometric(random.choice(templates[cls]))
                    bw_mm, bh_mm = BANKNOTE_MM[cls]
                    tw = int(W * random.uniform(0.32, 0.80))
                    th = max(46, int(round(tw * bh_mm / bw_mm)))
                    sprite = warp_sprite_3d(aug, tw, th, random.uniform(0, 360), random.uniform(0.03, 0.18))
                    for _t in range(6):
                        cx, cy = random.randint(int(W * 0.12), int(W * 0.88)), random.randint(int(H * 0.12), int(H * 0.88))
                        cand = (cx - sprite.shape[1] // 2, cy - sprite.shape[0] // 2, cx + sprite.shape[1] // 2, cy + sprite.shape[0] // 2)
                        if not any(boxes_overlap_too_much(cand, pb, 0.25) for pb in placed):
                            box = composite_with_shadow(bg, sprite, cx, cy)
                            if box:
                                annos.append((cls, box)); placed.append(box)
                            break
            if scen in ("multi_coin", "macro_coin", "mixed"):
                if scen == "macro_coin":
                    n_coins = 1 if random.random() < 0.72 else 2
                    px_per_mm = (min_dim * random.uniform(0.32, 0.62)) / 25.0
                elif scen == "mixed":
                    n_coins = random.randint(1, 3)
                    px_per_mm = (min_dim * random.uniform(0.11, 0.24)) / 25.0
                else:
                    n_coins = random.randint(1, 6)
                    px_per_mm = (min_dim * random.uniform(0.08, 0.30)) / 25.0
                for _ in range(n_coins):
                    cls = random.choices(coin_classes, weights=[0.13, 0.13, 0.17, 0.20, 0.20, 0.17])[0]
                    aug = augment_coin_photometric(random.choice(templates[cls]))
                    diam_px = max(24, min(int(min_dim * 0.70), int(round(COIN_DIAM_MM[cls] * px_per_mm * random.uniform(0.92, 1.08)))))
                    sprite = warp_sprite_3d(aug, diam_px, diam_px, random.uniform(0, 360), random.uniform(0.02, 0.17))
                    allow_edge = (random.random() < 0.12) and (scen != "macro_coin")
                    for _t in range(10):
                        if allow_edge:
                            edge = random.choice(["l", "r", "t", "b"])
                            cx = random.randint(0, W - 1) if edge in ("t", "b") else (random.randint(0, diam_px // 3) if edge == "l" else random.randint(W - diam_px // 3, W - 1))
                            cy = random.randint(0, H - 1) if edge in ("l", "r") else (random.randint(0, diam_px // 3) if edge == "t" else random.randint(H - diam_px // 3, H - 1))
                        else:
                            m = min(diam_px // 2, min_dim // 4)
                            cx, cy = random.randint(m, max(m, W - m)), random.randint(m, max(m, H - m))
                        cand = (cx - sprite.shape[1] // 2, cy - sprite.shape[0] // 2, cx + sprite.shape[1] // 2, cy + sprite.shape[0] // 2)
                        if not any(boxes_overlap_too_much(cand, pb, 0.12) for pb in placed):
                            box = composite_with_shadow(bg, sprite, cx, cy)
                            if box:
                                annos.append((cls, box)); placed.append(box)
                            break
            if not annos:
                continue
            bg = apply_camera_video_effects(bg)
            write_yolo_sample(split, f"syn_{idx:05d}", bg, annos)
            for cls_name, box in annos:
                save_crop_for_cls(bg, box, cls_name, split, cls_counts, max_c)

    # PART C: Hand-Held Camera VIDEO Sequences (150 train / 20 val x 5 frames = 750 / 100 video frames!)
    print(f"=== Part C: Hand-held Video Sequences ({time.time()-t0:.1f}s) ===", flush=True)
    for split, n_vids in (("train", 150), ("val", 20)):
        max_c = MAX_CLS_TRAIN if split == "train" else MAX_CLS_VAL
        for vi in range(n_vids):
            master = cv2.resize(sample_bg(split), (960, 960))
            master_annos, placed = [], []
            if random.random() < 0.45:
                cls = random.choice(bn_classes)
                aug = augment_banknote_photometric(random.choice(templates[cls]))
                tw = random.randint(280, 460)
                bw_mm, bh_mm = BANKNOTE_MM[cls]
                sprite = warp_sprite_3d(aug, tw, int(tw * bh_mm / bw_mm), random.uniform(0, 360), 0.14)
                box = composite_with_shadow(master, sprite, random.randint(250, 710), random.randint(250, 710))
                if box:
                    master_annos.append((cls, box)); placed.append(box)
            px_per_mm = random.uniform(4.2, 11.5)
            for _ in range(random.randint(2, 5)):
                cls = random.choice(coin_classes)
                aug = augment_coin_photometric(random.choice(templates[cls]))
                d = int(COIN_DIAM_MM[cls] * px_per_mm)
                sprite = warp_sprite_3d(aug, d, d, random.uniform(0, 360), 0.14)
                for _t in range(8):
                    cx, cy = random.randint(180, 780), random.randint(180, 780)
                    cand = (cx - d // 2, cy - d // 2, cx + d // 2, cy + d // 2)
                    if not any(boxes_overlap_too_much(cand, pb, 0.12) for pb in placed):
                        box = composite_with_shadow(master, sprite, cx, cy)
                        if box:
                            master_annos.append((cls, box)); placed.append(box)
                        break
            vx0, vy0 = random.randint(20, 220), random.randint(20, 220)
            dx, dy = random.uniform(-22, 22), random.uniform(-22, 22)
            zoom0, dz = random.uniform(0.86, 1.14), random.uniform(-0.04, 0.04)
            for fi in range(5):
                win = int(np.clip(640 / max(0.72, zoom0 + dz * fi), 460, 760))
                cx0 = int(np.clip(vx0 + dx * fi, 0, 960 - win))
                cy0 = int(np.clip(vy0 + dy * fi, 0, 960 - win))
                frame = cv2.resize(master[cy0 : cy0 + win, cx0 : cx0 + win], (640, 640), interpolation=cv2.INTER_AREA)
                sc = 640.0 / win
                f_annos = []
                for cls_name, (x0, y0, x1, y1) in master_annos:
                    nx0, ny0, nx1, ny1 = int((x0 - cx0) * sc), int((y0 - cy0) * sc), int((x1 - cx0) * sc), int((y1 - cy0) * sc)
                    cx0_b, cy0_b, cx1_b, cy1_b = max(0, nx0), max(0, ny0), min(640, nx1), min(640, ny1)
                    if cx1_b - cx0_b >= 22 and cy1_b - cy0_b >= 22:
                        if ((cx1_b - cx0_b) * (cy1_b - cy0_b)) / float(max(1, (nx1 - nx0) * (ny1 - ny0))) >= 0.45:
                            f_annos.append((cls_name, (cx0_b, cy0_b, cx1_b, cy1_b)))
                if not f_annos:
                    continue
                frame = apply_camera_video_effects(frame, force_motion=(fi % 2 == 1))
                write_yolo_sample(split, f"vidseq_{vi:04d}_f{fi}", frame, f_annos)
                if fi in (1, 3):
                    for cls_name, box in f_annos:
                        save_crop_for_cls(frame, box, cls_name, split, cls_counts, max_c)

    # PART D: MASSIVE Hard-Negative Non-Money Backgrounds (Real Photos + Real Video Frames + Mouse/Desk Distractors!)
    print(f"=== Part D: Hard-Negative Backgrounds & NOT_MONEY Crops ({time.time()-t0:.1f}s) ===", flush=True)
    for split, n_neg, max_nm in (("train", 1800, 4800), ("val", 260, 720)):
        r_pool = real_bg_train if split == "train" else real_bg_val
        v_pool = vid_bg_train if split == "train" else vid_bg_val
        for idx in range(n_neg):
            r = random.random()
            if r < 0.30:
                img = draw_hard_distractors(random.choice(proc_bank).copy())
            elif r < 0.42 and len(v_pool) > 0:
                img = v_pool[idx % len(v_pool)].copy()
            else:
                img = r_pool[idx % len(r_pool)].copy()
                if random.random() < 0.22:
                    img = draw_hard_distractors(img)
            if random.random() < 0.38:
                img = img[:, 80:560].copy()
            write_yolo_sample(split, f"hardneg_{idx:05d}", img, [])
            H, W = img.shape[:2]
            for _ in range(3):
                if cls_counts[split]["NOT_MONEY"] >= max_nm:
                    break
                cw = random.randint(int(W * 0.14), int(W * 0.72))
                ch = random.randint(int(H * 0.14), int(H * 0.72))
                x0, y0 = random.randint(0, max(0, W - cw)), random.randint(0, max(0, H - ch))
                save_crop_for_cls(img, (x0, y0, x0 + cw, y0 + ch), "NOT_MONEY", split, cls_counts, max_nm)

    yaml_lines = [
        f"path: {YOLO_DS.as_posix()}",
        "train: images/train",
        "val: images/val",
        f"nc: {len(CLASSES)}",
        "names:",
    ] + [f"  {i}: {name}" for i, name in enumerate(CLASSES)]
    (YOLO_DS / "data.yaml").write_text("\n".join(yaml_lines) + "\n", encoding="utf-8")

    n_yt = len(list((YOLO_DS / "images" / "train").glob("*.jpg")))
    n_yv = len(list((YOLO_DS / "images" / "val").glob("*.jpg")))
    print(f"\n=== DATASET BUILD COMPLETE IN {time.time()-t0:.1f}s ===", flush=True)
    print(f"Stage-1 Detection (12 classes): train={n_yt}, val={n_yv}", flush=True)
    for c in CLS_NAMES_13:
        print(f"  {c:14s}: train={cls_counts['train'][c]:5d} | val={cls_counts['val'][c]:4d}", flush=True)

if __name__ == "__main__":
    main()
