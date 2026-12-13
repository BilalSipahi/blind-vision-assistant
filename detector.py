"""
Madeni para ve banknot (kağıt para) algılama modülü.

Klasik görüntü işleme boru hattı:
1. Hem küçük madeni paralar hem büyük banknotlar (72x160 mm) varken dahi bozulmayan
   2D aydınlatma düzlemi tabanlı yerel CIE Lab arka plan modeli
2. Renk/parlaklık farkı + CLAHE/Canny kenar dolgulu çoklu ön plan maskesi
3. Büyük dikdörtgen konturlardan dönük dikdörtgen (minAreaRect) ile banknot tespiti
   (kenarına değen madeni parayı ayırmak için morfolojik açma desteğiyle)
4. Banknot bölgeleri maskelendikten sonra kalan ön planda madeni para tespiti:
   Distance Transform + Power Diagram (Laguerre-Voronoi) ayrıştırma ve
   3 aşamalı radyal gradyan halkası ile alt-piksel çap ölçümü
"""

from __future__ import annotations

import math
from dataclasses import dataclass, field
from typing import Dict, List, Optional, Tuple

import cv2
import numpy as np

from config import (
    MAX_BANKNOTE_ASPECT,
    MAX_BANKNOTE_LENGTH_MM,
    MAX_BANKNOTE_WIDTH_MM,
    MAX_CANDIDATE_DIAMETER_MM,
    MAX_COIN_DIAMETER_MM,
    MIN_BANKNOTE_ASPECT,
    MIN_BANKNOTE_LENGTH_MM,
    MIN_BANKNOTE_WIDTH_MM,
    MIN_COIN_DIAMETER_MM,
)


@dataclass
class DetectedCoin:
    """Tespit edilmiş madeni para."""

    cx: float
    cy: float
    radius_px: float
    diameter_mm: float
    circularity: float
    rim_strength: float

    # Sınıflandırma aşamasında doldurulur
    code: str = "UNKNOWN"
    label: str = "?"
    value_tl: float = 0.0
    confidence: float = 0.0
    color_features: Dict[str, float] = field(default_factory=dict)


@dataclass
class DetectedBanknote:
    """Tespit edilmiş banknot (kağıt para)."""

    cx: float
    cy: float
    width_mm: float       # Kısa kenar (mm)
    length_mm: float      # Uzun kenar (mm)
    angle_deg: float
    box_points: np.ndarray  # 4x2 float32 köşe noktaları (work_frame koordinatında)
    rectangularity: float

    # Sınıflandırma aşamasında doldurulur
    code: str = "UNKNOWN"
    label: str = "?"
    value_tl: float = 0.0
    confidence: float = 0.0
    color_features: Dict[str, float] = field(default_factory=dict)


@dataclass
class DetectionOutput:
    """Algılama çıktısı (madeni paralar + banknotlar) ve debug katmanları."""

    coins: List[DetectedCoin]
    banknotes: List[DetectedBanknote]
    fg_mask: np.ndarray
    edge_map: np.ndarray
    dist_vis: np.ndarray


class MoneyDetector:
    """Düzlem üzerindeki madeni paraları ve kağıt banknotları birlikte tespit eder."""

    def __init__(self, num_rim_angles: int = 64) -> None:
        angles = np.linspace(0.0, 2.0 * math.pi, num_rim_angles, endpoint=False, dtype=np.float32)
        self._cos_a = np.cos(angles)
        self._sin_a = np.sin(angles)

    @staticmethod
    def _fit_2d_plane(channel: np.ndarray, sample_mask: np.ndarray) -> np.ndarray:
        """
        Verilen arka plan piksellerine 2D doğrusal aydınlatma düzlemi (c0 + c1*x + c2*y)
        uydurur. Büyük banknotlar görüntünün yarısını kaplasa bile zemin parlaklığını
        bozulmadan modelleyebilir.
        """
        sh, sw = channel.shape[:2]
        ys, xs = np.where(sample_mask)
        if xs.size < 25:
            return np.full((sh, sw), float(np.median(channel)), dtype=np.float32)

        # Hız için en fazla ~2500 örnek piksel kullan
        if xs.size > 2500:
            step = max(1, xs.size // 2500)
            xs = xs[::step]
            ys = ys[::step]

        xf = xs.astype(np.float32) / max(sw, 1)
        yf = ys.astype(np.float32) / max(sh, 1)
        vals = channel[ys, xs].astype(np.float32)

        A = np.stack([np.ones_like(xf), xf, yf], axis=1)
        coeffs, _, _, _ = np.linalg.lstsq(A, vals, rcond=None)

        gy, gx = np.mgrid[0:sh, 0:sw].astype(np.float32)
        plane = coeffs[0] + coeffs[1] * (gx / max(sw, 1)) + coeffs[2] * (gy / max(sh, 1))
        return np.clip(plane, 0.0, 255.0).astype(np.float32)

    @classmethod
    def _estimate_background_lab(
        cls,
        frame_bgr: np.ndarray,
        lab: np.ndarray,
        is_light_bg: bool,
        roi_margin_px: int,
    ) -> Tuple[np.ndarray, np.ndarray, np.ndarray]:
        """
        Hem küçük madeni paralar hem büyük banknotlar (72x160 mm) varken dahi
        aydınlatma gradyanını doğru modelleyen 2D düzlem tabanlı arka plan çıkarımı.
        """
        h, w = lab.shape[:2]
        ds = 8 if min(h, w) >= 400 else 4
        sw, sh = max(20, w // ds), max(20, h // ds)

        small_lab = cv2.resize(lab, (sw, sh), interpolation=cv2.INTER_AREA)
        small_hsv = cv2.resize(cv2.cvtColor(frame_bgr, cv2.COLOR_BGR2HSV), (sw, sh), interpolation=cv2.INTER_AREA)

        l_s = small_lab[:, :, 0]
        a_s = small_lab[:, :, 1]
        b_s = small_lab[:, :, 2]
        s_s = small_hsv[:, :, 1]

        m = max(1, min(roi_margin_px // ds, min(sh, sw) // 6))
        valid_roi = np.zeros((sh, sw), dtype=bool)
        valid_roi[m : sh - m, m : sw - m] = True

        if is_light_bg:
            # Açık zemin (A4): düşük doygunluklu + en parlak pikseller saf kağıttır
            s_vals = s_s[valid_roi]
            s_cut = max(38.0, float(np.percentile(s_vals, 52)))
            low_sat = valid_roi & (s_s <= s_cut)
            if np.count_nonzero(low_sat) < 40:
                low_sat = valid_roi

            l_vals = l_s[low_sat]
            l_lo, l_hi = np.percentile(l_vals, [62, 97])
            bg_samples = low_sat & (l_s >= l_lo) & (l_s <= l_hi)
            if np.count_nonzero(bg_samples) < 30:
                bg_samples = low_sat & (l_s >= np.percentile(l_vals, 50))
        else:
            # Koyu masa: en koyu %10-%42 aralığındaki pikseller saf masa yüzeyidir
            l_vals = l_s[valid_roi]
            l_lo, l_hi = np.percentile(l_vals, [8, 42])
            bg_samples = valid_roi & (l_s >= max(4.0, l_lo)) & (l_s <= l_hi)
            if np.count_nonzero(bg_samples) < 30:
                bg_samples = valid_roi & (l_s <= np.percentile(l_vals, 45))

        bg_l_s = cls._fit_2d_plane(l_s, bg_samples)
        bg_a_s = cls._fit_2d_plane(a_s, bg_samples)
        bg_b_s = cls._fit_2d_plane(b_s, bg_samples)

        bg_l = cv2.resize(bg_l_s, (w, h), interpolation=cv2.INTER_LINEAR)
        bg_a = cv2.resize(bg_a_s, (w, h), interpolation=cv2.INTER_LINEAR)
        bg_b = cv2.resize(bg_b_s, (w, h), interpolation=cv2.INTER_LINEAR)
        return bg_l, bg_a, bg_b

    @staticmethod
    def _detect_light_background(lab: np.ndarray, margin: int) -> bool:
        h, w = lab.shape[:2]
        m = min(margin + 12, min(h, w) // 8)
        border = np.concatenate([
            lab[m : m + 10, m : w - m, 0].ravel(),
            lab[h - m - 10 : h - m, m : w - m, 0].ravel(),
        ])
        if border.size == 0:
            return float(np.median(lab[:, :, 0])) > 135.0
        return float(np.median(border)) > 135.0

    def _build_foreground_mask(
        self,
        frame_bgr: np.ndarray,
        min_coin_px: float,
        max_obj_area_px: float,
        roi_margin_px: int,
        is_light_background: Optional[bool],
    ) -> Tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray, np.ndarray, float, np.ndarray, bool]:
        """
        Renk/parlaklık farkı + düşük eşikli Canny kenar dolgusu + yerel kabartma dokusu
        (texture) katmanlarını birleştirerek hem parlak gümüş/eski kararmış paraları
        hem de açık filigranlı banknotları gerçek telefon kamerasında yakalar.
        """
        h, w = frame_bgr.shape[:2]
        lab = cv2.cvtColor(frame_bgr, cv2.COLOR_BGR2LAB)
        gray = cv2.cvtColor(frame_bgr, cv2.COLOR_BGR2GRAY)

        is_light_bg = (
            is_light_background
            if is_light_background is not None
            else self._detect_light_background(lab, roi_margin_px)
        )

        # 1. 2D aydınlatma düzlemi tabanlı yerel arka plan farkı
        bg_l, bg_a, bg_b = self._estimate_background_lab(frame_bgr, lab, is_light_bg, roi_margin_px)
        l_f = lab[:, :, 0].astype(np.float32)
        a_f = lab[:, :, 1].astype(np.float32)
        b_f = lab[:, :, 2].astype(np.float32)

        if is_light_bg:
            dl = np.maximum(0.0, bg_l - l_f)
        else:
            dl = np.abs(l_f - bg_l)

        da = a_f - bg_a
        db = b_f - bg_b
        chroma_diff = np.sqrt(da * da + db * db)

        color_score = np.sqrt((0.85 * dl) ** 2 + (2.4 * chroma_diff) ** 2)

        m = max(0, min(roi_margin_px, min(h, w) // 6))
        roi_scores = color_score[m : h - m, m : w - m]
        p15, p35 = np.percentile(roi_scores[::2, ::2], [15, 35])
        noise_spread = max(1.5, float(p35 - p15))
        score_thr = float(np.clip(p35 + 5.2 * noise_spread, 15.0, 32.0))
        color_mask = (color_score >= score_thr).astype(np.uint8) * 255

        # 2. Gradyan / Canny kenar dolgulu maske
        # Gerçek telefon kamerasındaki beyaz A4'te yüksek medyan parlaklık Canny eşiğini
        # şişirmesin diye dengeli sabit eşikler (26, 78) kullanılır.
        clahe = cv2.createCLAHE(clipLimit=2.2, tileGridSize=(8, 8))
        gray_eq = clahe.apply(gray)
        blur_g = cv2.GaussianBlur(gray_eq, (5, 5), 0)

        # Madeni para çap ölçümü için keskin (3x3) Scharr gradyanı
        blur_rim = cv2.GaussianBlur(gray, (3, 3), 0)
        gx = cv2.Scharr(blur_rim, cv2.CV_32F, 1, 0) / 16.0
        gy = cv2.Scharr(blur_rim, cv2.CV_32F, 0, 1) / 16.0
        grad_mag = cv2.magnitude(gx, gy)

        edges = cv2.Canny(blur_g, 26, 78)

        k_edge = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (5, 5))
        edges_closed = cv2.morphologyEx(edges, cv2.MORPH_CLOSE, k_edge, iterations=2)
        edge_fill_mask = np.zeros((h, w), dtype=np.uint8)

        edge_contours, _ = cv2.findContours(edges_closed, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
        min_edge_area = math.pi * (0.42 * min_coin_px) ** 2
        for cnt in edge_contours:
            area = cv2.contourArea(cnt)
            if min_edge_area <= area <= max_obj_area_px:
                cv2.drawContours(edge_fill_mask, [cnt], -1, 255, thickness=cv2.FILLED)

        # 3. Yerel kabartma/doku maskesi (yalnızca nesne içini destekler; dış kenarı şişirmemesi için daraltılır)
        tex_map = cv2.GaussianBlur(grad_mag, (5, 5), 0)
        roi_tex = tex_map[m : h - m, m : w - m]
        t20, t40 = np.percentile(roi_tex[::2, ::2], [20, 40])
        t_spread = max(0.8, float(t40 - t20))
        tex_thr = float(np.clip(t40 + 7.5 * t_spread, 7.0, 18.0))
        tex_mask = (tex_map >= tex_thr).astype(np.uint8) * 255
        tex_mask = cv2.morphologyEx(tex_mask, cv2.MORPH_ERODE, cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (5, 5)))

        # 4. Maskeleri birleştir + kenar payını maskele
        fg_mask = cv2.bitwise_or(color_mask, edge_fill_mask)
        fg_mask = cv2.bitwise_or(fg_mask, tex_mask)
        if m > 0:
            fg_mask[:m, :] = 0
            fg_mask[h - m :, :] = 0
            fg_mask[:, :m] = 0
            fg_mask[:, w - m :] = 0

        k_open = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (5, 5))
        k_close = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (7, 7))
        fg_mask = cv2.morphologyEx(fg_mask, cv2.MORPH_OPEN, k_open)
        fg_mask = cv2.morphologyEx(fg_mask, cv2.MORPH_CLOSE, k_close)

        # İç boşlukları doldur (bimetalik halkalar veya banknot içi parlak filigran alanları)
        filled = np.zeros_like(fg_mask)
        ext_cnts, _ = cv2.findContours(fg_mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
        for cnt in ext_cnts:
            area = cv2.contourArea(cnt)
            if min_edge_area * 0.65 <= area <= max_obj_area_px:
                cv2.drawContours(filled, [cnt], -1, 255, thickness=cv2.FILLED)

        return filled, edges, gx, gy, color_score, score_thr, blur_g, is_light_bg

    @staticmethod
    def _try_fit_banknote_from_contour(
        cnt: np.ndarray,
        px_per_mm: float,
    ) -> Optional[DetectedBanknote]:
        """Tek bir konturdan dönük dikdörtgen (minAreaRect) ile banknot adayını doğrular."""
        area = float(cv2.contourArea(cnt))
        if area <= 0:
            return None

        rect = cv2.minAreaRect(cnt)
        (cx, cy), (rw, rh), angle = rect
        short_px = min(rw, rh)
        long_px = max(rw, rh)
        if short_px < 10.0 or long_px < 20.0:
            return None

        short_mm = short_px / px_per_mm
        long_mm = long_px / px_per_mm
        aspect = long_mm / max(short_mm, 1e-3)
        rect_area = rw * rh
        rectangularity = area / max(rect_area, 1.0)

        if not (MIN_BANKNOTE_WIDTH_MM <= short_mm <= MAX_BANKNOTE_WIDTH_MM):
            return None
        if not (MIN_BANKNOTE_LENGTH_MM <= long_mm <= MAX_BANKNOTE_LENGTH_MM):
            return None
        if not (MIN_BANKNOTE_ASPECT <= aspect <= MAX_BANKNOTE_ASPECT):
            return None
        if rectangularity < 0.76:
            return None

        box = cv2.boxPoints(rect).astype(np.float32)
        return DetectedBanknote(
            cx=float(cx),
            cy=float(cy),
            width_mm=float(short_mm),
            length_mm=float(long_mm),
            angle_deg=float(angle),
            box_points=box,
            rectangularity=float(rectangularity),
        )

    def _extract_banknotes(
        self,
        fg_mask: np.ndarray,
        px_per_mm: float,
    ) -> Tuple[List[DetectedBanknote], np.ndarray]:
        """
        Ön plan maskesinden banknot dikdörtgenlerini bulur ve bulunan banknot
        bölgelerini madeni para arama maskesinden (coin_fg_mask) çıkarır.
        """
        h, w = fg_mask.shape[:2]
        coin_fg_mask = fg_mask.copy()
        banknotes: List[DetectedBanknote] = []

        min_note_area_px = (MIN_BANKNOTE_WIDTH_MM * MIN_BANKNOTE_LENGTH_MM * 0.72) * (px_per_mm ** 2)
        contours, _ = cv2.findContours(fg_mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)

        for cnt in contours:
            area = float(cv2.contourArea(cnt))
            if area < min_note_area_px:
                continue

            note = self._try_fit_banknote_from_contour(cnt, px_per_mm)

            # Eğer bir madeni para banknotun kenarına yapıştıysa 34 mm'lik morfolojik açma ile
            # küçük madeni parayı geçici olarak soyup banknot dikdörtgenini temizce yakala
            if note is None:
                x, y, bw, bh = cv2.boundingRect(cnt)
                pad = 6
                x0, y0 = max(0, x - pad), max(0, y - pad)
                x1, y1 = min(w, x + bw + pad), min(h, y + bh + pad)
                comp = np.zeros((y1 - y0, x1 - x0), dtype=np.uint8)
                cv2.drawContours(comp, [cnt - np.array([[[x0, y0]]], dtype=np.int32)], -1, 255, thickness=cv2.FILLED)

                k_sz = max(9, int(round(34.0 * px_per_mm)))
                if k_sz % 2 == 0:
                    k_sz += 1
                if k_sz < min(comp.shape[0], comp.shape[1]):
                    opened = cv2.morphologyEx(
                        comp,
                        cv2.MORPH_OPEN,
                        cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (k_sz, k_sz)),
                    )
                    sub_cnts, _ = cv2.findContours(opened, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
                    for sc in sub_cnts:
                        if cv2.contourArea(sc) < min_note_area_px:
                            continue
                        sc_global = sc + np.array([[[x0, y0]]], dtype=np.int32)
                        cand = self._try_fit_banknote_from_contour(sc_global, px_per_mm)
                        if cand is not None:
                            banknotes.append(cand)
                            cv2.fillConvexPoly(coin_fg_mask, np.rint(cand.box_points).astype(np.int32), 0)
            else:
                banknotes.append(note)
                # Banknot kenar artıkları sahte para üretmesin diye çok hafif (2 px) genişletip maskele
                note_mask = np.zeros((h, w), dtype=np.uint8)
                cv2.fillConvexPoly(note_mask, np.rint(note.box_points).astype(np.int32), 255)
                note_mask = cv2.dilate(note_mask, cv2.getStructuringElement(cv2.MORPH_RECT, (5, 5)))
                coin_fg_mask[note_mask > 0] = 0

        return banknotes, coin_fg_mask

    def _split_component_masks(
        self,
        fg_mask: np.ndarray,
        min_coin_px: float,
        max_coin_px: float,
    ) -> Tuple[List[Tuple[np.ndarray, Tuple[int, int]]], np.ndarray]:
        """
        Madeni para maskesindeki her bağlı bileşeni inceler.
        Tek para ise doğrudan döndürür; temas eden çoklu paraları Distance Transform
        tepe noktaları + Power Diagram (Laguerre-Voronoi) ile ayrıştırır.
        """
        h, w = fg_mask.shape[:2]
        dist_global = cv2.distanceTransform(fg_mask, cv2.DIST_L2, 5)
        dist_vis = cv2.normalize(dist_global, None, 0, 255, cv2.NORM_MINMAX).astype(np.uint8)

        contours, _ = cv2.findContours(fg_mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
        min_area = math.pi * (0.44 * min_coin_px) ** 2
        single_max_area = math.pi * (0.58 * max_coin_px) ** 2

        regions: List[Tuple[np.ndarray, Tuple[int, int]]] = []

        for cnt in contours:
            area = cv2.contourArea(cnt)
            if area < min_area:
                continue

            peri = cv2.arcLength(cnt, True)
            circularity = (4.0 * math.pi * area / (peri * peri)) if peri > 0 else 0.0

            x, y, bw, bh = cv2.boundingRect(cnt)
            pad = 4
            x0, y0 = max(0, x - pad), max(0, y - pad)
            x1, y1 = min(w, x + bw + pad), min(h, y + bh + pad)

            comp = np.zeros((y1 - y0, x1 - x0), dtype=np.uint8)
            shifted_cnt = cnt - np.array([[[x0, y0]]], dtype=np.int32)
            cv2.drawContours(comp, [shifted_cnt], -1, 255, thickness=cv2.FILLED)

            aspect = max(bw, bh) / max(min(bw, bh), 1)
            if area <= single_max_area and circularity >= 0.76 and aspect <= 1.25:
                regions.append((comp, (x0, y0)))
                continue

            dist_local = cv2.distanceTransform(comp, cv2.DIST_L2, 5)
            min_peak_val = max(4.0, min_coin_px * 0.36)

            nms_r = max(5, int(round(min_coin_px * 0.68)))
            if nms_r % 2 == 0:
                nms_r += 1
            nms_kernel = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (nms_r, nms_r))
            dilated = cv2.dilate(dist_local, nms_kernel)
            peaks = (dist_local >= min_peak_val) & (dist_local >= dilated - 1e-4)

            num_peaks, peak_labels = cv2.connectedComponents(peaks.astype(np.uint8))
            if num_peaks <= 2:
                regions.append((comp, (x0, y0)))
                continue

            peak_info: List[Tuple[float, float, float]] = []
            for lbl in range(1, num_peaks):
                ys_p, xs_p = np.where(peak_labels == lbl)
                if xs_p.size == 0:
                    continue
                px_c = float(np.mean(xs_p))
                py_c = float(np.mean(ys_p))
                pr = float(np.max(dist_local[ys_p, xs_p]))
                peak_info.append((px_c, py_c, pr))

            if len(peak_info) < 2:
                regions.append((comp, (x0, y0)))
                continue

            # Power Diagram (Laguerre-Voronoi) ayrıştırması
            ch, cw = comp.shape
            yy, xx = np.mgrid[0:ch, 0:cw].astype(np.float32)
            power_stack = np.empty((len(peak_info), ch, cw), dtype=np.float32)
            for idx_p, (px_c, py_c, pr) in enumerate(peak_info):
                power_stack[idx_p] = (xx - px_c) ** 2 + (yy - py_c) ** 2 - (pr ** 2)

            owner = np.argmin(power_stack, axis=0)
            for idx_p in range(len(peak_info)):
                sub_mask = ((comp > 0) & (owner == idx_p)).astype(np.uint8) * 255
                if cv2.countNonZero(sub_mask) >= min_area * 0.75:
                    regions.append((sub_mask, (x0, y0)))

        return regions, dist_vis

    def _refine_circle_rim(
        self,
        gx: np.ndarray,
        gy: np.ndarray,
        cx0: float,
        cy0: float,
        r_inscribed: float,
        r_area: float,
        is_light_bg: bool = True,
        color_score: Optional[np.ndarray] = None,
        score_thr: float = 20.0,
    ) -> Tuple[float, float, float, float]:
        """
        Gölge taşmasını ve 1 TL iç kabartma kenarına (0.88R) kilitlenmeyi elemek için
        yerel normal gradyan + dış-arka plan geçiş skoru üzerinde (cx, cy, r)
        parametrelerini 3 aşamalı kaba-ince aramayla optimize eder.
        """
        h, w = gx.shape[:2]

        r_base = min(r_area, r_inscribed * 1.08) if r_inscribed > 4.0 else r_area
        r_min = max(6.0, min(r_inscribed * 0.74, r_base * 0.74))
        r_max = min(min(h, w) * 0.45, max(r_area * 1.05, r_inscribed * 1.12))
        if r_max <= r_min + 0.5:
            return cx0, cy0, r_base, 0.0

        def eval_ring(cx: float, cy: float, radii: np.ndarray, stride: int = 1) -> Tuple[float, float]:
            cos_a = self._cos_a[::stride]
            sin_a = self._sin_a[::stride]
            xs = np.rint(cx + radii[:, None] * cos_a[None, :]).astype(np.int32)
            ys = np.rint(cy + radii[:, None] * sin_a[None, :]).astype(np.int32)

            valid = (xs >= 1) & (xs < w - 1) & (ys >= 1) & (ys < h - 1)
            xs_c = np.clip(xs, 1, w - 2)
            ys_c = np.clip(ys, 1, h - 2)

            gx_v = gx[ys_c, xs_c]
            gy_v = gy[ys_c, xs_c]
            dot_g = gx_v * cos_a[None, :] + gy_v * sin_a[None, :]
            if is_light_bg:
                normal_g = np.maximum(0.0, dot_g)
            else:
                normal_g = np.abs(dot_g)
            normal_g = np.where(valid, normal_g, 0.0)

            sorted_g = np.sort(normal_g, axis=1)
            n_ang = sorted_g.shape[1]
            lo_idx = int(n_ang * 0.25)
            hi_idx = int(n_ang * 0.85)
            grad_scores = np.mean(sorted_g[:, lo_idx:hi_idx], axis=1)

            # Gerçek dış kenarda çevrenin en az ~%45'i arka plana bakar (tek taraflı gölge olsa bile!).
            # İç kabartma kenarında (0.88R) veya bimetalik dikişte (0.63R) bu oran ~0'dır.
            # %45 üstünü 1.0'da sabitlemek gölge kenarına doğru şişmeyi önler!
            if color_score is not None:
                r_out = radii + 3.0
                xo = np.clip(np.rint(cx + r_out[:, None] * cos_a[None, :]).astype(np.int32), 0, w - 1)
                yo = np.clip(np.rint(cy + r_out[:, None] * sin_a[None, :]).astype(np.int32), 0, h - 1)
                bg_out_ratio = np.mean(color_score[yo, xo] < (score_thr * 1.18), axis=1)
                outside_gate = 0.40 + 0.60 * np.minimum(1.0, bg_out_ratio / 0.45)
                scores = grad_scores * outside_gate
            else:
                scores = grad_scores

            best_i = int(np.argmax(scores))
            return float(radii[best_i]), float(grad_scores[best_i])

        # Aşama 1: Geniş kaba arama
        max_shift = max(6, min(12, int(round(max(r_area - r_inscribed, 2.0) * 2.5))))
        offsets_c = list(range(-max_shift, max_shift + 1, 4))
        if 0 not in offsets_c:
            offsets_c.append(0)

        radii_coarse = np.arange(r_min, r_max + 0.1, 1.5, dtype=np.float32)
        best_cx, best_cy, best_r, best_score = cx0, cy0, r_base, -1.0
        for dy in offsets_c:
            for dx in offsets_c:
                r_cand, sc = eval_ring(cx0 + dx, cy0 + dy, radii_coarse, stride=2)
                if sc > best_score:
                    best_score = sc
                    best_cx = cx0 + dx
                    best_cy = cy0 + dy
                    best_r = r_cand

        # Aşama 2: Orta arama
        r_mid_min = max(r_min, best_r - 2.5)
        r_mid_max = min(r_max, best_r + 2.5)
        radii_mid = np.arange(r_mid_min, r_mid_max + 0.05, 0.5, dtype=np.float32)
        ref_cx, ref_cy = best_cx, best_cy
        best_score = -1.0
        for dy in (-2.0, -1.0, 0.0, 1.0, 2.0):
            for dx in (-2.0, -1.0, 0.0, 1.0, 2.0):
                r_cand, sc = eval_ring(ref_cx + dx, ref_cy + dy, radii_mid, stride=1)
                if sc > best_score:
                    best_score = sc
                    best_cx = ref_cx + dx
                    best_cy = ref_cy + dy
                    best_r = r_cand

        # Aşama 3: Alt-piksel ince arama
        r_fine_min = max(r_min, best_r - 1.0)
        r_fine_max = min(r_max, best_r + 1.0)
        radii_fine = np.arange(r_fine_min, r_fine_max + 0.05, 0.25, dtype=np.float32)
        ref_cx, ref_cy = best_cx, best_cy
        for dy in (-0.5, 0.0, 0.5):
            for dx in (-0.5, 0.0, 0.5):
                r_cand, sc = eval_ring(ref_cx + dx, ref_cy + dy, radii_fine, stride=1)
                if sc > best_score:
                    best_score = sc
                    best_cx = ref_cx + dx
                    best_cy = ref_cy + dy
                    best_r = r_cand

        if best_score < 4.5:
            return cx0, cy0, r_base, best_score

        return best_cx, best_cy, best_r, best_score

    def _detect_hough_backup_coins(
        self,
        blur_g: np.ndarray,
        gx: np.ndarray,
        gy: np.ndarray,
        color_score: np.ndarray,
        score_thr: float,
        banknote_excl_mask: np.ndarray,
        existing_coins: List[DetectedCoin],
        eff_px_per_mm: float,
        eff_margin: int,
        is_light_bg: bool,
    ) -> List[DetectedCoin]:
        """
        Parlak yansıma veya aşınmış metal yüzünden konturu kopan madeni paraları
        (ör. eski 1 TL veya parlak gümüş 25 kr) yakalamak için hedefli HoughCircles
        desteği uygular; yalnızca gerçek ön plan + keskin kenar doğrulaması geçenleri ekler.
        """
        h, w = blur_g.shape[:2]
        min_r = max(10, int(round(0.47 * MIN_COIN_DIAMETER_MM * eff_px_per_mm)))
        max_r = max(min_r + 4, int(round(0.53 * MAX_CANDIDATE_DIAMETER_MM * eff_px_per_mm)))
        min_dist = max(16.0, 0.85 * MIN_COIN_DIAMETER_MM * eff_px_per_mm)

        circles = cv2.HoughCircles(
            blur_g,
            cv2.HOUGH_GRADIENT,
            dp=1.25,
            minDist=min_dist,
            param1=75,
            param2=36,
            minRadius=min_r,
            maxRadius=max_r,
        )
        if circles is None:
            return []

        added: List[DetectedCoin] = []
        for hx, hy, hr in circles[0]:
            hx, hy, hr = float(hx), float(hy), float(hr)
            if (
                hx - hr < eff_margin
                or hx + hr >= w - eff_margin
                or hy - hr < eff_margin
                or hy + hr >= h - eff_margin
            ):
                continue

            # Banknot içine düşüyorsa atla
            ix, iy = int(round(hx)), int(round(hy))
            if 0 <= iy < h and 0 <= ix < w and banknote_excl_mask[iy, ix] > 0:
                continue

            # Zaten konturla yakalandıysa atla
            if any(math.hypot(hx - c.cx, hy - c.cy) < 0.72 * (hr + c.radius_px) for c in existing_coins):
                continue
            if any(math.hypot(hx - c.cx, hy - c.cy) < 0.72 * (hr + c.radius_px) for c in added):
                continue

            # Dış kenar gradyanı ile hizala ve doğrula
            cx, cy, r_px, rim_str = self._refine_circle_rim(
                gx,
                gy,
                hx,
                hy,
                hr,
                hr,
                is_light_bg=is_light_bg,
                color_score=color_score,
                score_thr=score_thr,
            )
            if rim_str < 10.5:
                continue

            diameter_mm = (2.0 * r_px) / eff_px_per_mm
            if not (MIN_COIN_DIAMETER_MM <= diameter_mm <= MAX_CANDIDATE_DIAMETER_MM):
                continue

            # Boş kağıt veya sahte gölge halkalarını ele: çember içinde ön plan kontrastı olmalı
            r_in = max(3, int(round(r_px * 0.65)))
            x0, x1 = max(0, int(round(cx)) - r_in), min(w, int(round(cx)) + r_in + 1)
            y0, y1 = max(0, int(round(cy)) - r_in), min(h, int(round(cy)) + r_in + 1)
            patch_cs = color_score[y0:y1, x0:x1]
            if patch_cs.size == 0 or float(np.mean(patch_cs)) < score_thr * 0.58:
                continue

            added.append(
                DetectedCoin(
                    cx=cx,
                    cy=cy,
                    radius_px=r_px,
                    diameter_mm=diameter_mm,
                    circularity=0.90,
                    rim_strength=rim_str,
                )
            )
        return added

    @staticmethod
    def _suppress_overlapping_coins(coins: List[DetectedCoin]) -> List[DetectedCoin]:
        if len(coins) <= 1:
            return coins
        ordered = sorted(coins, key=lambda c: c.rim_strength, reverse=True)
        kept: List[DetectedCoin] = []
        for cand in ordered:
            duplicate = False
            for prev in kept:
                dist = math.hypot(cand.cx - prev.cx, cand.cy - prev.cy)
                if dist < 0.65 * min(cand.radius_px, prev.radius_px):
                    duplicate = True
                    break
            if not duplicate:
                kept.append(cand)
        return kept

    def detect(
        self,
        frame_bgr: np.ndarray,
        px_per_mm: float,
        roi_margin_px: int = 10,
        is_light_background: Optional[bool] = None,
    ) -> DetectionOutput:
        """Kalibre edilmiş görüntüdeki tüm madeni paraları ve banknotları tespit eder."""
        h, w = frame_bgr.shape[:2]
        if px_per_mm <= 0.1:
            empty = np.zeros((h, w), dtype=np.uint8)
            return DetectionOutput(coins=[], banknotes=[], fg_mask=empty, edge_map=empty, dist_vis=empty)

        scale = 1.0
        max_dim = max(h, w)
        if max_dim > 1280:
            scale = 1280.0 / max_dim
            proc = cv2.resize(frame_bgr, (int(w * scale), int(h * scale)), interpolation=cv2.INTER_AREA)
            eff_px_per_mm = px_per_mm * scale
            eff_margin = int(round(roi_margin_px * scale))
        else:
            proc = frame_bgr
            eff_px_per_mm = px_per_mm
            eff_margin = roi_margin_px

        ph, pw = proc.shape[:2]
        min_coin_px = MIN_COIN_DIAMETER_MM * eff_px_per_mm
        max_coin_px = MAX_CANDIDATE_DIAMETER_MM * eff_px_per_mm
        max_obj_area_px = min(
            0.78 * ph * pw,
            2.2 * (MAX_BANKNOTE_WIDTH_MM * MAX_BANKNOTE_LENGTH_MM) * (eff_px_per_mm ** 2),
        )

        fg_mask, edges, gx, gy, color_score, score_thr, blur_g, detected_light_bg = self._build_foreground_mask(
            proc,
            min_coin_px=min_coin_px,
            max_obj_area_px=max_obj_area_px,
            roi_margin_px=eff_margin,
            is_light_background=is_light_background,
        )

        # 1. Önce büyük dikdörtgen banknotları çıkar ve madeni para maskesinden düş
        banknotes_proc, coin_fg_mask = self._extract_banknotes(fg_mask, eff_px_per_mm)

        banknote_excl_mask = np.zeros((ph, pw), dtype=np.uint8)
        for bn in banknotes_proc:
            cv2.fillConvexPoly(banknote_excl_mask, np.rint(bn.box_points).astype(np.int32), 255)

        banknotes: List[DetectedBanknote] = []
        for bn in banknotes_proc:
            banknotes.append(
                DetectedBanknote(
                    cx=bn.cx / scale,
                    cy=bn.cy / scale,
                    width_mm=bn.width_mm,
                    length_mm=bn.length_mm,
                    angle_deg=bn.angle_deg,
                    box_points=(bn.box_points / scale).astype(np.float32),
                    rectangularity=bn.rectangularity,
                )
            )

        # 2. Kalan maskeden madeni paraları tespit et
        regions, dist_vis = self._split_component_masks(coin_fg_mask, min_coin_px, max_coin_px)

        coins_proc: List[DetectedCoin] = []
        for mask, (ox, oy) in regions:
            cnts, _ = cv2.findContours(mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
            if not cnts:
                continue
            cnt = max(cnts, key=cv2.contourArea)
            area = float(cv2.contourArea(cnt))
            peri = float(cv2.arcLength(cnt, True))
            if area <= 10.0 or peri <= 1.0:
                continue

            circularity = (4.0 * math.pi * area) / (peri * peri)
            hull = cv2.convexHull(cnt)
            hull_area = float(cv2.contourArea(hull))
            solidity = area / max(hull_area, 1.0)

            if circularity < 0.52 or solidity < 0.78:
                continue

            _, _, bw, bh = cv2.boundingRect(cnt)
            aspect = max(bw, bh) / max(min(bw, bh), 1)
            if aspect > 1.42:
                continue

            dist_m = cv2.distanceTransform(mask, cv2.DIST_L2, 5)
            _, max_dist, _, max_loc = cv2.minMaxLoc(dist_m)
            cx0 = float(ox + max_loc[0])
            cy0 = float(oy + max_loc[1])
            r_inscribed = float(max_dist)
            r_area = math.sqrt(area / math.pi)

            cx, cy, r_px, rim_str = self._refine_circle_rim(
                gx,
                gy,
                cx0,
                cy0,
                r_inscribed,
                r_area,
                is_light_bg=detected_light_bg,
                color_score=color_score,
                score_thr=score_thr,
            )

            diameter_mm = (2.0 * r_px) / eff_px_per_mm
            if not (MIN_COIN_DIAMETER_MM <= diameter_mm <= MAX_CANDIDATE_DIAMETER_MM):
                continue

            if rim_str < 4.5 and circularity < 0.72:
                continue

            coins_proc.append(
                DetectedCoin(
                    cx=cx,
                    cy=cy,
                    radius_px=r_px,
                    diameter_mm=diameter_mm,
                    circularity=circularity,
                    rim_strength=rim_str,
                )
            )

        # 3. Hedefli HoughCircles tamamlayıcı (parlak/eski 1 TL'nin konturu koparsa yakalar)
        coins_proc.extend(
            self._detect_hough_backup_coins(
                blur_g=blur_g,
                gx=gx,
                gy=gy,
                color_score=color_score,
                score_thr=score_thr,
                banknote_excl_mask=banknote_excl_mask,
                existing_coins=coins_proc,
                eff_px_per_mm=eff_px_per_mm,
                eff_margin=eff_margin,
                is_light_bg=detected_light_bg,
            )
        )

        coins_proc = self._suppress_overlapping_coins(coins_proc)
        coins = [
            DetectedCoin(
                cx=c.cx / scale,
                cy=c.cy / scale,
                radius_px=c.radius_px / scale,
                diameter_mm=c.diameter_mm,
                circularity=c.circularity,
                rim_strength=c.rim_strength,
            )
            for c in coins_proc
        ]

        if scale != 1.0:
            fg_mask = cv2.resize(fg_mask, (w, h), interpolation=cv2.INTER_NEAREST)
            edges = cv2.resize(edges, (w, h), interpolation=cv2.INTER_NEAREST)
            dist_vis = cv2.resize(dist_vis, (w, h), interpolation=cv2.INTER_NEAREST)

        return DetectionOutput(
            coins=coins,
            banknotes=banknotes,
            fg_mask=fg_mask,
            edge_map=edges,
            dist_vis=dist_vis,
        )

    def detect_reference_coin_diameter_px(
        self,
        frame_bgr: np.ndarray,
        roi_margin_px: int = 12,
    ) -> Optional[Tuple[float, float, float]]:
        """
        Referans (1 TL) kalibrasyonu için px/mm bilinmeden görüntüdeki en net
        tekil dairesel madeni parayı bulur.
        """
        h, w = frame_bgr.shape[:2]
        min_dim = float(min(h, w))
        min_coin_px = max(24.0, min_dim * 0.04)
        max_coin_px = min_dim * 0.36
        max_obj_area_px = math.pi * (0.60 * max_coin_px) ** 2

        fg_mask, _, gx, gy, color_score, score_thr, _, detected_light_bg = self._build_foreground_mask(
            frame_bgr,
            min_coin_px=min_coin_px,
            max_obj_area_px=max_obj_area_px,
            roi_margin_px=roi_margin_px,
            is_light_background=None,
        )

        contours, _ = cv2.findContours(fg_mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
        best: Optional[Tuple[float, float, float, float]] = None

        for cnt in contours:
            area = float(cv2.contourArea(cnt))
            if area < math.pi * (0.45 * min_coin_px) ** 2 or area > math.pi * (0.55 * max_coin_px) ** 2:
                continue
            peri = float(cv2.arcLength(cnt, True))
            if peri <= 0:
                continue
            circ = 4.0 * math.pi * area / (peri * peri)
            if circ < 0.72:
                continue

            x, y, bw, bh = cv2.boundingRect(cnt)
            comp = np.zeros((bh + 4, bw + 4), dtype=np.uint8)
            cv2.drawContours(comp, [cnt - np.array([[[x - 2, y - 2]]])], -1, 255, thickness=cv2.FILLED)
            dist_m = cv2.distanceTransform(comp, cv2.DIST_L2, 5)
            _, max_dist, _, max_loc = cv2.minMaxLoc(dist_m)
            cx0 = float(x - 2 + max_loc[0])
            cy0 = float(y - 2 + max_loc[1])
            r_area = math.sqrt(area / math.pi)

            cx, cy, r_px, rim_str = self._refine_circle_rim(
                gx,
                gy,
                cx0,
                cy0,
                float(max_dist),
                r_area,
                is_light_bg=detected_light_bg,
                color_score=color_score,
                score_thr=score_thr,
            )
            score = circ * 50.0 + rim_str
            if best is None or score > best[0]:
                best = (score, cx, cy, 2.0 * r_px)

        if best is None:
            return None
        return best[1], best[2], best[3]


# Geriye dönük uyumluluk takma adı
CoinDetector = MoneyDetector
