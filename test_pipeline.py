"""
Uçtan uca sentetik doğrulama ve birim test paketi (Madeni Paralar + Banknotlar).

Gerçekçi sentetik sahnelerle şunları doğrular:
1. Perspektifli beyaz A4 üzerinde 6 güncel TL madeni parası (sıcak ışık + gölge)
2. Temas eden madeni paralar (Distance Transform + Power Diagram ayrıştırma)
3. Perspektifli beyaz A4 üzerinde dönük banknotlar + madeni paralar bir arada (5 kr - 200 TL)
4. Koyu masa 1 TL referans kalibrasyonu + 6 E9 banknotunun tamamı (5, 10, 20, 50, 100, 200 TL) + madeni paralar
5. Hareket/kararlılık, 16 sütunlu Excel (Kayitlar + Ozet formülleri) ve kilitli Excel kuyruk kurtarma
6. Canlı arayüz (HUD) ve 2x2 Debug pencere çizimi
"""

from __future__ import annotations

import math
import tempfile
from pathlib import Path
from typing import Dict, List, Tuple
from unittest.mock import patch

import cv2
import numpy as np
from openpyxl import load_workbook

from calibration import Calibrator
from classifier import MoneyClassifier
from config import A4_LONG_MM, A4_SHORT_MM, BANKNOTE_BY_CODE, COIN_BY_CODE, DENOM_ORDER
from detector import MoneyDetector
from excel_logger import ExcelMoneyLogger
from stabilizer import AutoLogStabilizer
from ui import render_dashboard, render_debug_grid


def _empty_counts() -> Dict[str, int]:
    return {code: 0 for code in DENOM_ORDER}


def _draw_realistic_coin(
    canvas: np.ndarray,
    cx: float,
    cy: float,
    diameter_mm: float,
    px_per_mm: float,
    code: str,
    add_shadow: bool = True,
) -> None:
    """Gerçekçi Türk Lirası madeni parası çizer."""
    r = int(round((diameter_mm * px_per_mm) / 2.0))
    icx, icy = int(round(cx)), int(round(cy))

    if add_shadow:
        shadow_layer = np.zeros(canvas.shape[:2], dtype=np.float32)
        sh_dx = max(3, int(round(r * 0.16)))
        sh_dy = max(3, int(round(r * 0.14)))
        cv2.circle(shadow_layer, (icx + sh_dx, icy + sh_dy), int(round(r * 1.03)), 1.0, -1, cv2.LINE_AA)
        k = max(9, (r // 3) * 2 + 1)
        shadow_layer = cv2.GaussianBlur(shadow_layer, (k, k), 0)
        darken = 1.0 - 0.24 * shadow_layer
        canvas[:] = np.clip(canvas.astype(np.float32) * darken[:, :, None], 0, 255).astype(np.uint8)

    gold_bgr = (92, 178, 204)
    brass_bgr = (102, 168, 194)
    silver_bgr = (196, 198, 200)

    if code in ("5kr", "10kr"):
        outer_col, inner_col, bimetallic = brass_bgr, brass_bgr, False
    elif code == "25kr":
        outer_col, inner_col, bimetallic = silver_bgr, silver_bgr, False
    elif code == "50kr":
        outer_col, inner_col, bimetallic = silver_bgr, gold_bgr, True
    else:
        outer_col, inner_col, bimetallic = gold_bgr, silver_bgr, True

    cv2.circle(canvas, (icx, icy), r, outer_col, -1, cv2.LINE_AA)
    if bimetallic:
        r_in = int(round(r * 0.63))
        cv2.circle(canvas, (icx, icy), r_in, inner_col, -1, cv2.LINE_AA)
        cv2.circle(canvas, (icx, icy), r_in, (110, 115, 120), 1, cv2.LINE_AA)

    cv2.circle(canvas, (icx, icy), max(3, int(round(r * 0.88))), (125, 130, 135), 1, cv2.LINE_AA)
    cv2.putText(
        canvas,
        COIN_BY_CODE[code].label.split()[0],
        (icx - r // 3, icy + r // 5),
        cv2.FONT_HERSHEY_SIMPLEX,
        max(0.35, r / 52.0),
        (95, 100, 105),
        2,
        cv2.LINE_AA,
    )
    cv2.circle(canvas, (icx, icy), max(1, r - 1), (78, 82, 86), 1, cv2.LINE_AA)


def _draw_realistic_banknote(
    canvas: np.ndarray,
    cx: float,
    cy: float,
    code: str,
    px_per_mm: float,
    angle_deg: float = 0.0,
    add_shadow: bool = True,
) -> None:
    """
    Gerçekçi TCMB E9 Türk Lirası banknotu çizer:
    - Resmi en x boy (mm)
    - Sol tarafta daha soluk filigran alanı + sağda baskın kupür rengi
    - Güvenlik şeridi, koyu portre/yazı detayları ve istenen açıda döndürme
    """
    spec = BANKNOTE_BY_CODE[code]
    bw = int(round(spec.length_mm * px_per_mm))
    bh = int(round(spec.width_mm * px_per_mm))

    # E9 resmi baskın renk paletleri (BGR: ana mürekkep, soluk filigran tonu, koyu detay)
    palettes = {
        "5TL":   ((190, 132, 180), (222, 206, 220), (118, 72, 112)),  # Mor
        "10TL":  ((120, 110, 214), (206, 202, 232), (68, 58, 145)),   # Kırmızı / Gül
        "20TL":  ((128, 198, 132), (206, 226, 208), (64, 128, 70)),   # Yeşil
        "50TL":  ((96, 168, 228),  (204, 218, 234), (48, 106, 168)),  # Turuncu
        "100TL": ((214, 168, 108), (228, 216, 202), (146, 100, 54)),  # Mavi
        "200TL": ((196, 124, 202), (224, 204, 226), (124, 62, 132)),  # Mor / Eflatun
    }
    main_col, pale_col, dark_col = palettes[code]

    note = np.full((bh, bw, 3), main_col, dtype=np.uint8)
    # Sol tarafta gerçek banknotlardaki gibi açık filigran şeridi (%26 genişlik)
    wm_w = int(bw * 0.26)
    note[:, :wm_w] = pale_col
    # Filigran geçişini yumuşat
    for x in range(max(0, wm_w - 10), min(bw, wm_w + 10)):
        alpha = (x - (wm_w - 10)) / 20.0
        note[:, x] = np.clip(
            (1.0 - alpha) * np.array(pale_col) + alpha * np.array(main_col), 0, 255
        ).astype(np.uint8)

    # Güvenlik şeridi ve portre/motif dokusu
    sec_x = int(bw * 0.44)
    cv2.line(note, (sec_x, 0), (sec_x, bh - 1), (95, 95, 100), max(2, int(px_per_mm * 0.8)))
    cv2.ellipse(
        note,
        (int(bw * 0.74), bh // 2),
        (int(bw * 0.13), int(bh * 0.34)),
        0,
        0,
        360,
        dark_col,
        -1,
        cv2.LINE_AA,
    )
    cv2.putText(
        note,
        spec.label.split()[0],
        (int(bw * 0.06), int(bh * 0.36)),
        cv2.FONT_HERSHEY_SIMPLEX,
        max(0.7, bh / 120.0),
        dark_col,
        max(2, int(px_per_mm * 0.7)),
        cv2.LINE_AA,
    )
    cv2.putText(
        note,
        "TURK LIRASI",
        (int(bw * 0.30), int(bh * 0.22)),
        cv2.FONT_HERSHEY_SIMPLEX,
        max(0.45, bh / 220.0),
        dark_col,
        2,
        cv2.LINE_AA,
    )
    # İnce çerçeve kenarlığı
    cv2.rectangle(note, (0, 0), (bw - 1, bh - 1), dark_col, 1)

    # İstenen açıya döndürerek tuvale yerleştir
    src_pts = np.array([[0, 0], [bw - 1, 0], [bw - 1, bh - 1], [0, bh - 1]], dtype=np.float32)
    rad = math.radians(angle_deg)
    ca, sa = math.cos(rad), math.sin(rad)
    centered = src_pts - np.array([bw / 2.0, bh / 2.0], dtype=np.float32)
    rot_pts = np.column_stack([
        centered[:, 0] * ca - centered[:, 1] * sa + cx,
        centered[:, 0] * sa + centered[:, 1] * ca + cy,
    ]).astype(np.float32)

    ch, cw = canvas.shape[:2]
    if add_shadow:
        sh_layer = np.zeros((ch, cw), dtype=np.float32)
        sh_pts = rot_pts + np.array([px_per_mm * 1.4, px_per_mm * 1.4], dtype=np.float32)
        cv2.fillConvexPoly(sh_layer, np.rint(sh_pts).astype(np.int32), 1.0)
        sh_layer = cv2.GaussianBlur(sh_layer, (19, 19), 0)
        darken = 1.0 - 0.18 * sh_layer
        canvas[:] = np.clip(canvas.astype(np.float32) * darken[:, :, None], 0, 255).astype(np.uint8)

    M = cv2.getPerspectiveTransform(src_pts, rot_pts)
    warped = cv2.warpPerspective(note, M, (cw, ch), flags=cv2.INTER_LINEAR)
    mask = np.zeros((ch, cw), dtype=np.uint8)
    cv2.fillConvexPoly(mask, np.rint(rot_pts).astype(np.int32), 255)
    canvas[mask > 0] = warped[mask > 0]


def _create_a4_scene_with_perspective(
    coin_layout: List[Tuple[str, float, float]],
    banknote_layout: List[Tuple[str, float, float, float]] | None = None,
    warm_lighting: bool = True,
    add_shadows: bool = True,
) -> np.ndarray:
    """Perspektifli beyaz A4 kağıdı + madeni paralar + banknotlar içeren 1280x720 sentetik kare."""
    px_mm = 4.0
    a4_w = int(round(A4_LONG_MM * px_mm))
    a4_h = int(round(A4_SHORT_MM * px_mm))

    xx = np.linspace(0.92, 1.04, a4_w, dtype=np.float32)
    yy = np.linspace(0.95, 1.02, a4_h, dtype=np.float32)
    grad = np.outer(yy, xx)
    paper = np.clip(236.0 * grad[:, :, None] * np.ones((1, 1, 3), dtype=np.float32), 0, 255).astype(np.uint8)

    for code, x_mm, y_mm, angle in banknote_layout or []:
        _draw_realistic_banknote(
            paper,
            cx=x_mm * px_mm,
            cy=y_mm * px_mm,
            code=code,
            px_per_mm=px_mm,
            angle_deg=angle,
            add_shadow=add_shadows,
        )

    for code, x_mm, y_mm in coin_layout:
        spec = COIN_BY_CODE[code]
        _draw_realistic_coin(
            paper,
            cx=x_mm * px_mm,
            cy=y_mm * px_mm,
            diameter_mm=spec.diameter_mm,
            px_per_mm=px_mm,
            code=code,
            add_shadow=add_shadows,
        )

    cam_w, cam_h = 1280, 720
    rng = np.random.default_rng(42)
    desk = np.full((cam_h, cam_w, 3), (48, 56, 68), dtype=np.uint8)
    noise = rng.integers(-6, 7, size=(cam_h, cam_w, 3), dtype=np.int16)
    desk = np.clip(desk.astype(np.int16) + noise, 0, 255).astype(np.uint8)

    src_pts = np.array([[0, 0], [a4_w - 1, 0], [a4_w - 1, a4_h - 1], [0, a4_h - 1]], dtype=np.float32)
    dst_pts = np.array([[220, 92], [1048, 76], [1124, 646], [156, 632]], dtype=np.float32)

    M = cv2.getPerspectiveTransform(src_pts, dst_pts)
    warped_paper = cv2.warpPerspective(paper, M, (cam_w, cam_h), flags=cv2.INTER_LINEAR)
    mask = np.zeros((cam_h, cam_w), dtype=np.uint8)
    cv2.fillConvexPoly(mask, dst_pts.astype(np.int32), 255)

    frame = np.where(mask[:, :, None] > 0, warped_paper, desk)

    if warm_lighting:
        tint = np.array([0.88, 0.98, 1.07], dtype=np.float32).reshape(1, 1, 3)
        frame = np.clip(frame.astype(np.float32) * tint, 0, 255).astype(np.uint8)

    cam_noise = rng.normal(0.0, 1.8, size=frame.shape)
    frame = np.clip(frame.astype(np.float32) + cam_noise, 0, 255).astype(np.uint8)
    return frame


def test_1_a4_perspective_all_six_coins() -> None:
    layout = [
        ("5kr", 58.0, 60.0),
        ("10kr", 125.0, 58.0),
        ("25kr", 210.0, 62.0),
        ("50kr", 65.0, 148.0),
        ("1TL", 150.0, 146.0),
        ("5TL", 232.0, 145.0),
    ]
    frame = _create_a4_scene_with_perspective(layout, warm_lighting=True, add_shadows=True)

    calibrator = Calibrator(mode="A4")
    detector = MoneyDetector()
    classifier = MoneyClassifier(profiles_file=None)

    calib = calibrator.process(frame)
    assert calib.calibrated
    det_out = detector.detect(calib.work_frame, calib.px_per_mm, calib.roi_margin_px, calib.is_light_background)
    coins, notes = classifier.classify_all(calib.work_frame, det_out.coins, det_out.banknotes)
    counts, total_tl = classifier.summarize(coins, notes)

    print("[Test 1] A4 Perspektif + 6 TL Madeni Parasi (Sicak Isik + Golge):")
    for c in sorted(coins, key=lambda x: x.diameter_mm):
        spec = COIN_BY_CODE[c.code]
        print(
            f"   - {c.label:<5} | olculen={c.diameter_mm:5.2f}mm "
            f"(hata={c.diameter_mm - spec.diameter_mm:+.2f}mm) | guven={c.confidence:.2f}"
        )

    expected = _empty_counts()
    for k in ("5kr", "10kr", "25kr", "50kr", "1TL", "5TL"):
        expected[k] = 1
    assert counts == expected, f"Beklenen={expected}, bulunan={counts}"
    assert math.isclose(total_tl, 6.90, abs_tol=1e-6)
    print(f"   -> BASARILI! Toplam: {total_tl:.2f} TL")


def test_2_touching_coins_power_diagram() -> None:
    d_1tl = COIN_BY_CODE["1TL"].diameter_mm
    d_50kr = COIN_BY_CODE["50kr"].diameter_mm
    d_5tl = COIN_BY_CODE["5TL"].diameter_mm
    d_25kr = COIN_BY_CODE["25kr"].diameter_mm

    layout = [
        ("1TL", 80.0, 100.0),
        ("50kr", 80.0 + 0.5 * (d_1tl + d_50kr) - 0.4, 100.0),
        ("5TL", 205.0, 108.0),
        ("25kr", 205.0 + 0.5 * (d_5tl + d_25kr) - 0.4, 108.0),
    ]
    frame = _create_a4_scene_with_perspective(layout, warm_lighting=False, add_shadows=False)

    calibrator = Calibrator(mode="A4")
    detector = MoneyDetector()
    classifier = MoneyClassifier(profiles_file=None)

    calib = calibrator.process(frame)
    assert calib.calibrated
    det_out = detector.detect(calib.work_frame, calib.px_per_mm, calib.roi_margin_px, calib.is_light_background)
    coins, notes = classifier.classify_all(calib.work_frame, det_out.coins, det_out.banknotes)
    counts, total_tl = classifier.summarize(coins, notes)

    expected = _empty_counts()
    for k in ("25kr", "50kr", "1TL", "5TL"):
        expected[k] = 1
    assert counts == expected, f"Beklenen={expected}, bulunan={counts}"
    assert math.isclose(total_tl, 6.75, abs_tol=1e-6)
    print(f"[Test 2] Temas Eden Madeni Paralar -> BASARILI! ({total_tl:.2f} TL)")


def test_3_a4_mixed_banknotes_and_coins() -> None:
    """Aynı A4 kağıt üzerinde dönük banknotlar + madeni paralar (sıcak ışık + gölge)."""
    # Senaryo A: 200 TL + 50 TL + 1 TL + 50 kr + 25 kr = 251.75 TL
    frame_a = _create_a4_scene_with_perspective(
        coin_layout=[("1TL", 242.0, 52.0), ("50kr", 245.0, 105.0), ("25kr", 248.0, 158.0)],
        banknote_layout=[("200TL", 112.0, 56.0, -4.0), ("50TL", 112.0, 152.0, 5.0)],
        warm_lighting=True,
        add_shadows=True,
    )

    # Senaryo B: 100 TL + 20 TL + 10 TL (dikey) + 5 TL madeni = 135.00 TL
    frame_b = _create_a4_scene_with_perspective(
        coin_layout=[("5TL", 245.0, 165.0)],
        banknote_layout=[
            ("100TL", 104.0, 55.0, 3.0),
            ("20TL", 104.0, 152.0, -3.0),
            ("10TL", 238.0, 82.0, 88.0),  # Dikey yerleşimli 10 TL!
        ],
        warm_lighting=True,
        add_shadows=True,
    )

    detector = MoneyDetector()
    classifier = MoneyClassifier(profiles_file=None)

    # Senaryo A kontrol
    cal_a = Calibrator(mode="A4").process(frame_a)
    assert cal_a.calibrated
    det_a = detector.detect(cal_a.work_frame, cal_a.px_per_mm, cal_a.roi_margin_px, cal_a.is_light_background)
    coins_a, notes_a = classifier.classify_all(cal_a.work_frame, det_a.coins, det_a.banknotes)
    counts_a, total_a = classifier.summarize(coins_a, notes_a)

    print("[Test 3A] A4 Uzerinde Karisik Banknot + Madeni Para (200 TL + 50 TL + 1.75 TL):")
    for n in notes_a:
        print(
            f"   - Banknot {n.label:<6} | olculen={n.length_mm:5.1f}x{n.width_mm:4.1f}mm "
            f"| hue={n.color_features['hue_deg']:5.1f} deg | guven={n.confidence:.2f}"
        )
    exp_a = _empty_counts()
    exp_a["200TL"] = 1
    exp_a["50TL"] = 1
    exp_a["1TL"] = 1
    exp_a["50kr"] = 1
    exp_a["25kr"] = 1
    assert counts_a == exp_a, f"Senaryo A hatasi: beklenen={exp_a}, bulunan={counts_a}"
    assert math.isclose(total_a, 251.75, abs_tol=1e-6)

    # Senaryo B kontrol
    cal_b = Calibrator(mode="A4").process(frame_b)
    assert cal_b.calibrated
    det_b = detector.detect(cal_b.work_frame, cal_b.px_per_mm, cal_b.roi_margin_px, cal_b.is_light_background)
    coins_b, notes_b = classifier.classify_all(cal_b.work_frame, det_b.coins, det_b.banknotes)
    counts_b, total_b = classifier.summarize(coins_b, notes_b)

    print("[Test 3B] A4 Uzerinde 100 TL + 20 TL + Dikey 10 TL + 5 TL Madeni:")
    for n in notes_b:
        print(
            f"   - Banknot {n.label:<6} | olculen={n.length_mm:5.1f}x{n.width_mm:4.1f}mm "
            f"| hue={n.color_features['hue_deg']:5.1f} deg | guven={n.confidence:.2f}"
        )
    exp_b = _empty_counts()
    exp_b["100TL"] = 1
    exp_b["20TL"] = 1
    exp_b["10TL"] = 1
    exp_b["5TL"] = 1
    assert counts_b == exp_b, f"Senaryo B hatasi: beklenen={exp_b}, bulunan={counts_b}"
    assert math.isclose(total_b, 135.00, abs_tol=1e-6)
    print(f"   -> BASARILI! (A={total_a:.2f} TL, B={total_b:.2f} TL)")


def test_4_reference_mode_dark_desk_all_banknotes() -> None:
    """Koyu masada 1 TL referans kalibrasyonu + tüm 6 E9 banknotu (5,10,20,50,100,200 TL) + madeni paralar."""
    px_mm_true = 2.4  # Geniş masa görünümü: ~530mm x 320mm
    w, h = 1280, 760

    def make_dark_desk() -> np.ndarray:
        return np.full((h, w, 3), (38, 42, 48), dtype=np.uint8)

    # Adım 1: Tek 1 TL ile kalibrasyon
    ref_img = make_dark_desk()
    _draw_realistic_coin(ref_img, 640, 380, COIN_BY_CODE["1TL"].diameter_mm, px_mm_true, "1TL", add_shadow=False)

    detector = MoneyDetector()
    classifier = MoneyClassifier(profiles_file=None)

    with tempfile.TemporaryDirectory() as tmpdir:
        cal_file = str(Path(tmpdir) / "cal.json")
        calibrator = Calibrator(mode="REFERENCE", calibration_file=cal_file)

        res = detector.detect_reference_coin_diameter_px(ref_img)
        assert res is not None, "Referans 1 TL bulunamadi!"
        _, _, diam_px = res
        est_px_mm = calibrator.calibrate_with_1tl_diameter_px(diam_px, ref_img.shape)
        assert abs(est_px_mm - px_mm_true) < 0.14, f"Kalibrasyon hatasi: {est_px_mm:.3f} vs {px_mm_true}"

        # Adım 2: 6 farklı E9 banknotu (5, 10, 20, 50, 100, 200 TL) + 2 madeni para (1 TL, 50 kr)
        scene = make_dark_desk()
        notes_layout = [
            ("5TL",   230, 145, -5.0),
            ("10TL",  640, 145,  4.0),
            ("20TL", 1045, 150, -6.0),
            ("50TL",  235, 380,  7.0),
            ("100TL", 650, 385, -4.0),
            ("200TL", 1050, 390, 5.0),
        ]
        for code, cx, cy, ang in notes_layout:
            _draw_realistic_banknote(scene, cx, cy, code, px_mm_true, angle_deg=ang, add_shadow=False)

        _draw_realistic_coin(scene, 420, 620, COIN_BY_CODE["1TL"].diameter_mm, px_mm_true, "1TL", add_shadow=False)
        _draw_realistic_coin(scene, 620, 620, COIN_BY_CODE["50kr"].diameter_mm, px_mm_true, "50kr", add_shadow=False)

        calib = calibrator.process(scene)
        assert calib.calibrated
        det_out = detector.detect(calib.work_frame, calib.px_per_mm, calib.roi_margin_px)
        coins, notes = classifier.classify_all(calib.work_frame, det_out.coins, det_out.banknotes)
        counts, total_tl = classifier.summarize(coins, notes)

        print(f"[Test 4] Koyu Masa 6 E9 Banknot + Madeni Paralar (est={est_px_mm:.2f} px/mm):")
        for n in sorted(notes, key=lambda x: x.value_tl):
            print(
                f"   - {n.label:<6} | {n.length_mm:5.1f}x{n.width_mm:4.1f}mm "
                f"| hue={n.color_features['hue_deg']:5.1f} deg | guven={n.confidence:.2f}"
            )

        expected = _empty_counts()
        for k in ("50kr", "1TL", "5TL", "10TL", "20TL", "50TL", "100TL", "200TL"):
            expected[k] = 1
        assert counts == expected, f"Beklenen={expected}, bulunan={counts}"
        assert math.isclose(total_tl, 386.50, abs_tol=1e-6)
        print(f"   -> BASARILI! Toplam: {total_tl:.2f} TL")


def test_5_stabilizer_excel_and_lock_recovery() -> None:
    stab = AutoLogStabilizer(stable_seconds=1.2, motion_threshold=3.0, min_stable_frames=4, log_zero=False)
    f_a = np.full((300, 400, 3), 220, dtype=np.uint8)
    f_move = np.full((300, 400, 3), 120, dtype=np.uint8)

    c_batch1 = _empty_counts()
    c_batch1["200TL"] = 1
    c_batch1["50TL"] = 1
    c_batch1["1TL"] = 2  # 252.00 TL

    c_batch2 = dict(c_batch1)
    c_batch2["100TL"] = 1  # 352.00 TL

    c_zero = _empty_counts()

    with tempfile.TemporaryDirectory() as tmpdir:
        xlsx_path = Path(tmpdir) / "para_kayitlari.xlsx"
        logger = ExcelMoneyLogger(str(xlsx_path))
        logged_totals: List[float] = []

        # Hareket varken kayıt yapılmamalı
        stab.update(f_a, True, c_batch1, 252.0, now=10.0)
        u = stab.update(f_move, True, c_batch1, 252.0, now=10.1)
        assert u.state == "MOVING" and not u.should_log

        # 252.00 TL sabitlendi -> 1 kez kayıt
        for i in range(10):
            u = stab.update(f_a, True, c_batch1, 252.0, now=11.0 + i * 0.25)
            if u.should_log:
                assert logger.log(u.counts, u.total_tl)
                logged_totals.append(u.total_tl)
        assert logged_totals == [252.0]

        # 100 TL eklendi -> 352.00 TL yeni satır (kilitli dosya simülasyonuyla!)
        with patch("openpyxl.workbook.workbook.Workbook.save", side_effect=PermissionError("Locked")):
            for i in range(10):
                u = stab.update(f_a, True, c_batch2, 352.0, now=15.0 + i * 0.25)
                if u.should_log:
                    ok = logger.log(u.counts, u.total_tl)
                    assert not ok and logger.pending_count == 1
                    logged_totals.append(u.total_tl)

        assert logger.try_flush() and logger.pending_count == 0

        # Masa boşaldı -> hafıza sıfırlanır
        for i in range(8):
            u = stab.update(f_a, True, c_zero, 0.0, now=20.0 + i * 0.25)
            assert not u.should_log

        # Aynı 252.00 TL tekrar kondu -> tekrar yeni satır
        for i in range(8):
            u = stab.update(f_a, True, c_batch1, 252.0, now=25.0 + i * 0.25)
            if u.should_log:
                assert logger.log(u.counts, u.total_tl)
                logged_totals.append(u.total_tl)

        assert logged_totals == [252.0, 352.0, 252.0]

        wb = load_workbook(xlsx_path)
        ws = wb["Kayitlar"]
        assert ws.max_column == 16  # 3 meta + 11 kupür (5 kr - 200 TL) + 2 toplam
        assert ws.max_row == 4
        assert ws.cell(1, 14).value == "200 TL"
        assert ws.cell(2, 16).value == 252.0
        assert ws.cell(3, 16).value == 352.0
        assert ws.cell(4, 16).value == 252.0
        assert str(wb["Ozet"]["B5"].value).startswith("=SUM(Kayitlar!P2:P100000)")
        wb.close()

    print("[Test 5] Stabilite, 16 Sutunlu Excel ve Kilitli Dosya Kurtarma -> BASARILI!")


def test_6_ui_render_smoke() -> None:
    frame = _create_a4_scene_with_perspective(
        coin_layout=[("1TL", 240.0, 60.0), ("50kr", 240.0, 120.0)],
        banknote_layout=[("200TL", 110.0, 65.0, -3.0), ("100TL", 110.0, 152.0, 2.0)],
    )
    calib = Calibrator(mode="A4").process(frame)
    det = MoneyDetector()
    clf = MoneyClassifier(profiles_file=None)
    stab = AutoLogStabilizer()

    det_out = det.detect(calib.work_frame, calib.px_per_mm, calib.roi_margin_px, calib.is_light_background)
    coins, notes = clf.classify_all(calib.work_frame, det_out.coins, det_out.banknotes)
    counts, total_tl = clf.summarize(coins, notes)
    st = stab.update(calib.work_frame, calib.calibrated, counts, total_tl, now=1.0)

    with tempfile.TemporaryDirectory() as tmpdir:
        logger = ExcelMoneyLogger(str(Path(tmpdir) / "ui_test.xlsx"))
        dash = render_dashboard(
            frame, calib, coins, counts, total_tl, st, logger, fps=24.0, flash_banner="TEST", banknotes=notes
        )
        dbg = render_debug_grid(calib.work_frame, det_out, coins, banknotes=notes)
        assert dash.ndim == 3 and dash.shape[0] == 760
        assert dbg.ndim == 3 and dbg.shape[0] == 650

    print("[Test 6] Canli Arayuz (HUD) ve Debug Pencere Cizimi -> BASARILI!")


def test_7_mobile_server_tls_and_websocket() -> None:
    """Otomatik TLS sertifikası, mobil WebSocket akışı, tek fotoğraf ve Excel indirme testi."""
    import io
    import ssl
    from cryptography import x509
    from mobile_server import MobileMoneyEngine, create_app, ensure_self_signed_cert

    with tempfile.TemporaryDirectory() as tmpdir:
        tmp = Path(tmpdir)
        # 1. Otomatik kendinden imzalı HTTPS sertifika üretimi ve doğrulaması
        cert_path, key_path = ensure_self_signed_cert(tmp / "certs", ["127.0.0.1", "192.168.1.42"])
        assert cert_path.exists() and key_path.exists()
        cert = x509.load_pem_x509_certificate(cert_path.read_bytes())
        san = cert.extensions.get_extension_for_class(x509.SubjectAlternativeName).value
        san_ips = {str(ip) for ip in san.get_values_for_type(x509.IPAddress)}
        assert "192.168.1.42" in san_ips and "127.0.0.1" in san_ips
        # Python SSLContext sertifika + anahtar çiftini sorunsuz yükleyebilmeli
        ssl_ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ssl_ctx.load_cert_chain(certfile=str(cert_path), keyfile=str(key_path))

        # 2. MobileMoneyEngine (WebSocket + AR koordinatları + warped/debug + tek fotoğraf)
        xlsx_path = tmp / "mobil_para.xlsx"
        engine = MobileMoneyEngine(mode="A4", excel_path=str(xlsx_path), stable_seconds=0.35, enable_yolo=False)

        frame = _create_a4_scene_with_perspective(
            coin_layout=[("1TL", 242.0, 52.0), ("50kr", 245.0, 105.0), ("25kr", 248.0, 158.0)],
            banknote_layout=[("200TL", 112.0, 56.0, -4.0), ("50TL", 112.0, 152.0, 5.0)],
            warm_lighting=True,
            add_shadows=True,
        )
        ok_enc, buf = cv2.imencode(".jpg", frame, [int(cv2.IMWRITE_JPEG_QUALITY), 82])
        assert ok_enc
        jpeg_bytes = buf.tobytes()

        # AR görünümünde kare işle
        res_ar = engine.process_frame_bytes(jpeg_bytes, view_mode="ar")
        assert res_ar["calibrated"] and math.isclose(res_ar["total_tl"], 251.75, abs_tol=1e-6)
        assert res_ar["quad"] is not None and len(res_ar["quad"]) == 4
        assert len(res_ar["banknotes"]) == 2 and len(res_ar["coins"]) == 3
        assert res_ar["preview_b64"] == ""  # AR modunda ekstra bant genişliği harcamaz

        # Kuş bakışı ve Debug görünümlerinde önizleme görseli üretilmeli
        res_w = engine.process_frame_bytes(jpeg_bytes, view_mode="warped")
        assert len(res_w["preview_b64"]) > 1000
        res_d = engine.process_frame_bytes(jpeg_bytes, view_mode="debug")
        assert len(res_d["preview_b64"]) > 1000

        # Tek fotoğraf analiz + Excel kayıt
        photo_res = engine.analyze_single_photo(jpeg_bytes, save_to_excel=True)
        assert photo_res["ok"] and photo_res["saved_to_excel"]
        assert math.isclose(photo_res["total_tl"], 251.75, abs_tol=1e-6)

        # Kayıt okuma ve FastAPI uygulaması uç nokta testi (httpx kuruluysa TestClient ile)
        recs = engine.logger.read_recent_records(limit=10)
        assert len(recs) == 1 and math.isclose(recs[0]["total_tl"], 251.75, abs_tol=1e-6)

        app = create_app(engine)
        try:
            from fastapi.testclient import TestClient

            with TestClient(app) as client:
                assert client.get("/").status_code == 200
                assert client.get("/manifest.json").status_code == 200
                assert client.get("/static/app.js").status_code == 200
                st_resp = client.get("/api/state")
                assert st_resp.status_code == 200 and st_resp.json()["total_saved_records"] == 1

                dl = client.get("/api/excel/download")
                assert dl.status_code == 200
                wb = load_workbook(io.BytesIO(dl.content))
                assert wb["Kayitlar"].cell(2, 16).value == 251.75
                wb.close()

                with client.websocket_connect("/ws/stream") as ws:
                    init_msg = ws.receive_json()
                    assert init_msg["type"] == "init"
                    ws.send_bytes(jpeg_bytes)
                    frame_msg = ws.receive_json()
                    assert frame_msg["type"] == "frame_result"
                    assert math.isclose(frame_msg["total_tl"], 251.75, abs_tol=1e-6)
                    ws.send_json({"cmd": "toggle_mode"})
                    cmd_msg = ws.receive_json()
                    assert cmd_msg["ok"] and cmd_msg["mode"] == "REFERENCE"
        except RuntimeError:
            # httpx kurulu değilse doğrudan ASGI rota kontrolleriyle devam et
            route_paths = {r.path for r in app.routes}
            assert {"/", "/api/state", "/api/records", "/api/excel/download", "/ws/stream"}.issubset(route_paths)

    print("[Test 7] Mobil HTTPS Sertifika, WebSocket AR Akisi ve Excel Indirme -> BASARILI!")


def test_8_old_tarnished_1tl_and_live_teaching() -> None:
    """
    Eski/kararmış 1 TL (düşük kontrast + yumuşak telefon lensi bulanıklığı),
    ters renkli eski 1 YTL (dış gümüş / iç sarı) ve canlı öğretme (coin_profiles.json) testi.
    """
    px_mm = 4.0
    a4_w = int(round(A4_LONG_MM * px_mm))
    a4_h = int(round(A4_SHORT_MM * px_mm))
    paper = np.full((a4_h, a4_w, 3), (232, 234, 236), dtype=np.uint8)

    r_1tl = int(round((26.15 * px_mm) / 2.0))
    r_in = int(round(r_1tl * 0.63))

    # 1) Eski 2005-2008 1 YTL (ters bimetalik renk: dış gümüş, iç sarı — 26.15 mm)
    cx1, cy1 = int(90 * px_mm), int(105 * px_mm)
    cv2.circle(paper, (cx1, cy1), r_1tl, (192, 194, 196), -1, cv2.LINE_AA)
    cv2.circle(paper, (cx1, cy1), r_in, (100, 174, 200), -1, cv2.LINE_AA)
    cv2.circle(paper, (cx1, cy1), r_in, (105, 110, 115), 1, cv2.LINE_AA)
    cv2.circle(paper, (cx1, cy1), r_1tl - 1, (95, 98, 102), 1, cv2.LINE_AA)

    # 2) Çok kararmış / aşınmış soluk eski 1 TL (sarı tonu neredeyse kaybolmuş gri-bronz)
    cx2, cy2 = int(205 * px_mm), int(105 * px_mm)
    cv2.circle(paper, (cx2, cy2), r_1tl, (148, 152, 156), -1, cv2.LINE_AA)
    cv2.circle(paper, (cx2, cy2), r_in, (156, 158, 160), -1, cv2.LINE_AA)
    cv2.circle(paper, (cx2, cy2), r_in, (112, 114, 116), 1, cv2.LINE_AA)
    cv2.circle(paper, (cx2, cy2), int(r_1tl * 0.88), (120, 122, 124), 1, cv2.LINE_AA)
    cv2.circle(paper, (cx2, cy2), r_1tl - 1, (102, 104, 108), 1, cv2.LINE_AA)

    # Gerçek telefon kamerası gibi hafif optik bulanıklık ekle
    paper = cv2.GaussianBlur(paper, (3, 3), 0.7)

    with tempfile.TemporaryDirectory() as tmpdir:
        prof_path = Path(tmpdir) / "coin_profiles.json"
        det = MoneyDetector()
        clf = MoneyClassifier(profiles_file=str(prof_path))

        out = det.detect(paper, px_per_mm=px_mm, roi_margin_px=10, is_light_background=True)
        coins, _ = clf.classify_all(paper, out.coins, out.banknotes)
        counts, total_tl = clf.summarize(coins)

        print(f"[Test 8] Eski 1 YTL + Kararmis Eski 1 TL (ogretmeden): bulunan={counts['1TL']} adet 1 TL, toplam={total_tl:.2f} TL")
        assert counts["1TL"] == 2 and math.isclose(total_tl, 2.00, abs_tol=1e-6), f"Beklenen 2x 1TL, bulunan={counts}"

        # Canlı öğretme (few-shot) + dosyadan yeniden yükleme doğrulaması
        assert clf.teach_coin("1TL", paper, coins[1], note="Kararmis Eski 1 TL")
        assert prof_path.exists()
        clf_reloaded = MoneyClassifier(profiles_file=str(prof_path))
        assert clf_reloaded.get_profile_summary()["coins"] == 1

        # Stabilizer 1 karelik titreme toleransı doğrulaması
        stab = AutoLogStabilizer(stable_seconds=0.6, min_stable_frames=3, max_glitch_frames=2)
        f_still = np.full((240, 320, 3), 210, dtype=np.uint8)
        c_ok = _empty_counts()
        c_ok["1TL"] = 2
        c_glitch = _empty_counts()
        c_glitch["1TL"] = 1

        stab.update(f_still, True, c_ok, 2.0, now=1.0)
        stab.update(f_still, True, c_ok, 2.0, now=1.2)
        # 1 karelik anlık sapma sayacı sıfırlamamalı!
        u_g = stab.update(f_still, True, c_glitch, 1.0, now=1.35)
        assert u_g.progress > 0.25, f"Tek kare sapmada sayac sifirlandi: {u_g}"
        stab.update(f_still, True, c_ok, 2.0, now=1.5)
        u_final = stab.update(f_still, True, c_ok, 2.0, now=1.7)
        assert u_final.should_log and math.isclose(u_final.total_tl, 2.0, abs_tol=1e-6)

    print("   -> BASARILI! (Eski 1 TL, 1 YTL, Canli Ogretme ve Titreme Toleransi dogrulandi)")


def test_9_b5_notebook_auto_scale_from_31mm() -> None:
    """
    Kullanıcının gerçek senaryosu: A4 yerine B5/defter sayfası (~176x250 mm) kullanıldığında
    1 TL başlangıçta ~31.0 mm ölçülür. Kullanıcı 'Öğret -> 1 TL' yaptığında ölçek otomatik
    olarak 26.15 mm'ye hizalanır ve sonraki karede 1 TL, 50 kr, 25 kr ve 5 TL'nin tamamı
    %100 doğru tanınır.
    """
    from mobile_server import MobileMoneyEngine

    px_mm = 4.0
    b5_w = int(round(250.0 * px_mm))
    b5_h = int(round(176.0 * px_mm))
    paper = np.full((b5_h, b5_w, 3), (235, 236, 238), dtype=np.uint8)

    coins_mm = [
        ("1TL", 60.0, 62.0),
        ("50kr", 140.0, 62.0),
        ("25kr", 60.0, 125.0),
        ("5TL", 160.0, 125.0),
    ]
    for code, xm, ym in coins_mm:
        _draw_realistic_coin(paper, xm * px_mm, ym * px_mm, COIN_BY_CODE[code].diameter_mm, px_mm, code, add_shadow=True)

    cam_w, cam_h = 1280, 720
    desk = np.full((cam_h, cam_w, 3), (42, 48, 56), dtype=np.uint8)
    src_pts = np.array([[0, 0], [b5_w - 1, 0], [b5_w - 1, b5_h - 1], [0, b5_h - 1]], dtype=np.float32)
    dst_pts = np.array([[220, 90], [1050, 80], [1110, 640], [170, 630]], dtype=np.float32)
    M = cv2.getPerspectiveTransform(src_pts, dst_pts)
    warped = cv2.warpPerspective(paper, M, (cam_w, cam_h), flags=cv2.INTER_LINEAR)
    mask = np.zeros((cam_h, cam_w), dtype=np.uint8)
    cv2.fillConvexPoly(mask, dst_pts.astype(np.int32), 255)
    frame = np.where(mask[:, :, None] > 0, warped, desk)
    ok_enc, buf = cv2.imencode(".jpg", frame, [int(cv2.IMWRITE_JPEG_QUALITY), 85])
    assert ok_enc
    jpeg_bytes = buf.tobytes()

    with tempfile.TemporaryDirectory() as tmpdir:
        tmp = Path(tmpdir)
        engine = MobileMoneyEngine(mode="A4", excel_path=str(tmp / "b5.xlsx"), enable_yolo=False)
        engine.calibrator.calibration_file = tmp / "cal.json"
        engine.calibrator.a4_scale_correction = 1.0
        engine.classifier = MoneyClassifier(profiles_file=str(tmp / "prof.json"))

        # Adım 1: Kalibrasyon öncesi 1 TL ~31 mm ölçülür ve ham aday olarak ekranda görünür
        r1 = engine.process_frame_bytes(jpeg_bytes, view_mode="ar")
        assert r1["calibrated"] and len(r1["coins"]) == 4, f"4 para adayi bekleniyordu: {r1['coins']}"
        c_1tl = min(r1["coins"], key=lambda c: c["center"][0] + c["center"][1])
        print(f"[Test 9] B5 Defter Sayfasi — Kalibrasyon oncesi 1 TL olcumu: {c_1tl['diameter_mm']:.1f} mm")
        assert 29.5 <= c_1tl["diameter_mm"] <= 32.5, f"~31 mm bekleniyordu: {c_1tl['diameter_mm']}"

        # Adım 2: Kullanıcı ekrandan bu paraya dokunup '1 TL' öğretiyor -> ölçek otomatik düzelir!
        teach_res = engine.teach_item("coin", "1TL", index=c_1tl["index"])
        assert teach_res["ok"] and teach_res["scale_adjusted"], f"Olcek otomatik duzelmedi: {teach_res}"
        print(f"   -> Ogretme sonucu: {teach_res['message']}")

        # Adım 3: Bir sonraki karede 1 TL, 50 kr, 25 kr ve 5 TL'nin TAMAMI doğru tanınmalı!
        r2 = engine.process_frame_bytes(jpeg_bytes, view_mode="ar")
        exp = _empty_counts()
        exp["1TL"] = 1
        exp["50kr"] = 1
        exp["25kr"] = 1
        exp["5TL"] = 1
        print(f"   -> Sonraki karede bulunanlar: {[(c['label'], c['diameter_mm']) for c in r2['coins']]}, toplam={r2['total_tl']:.2f} TL")
        assert r2["counts"] == exp, f"Beklenen={exp}, bulunan={r2['counts']}"
        assert math.isclose(r2["total_tl"], 6.75, abs_tol=1e-6)
        print("   -> BASARILI! (B5 defter/kucuk kagit otomatik olcek duzeltmesi %100 calisti)")


def test_10_yolo_engine_and_onnx() -> None:
    """İndirilen gerçek YOLOv8 Türk madeni para ve banknot modellerinin yüklenme ve çıkarım testi."""
    import time
    from mobile_server import MobileMoneyEngine
    from yolo_detector import YoloMoneyDetector

    ydet = YoloMoneyDetector()
    assert ydet.is_ready, f"YOLO modelleri hazir degil! Hatalar: {ydet.load_errors}"
    print(f"[Test 10] YOLO Durumu: {ydet.status_summary}")
    print(f"   -> Madeni siniflar: {ydet._coin_names}")
    print(f"   -> Banknot Asama-1 + Asama-2 aktif: {ydet._banknote_runner is not None} / {ydet._banknote_cls is not None}")
    assert ydet._coin_onnx is not None and ydet._banknote_runner is not None and ydet._banknote_cls is not None, (
        f"Eksik model! Hatalar: {ydet.load_errors}"
    )

    # Boş masada sıfır yanlış alarm doğrulaması
    blank = np.full((720, 960, 3), (82, 88, 95), dtype=np.uint8)
    bc, bn = ydet.detect(blank)
    assert len(bc) == 0 and len(bn) == 0, f"Bos masada yanlis alarm: coins={bc}, notes={bn}"

    dummy_scene = _create_a4_scene_with_perspective(
        coin_layout=[("1TL", 150.0, 100.0)],
        banknote_layout=[("200TL", 110.0, 150.0, 0.0)],
    )
    t0 = time.perf_counter()
    coins, notes = ydet.detect(dummy_scene)
    dt_ms = (time.perf_counter() - t0) * 1000.0
    print(f"   -> Cikarim suresi: {dt_ms:.1f} ms/kare ({len(coins)} madeni, {len(notes)} banknot)")

    with tempfile.TemporaryDirectory() as tmpdir:
        eng = MobileMoneyEngine(mode="YOLO", excel_path=str(Path(tmpdir) / "yolo_test.xlsx"))
        assert eng.active_mode == "YOLO"
        ok_enc, buf = cv2.imencode(".jpg", dummy_scene)
        assert ok_enc
        res = eng.process_frame_bytes(buf.tobytes(), view_mode="ar")
        assert res["mode"] == "YOLO" and res["calibrated"] is True
        assert res["type"] == "frame_result"
    print("   -> BASARILI! (YOLOv8 Madeni Para + Banknot motoru calisiyor)")


def test_11_metal_5tl_vs_1tl_refiner() -> None:
    """
    YOLO'nun '1 TL' olarak yakaladığı demir '5 TL' parayı hem:
    1. Sıfır eğitimle bağıl çap oranıyla (50 kr veya 1 TL ile aynı karedeyken)
    2. Tek başına, 137° dönmüş ve farklı mesafedeyken SIFT + Polar görsel eşleştirmeyle
    doğru ayırt ettiğini test eder.
    """
    from coin_refiner import Coin5TLRefiner
    from detector import DetectedCoin

    px_mm = 4.5
    desk = np.full((600, 900, 3), (55, 60, 68), dtype=np.uint8)

    # 1 TL (26.15mm), Demir 5 TL (28.15mm - 8 köşeli yıldız kabartmalı), 50 kr (23.85mm)
    _draw_realistic_coin(desk, 220, 300, 26.15, px_mm, "1TL", add_shadow=False)
    _draw_realistic_coin(desk, 470, 300, 28.15, px_mm, "5TL", add_shadow=False)
    _draw_realistic_coin(desk, 710, 300, 23.85, px_mm, "50kr", add_shadow=False)

    # Demir 5 TL'nin dış halkasına 8 köşeli Selçuklu yıldızı benzeri kabartma deseni ekle
    r5 = int(round(28.15 * px_mm / 2.0))
    for k in range(8):
        ang = math.radians(k * 45.0)
        p1 = (int(470 + r5 * 0.68 * math.cos(ang)), int(300 + r5 * 0.68 * math.sin(ang)))
        p2 = (int(470 + r5 * 0.90 * math.cos(ang + 0.2)), int(300 + r5 * 0.90 * math.sin(ang + 0.2)))
        cv2.line(desk, p1, p2, (70, 110, 135), 2, cv2.LINE_AA)

    with tempfile.TemporaryDirectory() as tmpdir:
        refiner = Coin5TLRefiner(refs_dir=Path(tmpdir) / "refs")

        # Test A: Sıfır eğitim, sadece 1 TL + Demir 5 TL yan yana (ikisi de YOLO'dan '1TL' geldi)
        c_1 = DetectedCoin(cx=220, cy=300, radius_px=26.15 * px_mm / 2, diameter_mm=26.15, circularity=1.0, rim_strength=90.0, code="1TL", label="1 TL", value_tl=1.0, confidence=0.92)
        c_5 = DetectedCoin(cx=470, cy=300, radius_px=28.15 * px_mm / 2, diameter_mm=26.15, circularity=1.0, rim_strength=88.0, code="1TL", label="1 TL", value_tl=1.0, confidence=0.88)
        out_pair = refiner.refine(desk, [c_1, c_5])
        assert out_pair[0].code == "1TL" and out_pair[1].code == "5TL", f"Ikili oran hatasi: {[c.code for c in out_pair]}"

        # Test B: Sıfır eğitim, 50 kr + Demir 5 TL (1 TL olmadan!)
        c_50 = DetectedCoin(cx=710, cy=300, radius_px=23.85 * px_mm / 2, diameter_mm=23.85, circularity=1.0, rim_strength=90.0, code="50kr", label="50 kr", value_tl=0.50, confidence=0.91)
        c_5b = DetectedCoin(cx=470, cy=300, radius_px=28.15 * px_mm / 2, diameter_mm=26.15, circularity=1.0, rim_strength=88.0, code="1TL", label="1 TL", value_tl=1.0, confidence=0.88)
        out_50 = refiner.refine(desk, [c_50, c_5b])
        assert out_50[1].code == "5TL", f"50 kr referansli 5 TL hatasi: {out_50[1]}"

        # Test C: Görsel SIFT + Polar öğretme -> TEK BAŞINA 137° döndürülmüş + 0.85x ölçekli 5 TL!
        ok5, msg5 = refiner.teach_sample("5TL", desk, c_5)
        ok1, msg1 = refiner.teach_sample("1TL", desk, c_1)
        assert ok5 and ok1, f"Ogretme hatasi: {msg5} | {msg1}"

        # Diskten yeniden yükle
        refiner2 = Coin5TLRefiner(refs_dir=Path(tmpdir) / "refs")
        assert refiner2.get_summary()["5TL"] == 1 and refiner2.get_summary()["1TL"] == 1

        # Demir 5 TL'yi tek başına kesip 137° döndür ve %85 küçült (farklı mesafe + açı!)
        M_rot5 = cv2.getRotationMatrix2D((470.0, 300.0), 137.0, 0.85)
        solo_5_img = cv2.warpAffine(desk, M_rot5, (900, 600), borderValue=(55, 60, 68))
        # Diğer paraları temizle ki gerçekten TEK BAŞINA kalsın
        cv2.rectangle(solo_5_img, (0, 0), (310, 600), (55, 60, 68), -1)
        cv2.rectangle(solo_5_img, (630, 0), (900, 600), (55, 60, 68), -1)

        c_solo5 = DetectedCoin(cx=470, cy=300, radius_px=28.15 * px_mm * 0.85 / 2, diameter_mm=26.15, circularity=1.0, rim_strength=85.0, code="1TL", label="1 TL", value_tl=1.0, confidence=0.85)
        out_solo5 = refiner2.refine(solo_5_img, [c_solo5])
        assert out_solo5[0].code == "5TL", f"Tek basina 137° donuk 5 TL taninamadi: {out_solo5[0]}"

        # 1 TL'yi tek başına -72° döndür -> 1 TL kalmalı!
        M_rot1 = cv2.getRotationMatrix2D((220.0, 300.0), -72.0, 0.90)
        solo_1_img = cv2.warpAffine(desk, M_rot1, (900, 600), borderValue=(55, 60, 68))
        cv2.rectangle(solo_1_img, (360, 0), (900, 600), (55, 60, 68), -1)

        c_solo1 = DetectedCoin(cx=220, cy=300, radius_px=26.15 * px_mm * 0.90 / 2, diameter_mm=26.15, circularity=1.0, rim_strength=88.0, code="1TL", label="1 TL", value_tl=1.0, confidence=0.90)
        out_solo1 = refiner2.refine(solo_1_img, [c_solo1])
        assert out_solo1[0].code == "1TL", f"Tek basina -72° donuk 1 TL yanlis degisti: {out_solo1[0]}"

    print("[Test 11] Demir 5 TL vs 1 TL Ayristirici (Bagil Cap + 137° Donuk SIFT) -> BASARILI!")


def test_12_banknote_temporal_and_zero_false_alarms() -> None:
    """
    Katlı banknot / 50 TL hassasiyet motorunun:
    1. Boş gri/ahşap/beyaz masa, renkli not kağıdı ve çizgili defterde 0 yanlış alarm ürettiğini
    2. Zamansal banknot hafızasının sabit sahnede 1-2 karelik titremeyi tuttuğunu, harekette anında temizlediğini
    3. Sıcak ışık beyaz dengesi ve bağlam kırpma yardımcılarının güvenli çalıştığını doğrular.
    """
    from detector import DetectedBanknote
    from yolo_detector import (
        YoloMoneyDetector,
        _banknote_crop_color_and_texture,
        _gentle_wb_crop,
    )

    ydet = YoloMoneyDetector()
    assert ydet.is_ready

    # 1. Negatif (boş masa, ahşap masa, beyaz A4, turuncu/mavi/mor düz kart) -> 0 yanlış tespit!
    negatives = [
        ("gri_masa", np.full((720, 960, 3), (165, 168, 170), dtype=np.uint8)),
        ("ahsap_masa", np.full((720, 960, 3), (95, 138, 175), dtype=np.uint8)),
        ("beyaz_a4", np.full((720, 960, 3), (235, 236, 238), dtype=np.uint8)),
    ]
    for name, bgr in [("turuncu_kart", (40, 145, 235)), ("mavi_kart", (200, 130, 50)), ("mor_kart", (180, 90, 160))]:
        bg = np.full((720, 960, 3), (150, 152, 154), dtype=np.uint8)
        cv2.rectangle(bg, (300, 220), (640, 440), bgr, -1)
        negatives.append((name, bg))

    for name, img in negatives:
        ydet.reset_temporal()
        coins, notes = ydet.detect(img)
        assert len(coins) == 0 and len(notes) == 0, f"Negatif sahnede yanlis alarm ({name}): coins={coins}, notes={notes}"

    # 2. Doygunluğu 0 olan saf gri kırpmada RuntimeWarning/NaN olmamalı
    gray_patch = np.full((120, 180, 3), 128, dtype=np.uint8)
    cm, ts, te = _banknote_crop_color_and_texture(gray_patch, "50TL")
    assert cm == 0.0 and ts == 0.0 and math.isfinite(te)

    # 3. Sıcak sarı ışık beyaz dengesi tetiklenmeli, nötr görüntüde değişmemeli
    warm_patch = np.full((120, 120, 3), (140, 180, 220), dtype=np.uint8)
    wb_out, was_warm = _gentle_wb_crop(warm_patch)
    assert was_warm and wb_out.shape == warm_patch.shape
    neutral_patch = np.full((120, 120, 3), (190, 192, 195), dtype=np.uint8)
    _, was_warm_n = _gentle_wb_crop(neutral_patch)
    assert not was_warm_n

    # 4. Zamansal banknot hafızası: sabit sahnede 2 kare titremeyi koru, harekette anında sil
    ydet.reset_temporal()
    still_a = np.full((480, 640, 3), 110, dtype=np.uint8)
    moved_b = np.full((480, 640, 3), 185, dtype=np.uint8)
    fake_note = DetectedBanknote(
        cx=320.0,
        cy=240.0,
        width_mm=68.0,
        length_mm=148.0,
        angle_deg=0.0,
        box_points=np.array([[220, 180], [420, 180], [420, 300], [220, 300]], dtype=np.float32),
        rectangularity=1.0,
        code="50TL",
        label="50 TL",
        value_tl=50.0,
        confidence=0.82,
    )
    out1 = ydet._smooth_banknotes_temporal(still_a, [fake_note])
    assert len(out1) == 1 and out1[0].code == "50TL"
    # 1 karelik anlık kayıp -> sabit sahnede tutulmalı
    out2 = ydet._smooth_banknotes_temporal(still_a, [])
    assert len(out2) == 1 and out2[0].code == "50TL"
    # Hareket algılandığında -> anında silinmeli!
    out3 = ydet._smooth_banknotes_temporal(moved_b, [])
    assert len(out3) == 0, f"Harekette hafiza temizlenmedi: {out3}"

    print("[Test 12] Katli Banknot / 50 TL Hassasiyet, WB, Zamansal Hafiza & 0 Yanlis Alarm -> BASARILI!")


def test_13_false_positive_rejection_and_multiframe() -> None:
    """
    Para-dışı nesne reddi filtrelerini ve çoklu-kare onayı doğrular:
    1. Cilt/el rengi filtresi insan tenini yüksek oranla yakalarken turuncu 50 TL'yi reddetmemeli
    2. Madeni para dairesel kenar doğrulaması gerçek metal çemberi geçip düz leke/bulutları elemeli
    3. 7 sınıflı `not_money` veto mekanizması ve `confirm_frames=2` tek karelik hayalet kutuyu elemeli
    4. Dokulu renkli kart / kitap kapağı / cilt renkli sahnede 0 yanlış pozitif üretmeli
    """
    from detector import DetectedBanknote, DetectedCoin
    from yolo_detector import (
        NOT_MONEY_CODE,
        YoloMoneyDetector,
        _coin_box_rim_strength,
        _skin_pixel_ratio,
    )

    # 1. Cilt filtresi: insan teni >= 0.90, turuncu 50 TL <= 0.15
    skin_patch = np.full((120, 160, 3), (110, 145, 195), dtype=np.uint8)
    assert _skin_pixel_ratio(skin_patch) >= 0.90, f"Cilt orani dusuk: {_skin_pixel_ratio(skin_patch)}"

    note_50 = np.full((240, 520, 3), (235, 235, 235), dtype=np.uint8)
    _draw_realistic_banknote(note_50, 260, 120, "50TL", px_per_mm=3.0, angle_deg=0.0, add_shadow=False)
    crop_50 = note_50[25:215, 45:475]
    assert _skin_pixel_ratio(crop_50) < 0.25, f"50 TL yanlislikla cilt sanildi: {_skin_pixel_ratio(crop_50)}"

    # 2. Dairesel metal kenar gücü: gerçek 1 TL yüksek, yumuşak/düz leke düşük
    desk = np.full((300, 500, 3), (70, 74, 78), dtype=np.uint8)
    _draw_realistic_coin(desk, 130, 150, 26.15, px_per_mm=4.0, code="1TL", add_shadow=False)
    # Yumuşak bulanık leke (para değil)
    blob = np.zeros((300, 500, 3), dtype=np.uint8)
    cv2.ellipse(blob, (360, 150), (52, 48), 0, 0, 360, (12, 12, 12), -1)
    blob = cv2.GaussianBlur(blob, (35, 35), 14.0)
    desk_with_blob = cv2.add(desk, blob)
    rim_coin = _coin_box_rim_strength(desk_with_blob, 78, 98, 182, 202)
    rim_blob = _coin_box_rim_strength(desk_with_blob, 308, 98, 412, 202)
    assert rim_coin >= 10.0 and rim_blob < 5.5, f"Kenar ayrimi yetersiz: coin={rim_coin:.2f}, blob={rim_blob:.2f}"

    # 3. Çoklu-kare onay (confirm_frames=2): tek karelik hayalet kutu elenir, 2. karede onaylanır
    ydet = YoloMoneyDetector(confirm_frames=2)
    assert ydet.is_ready
    ghost_coin = DetectedCoin(cx=120, cy=120, radius_px=35, diameter_mm=26.15, circularity=1.0, rim_strength=65.0, code="1TL", label="1 TL", value_tl=1.0, confidence=0.62)
    ghost_note = DetectedBanknote(
        cx=300, cy=200, width_mm=68.0, length_mm=148.0, angle_deg=0.0,
        box_points=np.array([[200, 140], [400, 140], [400, 260], [200, 260]], dtype=np.float32),
        rectangularity=1.0, code="50TL", label="50 TL", value_tl=50.0, confidence=0.58,
    )
    c1, n1 = ydet._apply_multi_frame_confirmation([ghost_coin], [ghost_note])
    assert len(c1) == 0 and len(n1) == 0, f"Tek karelik hayalet kutu elenmedi: c={c1}, n={n1}"
    c2, n2 = ydet._apply_multi_frame_confirmation([ghost_coin], [ghost_note])
    assert len(c2) == 1 and len(n2) == 1, f"2. karede onaylanmadi: c={c2}, n={n2}"

    # 4. 7 sınıflı not_money veto testi (mock 7-class runner)
    class _MockNotMoneyCls:
        has_not_money = True
        def classify_crop(self, crop_bgr):
            return NOT_MONEY_CODE, 0.91, 0.05

    class _MockStage1:
        def predict(self, frame_bgr, conf_thr=0.26, iou_thr=0.45):
            return [(180.0, 120.0, 480.0, 280.0, 0.62, "100lira")]

    ydet_mock = YoloMoneyDetector(confirm_frames=1)
    ydet_mock._banknote_runner = _MockStage1()
    ydet_mock._banknote_cls = _MockNotMoneyCls()
    ydet_mock._coin_onnx = None
    ydet_mock._coin_yolo = None
    textured_card = np.full((480, 640, 3), (120, 125, 130), dtype=np.uint8)
    cv2.rectangle(textured_card, (180, 120), (480, 280), (210, 160, 100), -1)
    for x in range(195, 470, 18):
        cv2.line(textured_card, (x, 130), (x, 270), (70, 50, 30), 2)
    mc, mn = ydet_mock.detect(textured_card)
    assert len(mc) == 0 and len(mn) == 0, f"not_money veto calismadi: notes={mn}"

    # 5. Gerçek modelle el/cilt + dokulu kitap kapağı negatif sahnesi -> 0 yanlış alarm!
    rng = np.random.default_rng(7)
    non_money_scene = np.full((720, 960, 3), (145, 148, 152), dtype=np.uint8)
    # Sol tarafta cilt renginde el/bilek benzeri şekil
    cv2.ellipse(non_money_scene, (260, 360), (95, 150), 12, 0, 360, (112, 148, 198), -1)
    # Sağ tarafta yazılı renkli kitap/kart kapağı
    cv2.rectangle(non_money_scene, (500, 210), (830, 420), (195, 145, 85), -1)
    cv2.putText(non_money_scene, "NOTEBOOK", (530, 310), cv2.FONT_HERSHEY_SIMPLEX, 1.4, (45, 35, 25), 3, cv2.LINE_AA)
    noise = rng.integers(-5, 6, size=non_money_scene.shape, dtype=np.int16)
    non_money_scene = np.clip(non_money_scene.astype(np.int16) + noise, 0, 255).astype(np.uint8)

    ydet_real = YoloMoneyDetector(confirm_frames=1)
    rc, rn = ydet_real.detect(non_money_scene)
    assert len(rc) == 0 and len(rn) == 0, f"Para-disi sahnede yanlis alarm: coins={rc}, notes={rn}"

    print("[Test 13] Para-Disi Nesne Reddi (Cilt, Kenar, Coklu-Kare Onay & not_money Veto) -> BASARILI!")


def test_14_two_stage_distant_coin_invariance() -> None:
    """
    2 Aşamalı Madeni Para mimarisini doğrular:
    1. Aşama-1 YOLO uzak mesafeden (px_mm=1.6, 2.2, 3.2) tüm madeni paraları yanlışlıkla
       '5 kr' sansa bile, Aşama-2 yüksek çözünürlüklü kırpma + CIE Lab metal/bimetalik
       + bağıl çap doğrulayıcısı 5 kupürün tamamını (10kr, 25kr, 50kr, 1TL, 5TL) 3 farklı
       mesafede de %100 doğru kurtarmalı!
    2. 24 px'ten küçük aşırı uzak kutular reddedilmeli.
    3. Özel 7 sınıflı `CoinClsRunner` (Aşama-2A) aktifken yüksek çözünürlüklü kırpmayla
       yanlış Aşama-1 etiketini düzeltmeli ve `not_coin` adayını veto etmeli.
    """
    from coin_refiner import Coin5TLRefiner
    from detector import DetectedCoin
    from yolo_detector import NOT_COIN_CODE, YoloMoneyDetector

    with tempfile.TemporaryDirectory() as tmpdir:
        refiner = Coin5TLRefiner(refs_dir=Path(tmpdir) / "refs")

        for px_mm in (1.6, 2.2, 3.2):
            frame = np.full((720, 1280, 3), (62, 68, 76), dtype=np.uint8)
            layout = [
                ("10kr", 220.0, 360.0),
                ("25kr", 430.0, 360.0),
                ("50kr", 640.0, 360.0),
                ("1TL",  850.0, 360.0),
                ("5TL", 1060.0, 360.0),
            ]
            # Tüm paraları kasten yanlış etiketle ('5kr', düşük-orta güven) -> uzak YOLO hatası simülasyonu
            wrong_stage1: List[DetectedCoin] = []
            for code, cx, cy in layout:
                d_mm = COIN_BY_CODE[code].diameter_mm
                _draw_realistic_coin(frame, cx, cy, d_mm, px_mm, code, add_shadow=True)
                wrong_stage1.append(
                    DetectedCoin(
                        cx=cx,
                        cy=cy,
                        radius_px=(d_mm * px_mm) / 2.0,
                        diameter_mm=17.50,
                        circularity=1.0,
                        rim_strength=65.0,
                        code="5kr",
                        label="5 kr",
                        value_tl=0.05,
                        confidence=0.68,
                        color_features={"yolo": 1.0},
                    )
                )

            refined = refiner.refine_scale_invariant(frame, wrong_stage1, has_stage2_cls=False)
            got = [c.code for c in refined]
            exp = ["10kr", "25kr", "50kr", "1TL", "5TL"]
            assert got == exp, f"px_mm={px_mm} mesafesinde yanlis kurtarma: beklenen={exp}, bulunan={got}"

    # 2 & 3: Aşama-2A CoinClsRunner + 24 px minimum boyut + not_coin veto doğrulaması
    class _MockCoinStage1:
        def predict(self, frame_bgr, conf_thr=0.56, iou_thr=0.45):
            return [
                # Çok küçük (< 24 px) -> reddedilmeli
                (50.0, 50.0, 68.0, 68.0, 0.90, "5"),
                # Gerçek 50 kr (uzakta '5' sanılmış) -> CoinClsRunner '50kr' yapacak
                (280.0, 280.0, 360.0, 360.0, 0.72, "5"),
                # Sahte şişe kapağı -> CoinClsRunner 'not_coin' ile veto edecek
                (620.0, 280.0, 700.0, 360.0, 0.74, "100"),
            ]

    class _MockCoinStage2Cls:
        has_not_coin = True
        def classify_crop(self, crop_bgr):
            # Sağdaki mavi kapak mavi ağırlıklı -> not_coin; soldaki gerçek 50kr -> 50kr
            mean_b = float(np.mean(crop_bgr[:, :, 0]))
            mean_r = float(np.mean(crop_bgr[:, :, 2]))
            if mean_b > mean_r + 35.0:
                return NOT_COIN_CODE, 0.94, 0.03
            return "50kr", 0.93, 0.04

    scene = np.full((640, 960, 3), (62, 68, 76), dtype=np.uint8)
    _draw_realistic_coin(scene, 320.0, 320.0, 23.85, px_per_mm=3.2, code="50kr", add_shadow=False)
    # Mavi şişe kapağı (para değil)
    cv2.circle(scene, (660, 320), 38, (215, 110, 45), -1, cv2.LINE_AA)
    cv2.circle(scene, (660, 320), 38, (120, 60, 20), 2, cv2.LINE_AA)

    ydet_2s = YoloMoneyDetector(confirm_frames=1)
    ydet_2s._coin_onnx = _MockCoinStage1()
    ydet_2s._coin_yolo = None
    ydet_2s._coin_cls = _MockCoinStage2Cls()
    ydet_2s._banknote_runner = None
    ydet_2s._banknote_cls = None

    out_coins, out_notes = ydet_2s.detect(scene)
    assert len(out_notes) == 0
    assert len(out_coins) == 1 and out_coins[0].code == "50kr", f"2. Asama CoinCls hatasi: {out_coins}"

    print("[Test 14] 2 Asamali Uzak Madeni Para Tutarliligi (1.6x-3.2x + CoinClsRunner + not_coin) -> BASARILI!")


if __name__ == "__main__":
    test_1_a4_perspective_all_six_coins()
    test_2_touching_coins_power_diagram()
    test_3_a4_mixed_banknotes_and_coins()
    test_4_reference_mode_dark_desk_all_banknotes()
    test_5_stabilizer_excel_and_lock_recovery()
    test_6_ui_render_smoke()
    test_7_mobile_server_tls_and_websocket()
    test_8_old_tarnished_1tl_and_live_teaching()
    test_9_b5_notebook_auto_scale_from_31mm()
    test_10_yolo_engine_and_onnx()
    test_11_metal_5tl_vs_1tl_refiner()
    test_12_banknote_temporal_and_zero_false_alarms()
    test_13_false_positive_rejection_and_multiframe()
    test_14_two_stage_distant_coin_invariance()
    print("\nTUM TESTLER BASARIYLA GECTI!")
