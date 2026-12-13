"""
OpenCV canlı kullanıcı arayüzü (HUD) ve Debug görselleştirme modülü.

Hem madeni paraları (çember + çap) hem de banknotları (dönük dikdörtgen + en/boy)
renk kodlu olarak çizer ve sağ panelde 5 kr'den 200 TL'ye kadar canlı döküm sunar.
"""

from __future__ import annotations

from typing import Dict, List, Optional

import cv2
import numpy as np

from calibration import CalibrationResult
from config import BANKNOTE_BY_CODE, COIN_BY_CODE, DENOM_BY_CODE, DENOM_ORDER
from detector import DetectedBanknote, DetectedCoin, DetectionOutput
from excel_logger import ExcelMoneyLogger
from stabilizer import StabilityUpdate


def draw_detected_money(
    frame: np.ndarray,
    coins: List[DetectedCoin],
    banknotes: List[DetectedBanknote] | None = None,
) -> np.ndarray:
    """Tespit edilen banknotları ve madeni paraları renk kodlu etiketlerle çizer."""
    vis = frame.copy()
    font = cv2.FONT_HERSHEY_SIMPLEX

    # 1. Banknotları çiz (dönük dikdörtgen çerçeve + etiket kutusu)
    for note in banknotes or []:
        spec = BANKNOTE_BY_CODE.get(note.code)
        color = spec.draw_color_bgr if spec is not None else (255, 190, 80)
        pts = np.rint(note.box_points).astype(np.int32)

        # Yarı saydam dolgu vurgusu + net dış çerçeve
        overlay = vis.copy()
        cv2.fillConvexPoly(overlay, pts, color)
        cv2.addWeighted(overlay, 0.14, vis, 0.86, 0, vis)
        cv2.polylines(vis, [pts], True, color, 3, cv2.LINE_AA)

        cx, cy = int(round(note.cx)), int(round(note.cy))
        title = f"{note.label}"
        is_yolo = bool(note.color_features.get("yolo"))
        sub = f"%{int(round(note.confidence * 100))}" if is_yolo else f"{note.length_mm:.0f}x{note.width_mm:.0f}mm"

        (tw, th), _ = cv2.getTextSize(title, font, 0.72, 2)
        (sw, sh), _ = cv2.getTextSize(sub, font, 0.44, 1)
        box_w = max(tw, sw) + 16
        box_h = th + sh + 14

        bx = max(4, min(vis.shape[1] - box_w - 4, cx - box_w // 2))
        by = max(4, min(vis.shape[0] - box_h - 4, cy - box_h // 2))

        lbl_ov = vis.copy()
        cv2.rectangle(lbl_ov, (bx, by), (bx + box_w, by + box_h), (18, 22, 28), -1)
        cv2.addWeighted(lbl_ov, 0.82, vis, 0.18, 0, vis)
        cv2.rectangle(vis, (bx, by), (bx + box_w, by + box_h), color, 2, cv2.LINE_AA)

        cv2.putText(vis, title, (bx + 8, by + th + 4), font, 0.72, color, 2, cv2.LINE_AA)
        cv2.putText(vis, sub, (bx + 8, by + th + sh + 9), font, 0.44, (220, 225, 232), 1, cv2.LINE_AA)

    # 2. Madeni paraları çiz (çember + etiket kutusu)
    for coin in coins:
        spec = COIN_BY_CODE.get(coin.code)
        color = spec.draw_color_bgr if spec is not None else (0, 200, 255)
        cx, cy = int(round(coin.cx)), int(round(coin.cy))
        r = max(4, int(round(coin.radius_px)))

        cv2.circle(vis, (cx, cy), r, color, 2, cv2.LINE_AA)
        cv2.circle(vis, (cx, cy), 3, color, -1, cv2.LINE_AA)

        title = f"{coin.label}"
        is_yolo = bool(coin.color_features.get("yolo"))
        sub = f"%{int(round(coin.confidence * 100))}" if is_yolo else f"{coin.diameter_mm:.1f}mm"

        (tw, th), _ = cv2.getTextSize(title, font, 0.56, 2)
        (sw, sh), _ = cv2.getTextSize(sub, font, 0.40, 1)
        box_w = max(tw, sw) + 12
        box_h = th + sh + 12

        bx = max(4, min(vis.shape[1] - box_w - 4, cx - box_w // 2))
        by = max(4, cy - r - box_h - 6)
        if by < 4:
            by = min(vis.shape[0] - box_h - 4, cy + r + 6)

        overlay = vis.copy()
        cv2.rectangle(overlay, (bx, by), (bx + box_w, by + box_h), (20, 24, 30), -1)
        cv2.addWeighted(overlay, 0.78, vis, 0.22, 0, vis)
        cv2.rectangle(vis, (bx, by), (bx + box_w, by + box_h), color, 1, cv2.LINE_AA)

        cv2.putText(vis, title, (bx + 6, by + th + 3), font, 0.56, color, 2, cv2.LINE_AA)
        cv2.putText(vis, sub, (bx + 6, by + th + sh + 8), font, 0.40, (215, 220, 225), 1, cv2.LINE_AA)
    return vis


# Geriye dönük uyumluluk
draw_detected_coins = draw_detected_money


def _draw_a4_pip(canvas: np.ndarray, raw_frame: np.ndarray, quad: Optional[np.ndarray]) -> None:
    """A4 modunda sol alt köşeye ham kamera + yeşil A4 çerçeve önizlemesi ekler."""
    ch, cw = canvas.shape[:2]
    pip_w = min(210, cw // 4)
    rh, rw = raw_frame.shape[:2]
    pip_h = max(60, int(round(pip_w * (rh / max(rw, 1)))))

    pip = cv2.resize(raw_frame, (pip_w, pip_h), interpolation=cv2.INTER_AREA)
    if quad is not None:
        sx = pip_w / float(rw)
        sy = pip_h / float(rh)
        pts = np.stack([quad[:, 0] * sx, quad[:, 1] * sy], axis=1).astype(np.int32)
        cv2.polylines(pip, [pts], True, (60, 255, 110), 2, cv2.LINE_AA)

    cv2.rectangle(pip, (0, 0), (pip_w - 1, pip_h - 1), (200, 200, 200), 1)
    cv2.putText(pip, "Kamera (A4)", (6, 16), cv2.FONT_HERSHEY_SIMPLEX, 0.44, (60, 255, 110), 1, cv2.LINE_AA)

    y0 = ch - pip_h - 12
    x0 = 12
    if y0 >= 0 and x0 + pip_w <= cw:
        canvas[y0 : y0 + pip_h, x0 : x0 + pip_w] = pip


def render_dashboard(
    raw_frame: np.ndarray,
    calib: CalibrationResult,
    coins: List[DetectedCoin],
    counts: Dict[str, int],
    total_tl: float,
    stab: StabilityUpdate,
    logger: ExcelMoneyLogger,
    fps: float,
    flash_banner: str = "",
    flash_color: tuple[int, int, int] = (70, 220, 110),
    banknotes: List[DetectedBanknote] | None = None,
) -> np.ndarray:
    """Sol tarafta açıklamalı çalışma görüntüsü, sağ tarafta 5 kr - 200 TL canlı paneli çizer."""
    annotated = draw_detected_money(calib.work_frame, coins, banknotes)

    target_h = 760
    ah, aw = annotated.shape[:2]
    scale = target_h / float(max(ah, 1))
    main_w = max(500, int(round(aw * scale)))
    main_view = cv2.resize(annotated, (main_w, target_h), interpolation=cv2.INTER_AREA)

    if calib.mode == "A4" and calib.calibrated:
        _draw_a4_pip(main_view, raw_frame, calib.quad_points)

    if flash_banner:
        overlay = main_view.copy()
        cv2.rectangle(overlay, (14, 14), (main_w - 14, 62), flash_color, -1)
        cv2.addWeighted(overlay, 0.85, main_view, 0.15, 0, main_view)
        cv2.putText(
            main_view,
            flash_banner,
            (28, 46),
            cv2.FONT_HERSHEY_SIMPLEX,
            0.78,
            (15, 20, 25),
            2,
            cv2.LINE_AA,
        )

    # Sağ bilgi paneli
    panel_w = 370
    panel = np.full((target_h, panel_w, 3), (26, 30, 38), dtype=np.uint8)
    font = cv2.FONT_HERSHEY_SIMPLEX

    # Üst başlık
    cv2.rectangle(panel, (0, 0), (panel_w, 54), (38, 52, 74), -1)
    cv2.putText(panel, "TL PARA & BANKNOT SAYACI", (14, 26), font, 0.62, (255, 255, 255), 2, cv2.LINE_AA)
    cv2.putText(
        panel,
        f"Mod: {calib.mode}  |  FPS: {fps:.1f}",
        (14, 46),
        font,
        0.44,
        (185, 205, 225),
        1,
        cv2.LINE_AA,
    )

    # Kalibrasyon durumu
    y = 74
    cal_color = (80, 235, 130) if calib.calibrated else (70, 170, 255)
    cv2.circle(panel, (20, y - 5), 5, cal_color, -1, cv2.LINE_AA)
    cv2.putText(panel, calib.status_text[:40], (32, y), font, 0.43, cal_color, 1, cv2.LINE_AA)

    # Toplam tutar kartı
    y += 14
    cv2.rectangle(panel, (14, y), (panel_w - 14, y + 76), (36, 44, 56), -1)
    cv2.rectangle(panel, (14, y), (panel_w - 14, y + 76), (70, 95, 130), 1)
    cv2.putText(panel, "ANLIK TOPLAM TUTAR", (24, y + 21), font, 0.43, (170, 185, 205), 1, cv2.LINE_AA)
    cv2.putText(
        panel,
        f"{total_tl:.2f} TL",
        (24, y + 60),
        font,
        1.15,
        (90, 255, 150),
        3,
        cv2.LINE_AA,
    )
    n_notes = len(banknotes or [])
    n_coins = len(coins)
    cv2.putText(
        panel,
        f"{n_notes} kagit / {n_coins} madeni",
        (panel_w - 148, y + 21),
        font,
        0.39,
        (195, 210, 225),
        1,
        cv2.LINE_AA,
    )

    # Kupür dökümü (200 TL -> 5 kr, kompakt 11 satır)
    y += 96
    cv2.putText(panel, "KUPUR DOKUMU (BANKNOT + MADENI)", (14, y), font, 0.44, (165, 180, 200), 1, cv2.LINE_AA)
    y += 8
    cv2.line(panel, (14, y), (panel_w - 14, y), (60, 70, 85), 1)
    y += 20

    for code in reversed(DENOM_ORDER):
        info = DENOM_BY_CODE[code]
        cnt = counts.get(code, 0)
        sub_tl = cnt * info.value_tl
        active = cnt > 0
        txt_col = (245, 248, 252) if active else (105, 115, 130)

        # Banknotları küçük dikdörtgen, madeni paraları küçük daire ikonuyla göster
        if info.kind == "banknote":
            cv2.rectangle(panel, (16, y - 10), (28, y - 2), info.draw_color_bgr, -1 if active else 1)
        else:
            cv2.circle(panel, (22, y - 5), 5, info.draw_color_bgr, -1 if active else 1, cv2.LINE_AA)

        cv2.putText(panel, f"{info.label:<6}", (36, y), font, 0.48, txt_col, 1 + int(active), cv2.LINE_AA)
        cv2.putText(panel, f"x {cnt:<2}", (128, y), font, 0.48, txt_col, 1 + int(active), cv2.LINE_AA)
        cv2.putText(panel, f"= {sub_tl:>8.2f} TL", (195, y), font, 0.46, txt_col, 1 + int(active), cv2.LINE_AA)
        y += 24

    # Otomatik Excel kayıt durumu
    y += 6
    cv2.line(panel, (14, y), (panel_w - 14, y), (60, 70, 85), 1)
    y += 20
    cv2.putText(panel, "OTOMATIK EXCEL KAYDI", (14, y), font, 0.44, (165, 180, 200), 1, cv2.LINE_AA)
    y += 18

    state_colors = {
        "UNCALIBRATED": (90, 165, 255),
        "MOVING": (70, 195, 255),
        "STABILIZING": (80, 230, 255),
        "EMPTY": (150, 160, 175),
        "LOGGED": (80, 255, 120),
        "LOCKED": (90, 210, 135),
    }
    st_col = state_colors.get(stab.state, (200, 200, 200))
    cv2.putText(panel, stab.message[:40], (14, y), font, 0.43, st_col, 1, cv2.LINE_AA)

    y += 10
    bar_x0, bar_x1 = 14, panel_w - 14
    bar_h = 11
    cv2.rectangle(panel, (bar_x0, y), (bar_x1, y + bar_h), (48, 56, 68), -1)
    fill_w = int(round((bar_x1 - bar_x0) * max(0.0, min(1.0, stab.progress))))
    if fill_w > 0:
        cv2.rectangle(panel, (bar_x0, y), (bar_x0 + fill_w, y + bar_h), st_col, -1)
    cv2.rectangle(panel, (bar_x0, y), (bar_x1, y + bar_h), (85, 95, 110), 1)

    y += 28
    cv2.putText(
        panel,
        f"Dosya: {logger.excel_path.name}  (Kayit: {logger.total_saved_records})",
        (14, y),
        font,
        0.41,
        (185, 195, 210),
        1,
        cv2.LINE_AA,
    )

    if logger.last_record is not None:
        y += 18
        lr = logger.last_record
        cv2.putText(
            panel,
            f"Son: {lr.time_str} -> {lr.total_tl:.2f} TL ({lr.total_items} adet)",
            (14, y),
            font,
            0.41,
            (130, 235, 175),
            1,
            cv2.LINE_AA,
        )

    if logger.last_error:
        y += 18
        cv2.putText(
            panel,
            logger.last_error[:42],
            (14, y),
            font,
            0.40,
            (80, 90, 255),
            1,
            cv2.LINE_AA,
        )

    # Alt kısayollar
    help_y = target_h - 76
    cv2.line(panel, (14, help_y - 10), (panel_w - 14, help_y - 10), (60, 70, 85), 1)
    shortcuts = [
        "[M] Mod (A4 / 1 TL Ref)   [C] 1 TL Kalibre",
        "[D] Debug Gorunumu        [R] Sifirla",
        "[Q] / [ESC] Cikis",
    ]
    for idx, line in enumerate(shortcuts):
        cv2.putText(
            panel,
            line,
            (14, help_y + idx * 19),
            font,
            0.40,
            (155, 168, 185),
            1,
            cv2.LINE_AA,
        )

    return np.hstack([main_view, panel])


def render_debug_grid(
    work_frame: np.ndarray,
    det_out: DetectionOutput,
    coins: List[DetectedCoin],
    banknotes: List[DetectedBanknote] | None = None,
) -> np.ndarray:
    """Ödev sunumu ve parametre doğrulama için 2x2 görüntü işleme katmanları penceresi."""
    tile_w, tile_h = 460, 325

    def prep(img: np.ndarray, label: str, is_gray: bool = False, colormap: Optional[int] = None) -> np.ndarray:
        if is_gray:
            if colormap is not None:
                bgr = cv2.applyColorMap(img, colormap)
            else:
                bgr = cv2.cvtColor(img, cv2.COLOR_GRAY2BGR)
        else:
            bgr = img.copy()
        resized = cv2.resize(bgr, (tile_w, tile_h), interpolation=cv2.INTER_AREA)
        cv2.rectangle(resized, (0, 0), (tile_w, 26), (18, 22, 28), -1)
        cv2.putText(resized, label, (8, 18), cv2.FONT_HERSHEY_SIMPLEX, 0.50, (90, 235, 255), 1, cv2.LINE_AA)
        return resized

    n_bn = len(banknotes or [])
    t1 = prep(work_frame, "1. Duzeltilmis Calisma Alani (White-Balanced)")
    t2 = prep(det_out.fg_mask, "2. On Plan Maskesi (2D Lab + Kenar Dolgu)", is_gray=True)
    t3 = prep(det_out.edge_map, "3. Canny Kenar Haritasi", is_gray=True)
    t4 = prep(
        det_out.dist_vis,
        f"4. Distance Transform ({n_bn} banknot, {len(coins)} madeni)",
        is_gray=True,
        colormap=cv2.COLORMAP_JET,
    )

    top = np.hstack([t1, t2])
    bot = np.hstack([t3, t4])
    return np.vstack([top, bot])
