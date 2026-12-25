"""
Kamera kalibrasyon modülü.

İki kalibrasyon modunu destekler:
1. A4 Modu (Önerilen): Düzlemdeki beyaz A4 kağıdının (210x297 mm) 4 köşesini
   otomatik bulur, perspektif düzeltmesi (homografi) uygular, piksel/mm
   ölçeğini tam olarak sabitler ve A4 kağıdından beyaz dengesi çıkarır.
2. Referans Modu: Sabit duran telefon/kamera için 1 TL (26.15 mm) referans
   alınarak tek seferlik piksel/mm kalibrasyonu yapar ve diske kaydeder.
"""

from __future__ import annotations

import json
import math
from dataclasses import dataclass
from pathlib import Path
from typing import Optional, Tuple

import cv2
import numpy as np

from config import (
    A4_ASPECT_RATIO,
    A4_LONG_MM,
    A4_PIXELS_PER_MM,
    A4_SHORT_MM,
    COIN_BY_CODE,
    DEFAULT_CALIBRATION_FILE,
)


@dataclass
class CalibrationResult:
    """Her kare için kalibrasyon ve çalışma alanı çıktısı."""

    mode: str                                 # "A4" veya "REFERENCE"
    calibrated: bool                          # Ölçek geçerli mi?
    px_per_mm: float                          # Piksel / milimetre oranı
    work_frame: np.ndarray                    # Para tespiti yapılacak düzeltilmiş görüntü
    quad_points: Optional[np.ndarray]         # Ham görüntüde A4 köşeleri (4x2 float32)
    status_text: str                          # Arayüz için durum mesajı
    roi_margin_px: int = 0                    # Kenardan kırpılacak güvenlik payı (px)
    is_light_background: Optional[bool] = None  # A4 modunda True
    inv_homography: Optional[np.ndarray] = None  # Warped A4 -> ham kamera dönüşüm matrisi (3x3)


def order_quad_points(pts: np.ndarray) -> np.ndarray:
    """
    4 köşe noktasını [sol-üst, sağ-üst, sağ-alt, sol-alt] sırasına dizer.
    """
    pts = np.asarray(pts, dtype=np.float32).reshape(4, 2)
    rect = np.zeros((4, 2), dtype=np.float32)

    s = pts.sum(axis=1)
    rect[0] = pts[np.argmin(s)]  # Sol-üst
    rect[2] = pts[np.argmax(s)]  # Sağ-alt

    diff = np.diff(pts, axis=1).reshape(-1)
    rect[1] = pts[np.argmin(diff)]  # Sağ-üst
    rect[3] = pts[np.argmax(diff)]  # Sol-alt
    return rect


def _quad_interior_angles_ok(quad: np.ndarray, min_deg: float = 48.0, max_deg: float = 132.0) -> bool:
    """Dörtgenin iç açılarının makul bir perspektif aralığında olduğunu doğrular."""
    for i in range(4):
        p_prev = quad[(i - 1) % 4]
        p_curr = quad[i]
        p_next = quad[(i + 1) % 4]
        v1 = p_prev - p_curr
        v2 = p_next - p_curr
        n1 = float(np.linalg.norm(v1))
        n2 = float(np.linalg.norm(v2))
        if n1 < 1e-3 or n2 < 1e-3:
            return False
        cos_a = float(np.clip(np.dot(v1, v2) / (n1 * n2), -1.0, 1.0))
        angle = math.degrees(math.acos(cos_a))
        if not (min_deg <= angle <= max_deg):
            return False
    return True


def _quad_aspect_ratio_ok(quad: np.ndarray, min_ratio: float = 1.08, max_ratio: float = 1.90) -> bool:
    """A4 kağıdının perspektif altındaki en-boy oranını kontrol eder (~1.414)."""
    top_w = float(np.linalg.norm(quad[1] - quad[0]))
    bot_w = float(np.linalg.norm(quad[2] - quad[3]))
    left_h = float(np.linalg.norm(quad[3] - quad[0]))
    right_h = float(np.linalg.norm(quad[2] - quad[1]))

    avg_w = 0.5 * (top_w + bot_w)
    avg_h = 0.5 * (left_h + right_h)
    if min(avg_w, avg_h) < 40.0:
        return False

    ratio = max(avg_w, avg_h) / min(avg_w, avg_h)
    # Karşıt kenarların aşırı çarpık olmamasını da kontrol et
    w_sym = min(top_w, bot_w) / max(top_w, bot_w)
    h_sym = min(left_h, right_h) / max(left_h, right_h)
    return (min_ratio <= ratio <= max_ratio) and (w_sym >= 0.55) and (h_sym >= 0.55)


def apply_a4_white_balance(warped_bgr: np.ndarray, margin_px: int = 18) -> np.ndarray:
    """
    A4 kağıdının kenar şeridinden kağıt rengini tahmin ederek hafif
    beyaz dengesi (White-Patch) uygular. Sıcak sarı veya soğuk ışık altında
    sarı/gümüş metal ayrımını ciddi şekilde iyileştirir.
    """
    h, w = warped_bgr.shape[:2]
    if h < 120 or w < 120:
        return warped_bgr

    # Kağıdın iç kenar şeridinden piksel örnekle (madeni paralar genelde ortadadır)
    border_mask = np.zeros((h, w), dtype=np.uint8)
    outer = max(8, margin_px)
    inner = min(outer + 26, min(h, w) // 6)
    border_mask[outer : h - outer, outer : w - outer] = 255
    border_mask[inner : h - inner, inner : w - inner] = 0

    pixels = warped_bgr[border_mask > 0]
    if pixels.size < 300:
        return warped_bgr

    # En parlak %65-%92 dilimindeki pikselleri al (kağıt üzerindeki olası gölge/parayı atla)
    lum = 0.114 * pixels[:, 0] + 0.587 * pixels[:, 1] + 0.299 * pixels[:, 2]
    lo, hi = np.percentile(lum, [60, 92])
    paper_px = pixels[(lum >= lo) & (lum <= hi)]
    if len(paper_px) < 50:
        paper_px = pixels

    med_bgr = np.median(paper_px, axis=0).astype(np.float32)
    mean_gray = float(np.mean(med_bgr))
    if mean_gray < 70.0:
        return warped_bgr

    # Aşırı renk kaymasını önlemek için kazançları [0.78, 1.28] aralığında sınırla
    gains = np.clip(mean_gray / np.maximum(med_bgr, 1.0), 0.78, 1.28)
    balanced = warped_bgr.astype(np.float32) * gains.reshape(1, 1, 3)
    return np.clip(balanced, 0, 255).astype(np.uint8)


class Calibrator:
    """A4 otomatik homografi ve 1 TL referans kalibrasyon yöneticisi."""

    def __init__(
        self,
        mode: str = "A4",
        px_per_mm_override: Optional[float] = None,
        calibration_file: str = DEFAULT_CALIBRATION_FILE,
        a4_px_per_mm: float = A4_PIXELS_PER_MM,
    ) -> None:
        self.mode: str = mode.upper() if mode.upper() in ("A4", "REFERENCE") else "A4"
        self.calibration_file: Path = Path(calibration_file)
        self.a4_px_per_mm: float = float(a4_px_per_mm)

        # A4 geçici yumuşatma durumu
        self._smooth_quad: Optional[np.ndarray] = None
        self._missed_a4_frames: int = 0
        self._max_missed_a4_frames: int = 18

        # Referans modu durumu ve A4 ince çap düzeltme katsayısı (paralaks/lens telafisi)
        self.ref_px_per_mm: Optional[float] = None
        self._ref_frame_size: Optional[Tuple[int, int]] = None
        self.a4_scale_correction: float = 1.0

        if px_per_mm_override is not None and px_per_mm_override > 0:
            self.ref_px_per_mm = float(px_per_mm_override)
            self.mode = "REFERENCE"
        else:
            self._load_reference_calibration()

    def toggle_mode(self) -> str:
        """A4 ve REFERENCE modları arasında geçiş yapar."""
        self.mode = "REFERENCE" if self.mode == "A4" else "A4"
        self._smooth_quad = None
        self._missed_a4_frames = 0
        return self.mode

    def _load_reference_calibration(self) -> None:
        if not self.calibration_file.exists():
            return
        try:
            data = json.loads(self.calibration_file.read_text(encoding="utf-8"))
            val = float(data.get("px_per_mm", 0.0))
            if val > 0.5:
                self.ref_px_per_mm = val
                w = data.get("frame_width")
                h = data.get("frame_height")
                if w and h:
                    self._ref_frame_size = (int(w), int(h))
            a4_corr = float(data.get("a4_scale_correction", 1.0))
            if 0.50 <= a4_corr <= 2.20:
                self.a4_scale_correction = a4_corr
        except Exception:
            pass

    def _persist_calibration_file(self) -> None:
        payload = {
            "px_per_mm": round(self.ref_px_per_mm, 5) if self.ref_px_per_mm else 0.0,
            "a4_scale_correction": round(self.a4_scale_correction, 5),
            "reference_coin": "1TL",
            "reference_diameter_mm": COIN_BY_CODE["1TL"].diameter_mm,
            "frame_width": self._ref_frame_size[0] if self._ref_frame_size else 0,
            "frame_height": self._ref_frame_size[1] if self._ref_frame_size else 0,
        }
        try:
            self.calibration_file.write_text(
                json.dumps(payload, indent=2, ensure_ascii=False),
                encoding="utf-8",
            )
        except OSError:
            pass

    def save_reference_calibration(self, px_per_mm: float, frame_shape: Tuple[int, ...]) -> None:
        """1 TL referans kalibrasyonunu JSON dosyasına kaydeder."""
        self.ref_px_per_mm = float(px_per_mm)
        h, w = frame_shape[:2]
        self._ref_frame_size = (w, h)
        self._persist_calibration_file()

    def calibrate_a4_with_known_coin(self, measured_diameter_mm: float, true_diameter_mm: float) -> float:
        """
        A4 / B5 defter / A5 kağıt boyutu farkı veya telefon lens paralaksından doğan
        ölçek sapmasını tek bir bilinen para (ör. 1 TL = 26.15 mm) üzerinden düzeltir.
        """
        if measured_diameter_mm <= 5.0 or true_diameter_mm <= 5.0:
            return self.a4_scale_correction
        ratio = measured_diameter_mm / true_diameter_mm
        new_corr = float(np.clip(self.a4_scale_correction * ratio, 0.50, 2.20))
        self.a4_scale_correction = new_corr
        self._persist_calibration_file()
        return new_corr

    def reset_a4_scale_correction(self) -> None:
        self.a4_scale_correction = 1.0
        self._persist_calibration_file()

    def calibrate_with_1tl_diameter_px(self, diameter_px: float, frame_shape: Tuple[int, ...]) -> float:
        """Ölçülen 1 TL çapından (piksel) px/mm oranını hesaplayıp kaydeder."""
        one_tl_mm = COIN_BY_CODE["1TL"].diameter_mm
        px_per_mm = float(diameter_px) / one_tl_mm
        self.save_reference_calibration(px_per_mm, frame_shape)
        return px_per_mm

    def _extract_best_quad(self, frame_bgr: np.ndarray) -> Optional[np.ndarray]:
        """Görüntüdeki beyaz A4 kağıdının 4 köşesini çoklu aday maskeleriyle arar."""
        h, w = frame_bgr.shape[:2]
        frame_area = float(h * w)

        # Hız ve gürültü azaltma için uzun kenarı ~640 px'e küçült
        scale = 1.0
        max_dim = max(h, w)
        if max_dim > 640:
            scale = 640.0 / max_dim
            small = cv2.resize(frame_bgr, (int(w * scale), int(h * scale)), interpolation=cv2.INTER_AREA)
        else:
            small = frame_bgr

        sh, sw = small.shape[:2]
        small_area = float(sh * sw)

        lab = cv2.cvtColor(small, cv2.COLOR_BGR2LAB)
        l_ch = lab[:, :, 0]
        hsv = cv2.cvtColor(small, cv2.COLOR_BGR2HSV)
        s_ch = hsv[:, :, 1]

        blurred_l = cv2.GaussianBlur(l_ch, (5, 5), 0)

        candidate_masks = []

        # Aday 1: Otsu parlak + düşük doygunluk (beyaz A4 için en temiz yöntem)
        otsu_val, otsu_mask = cv2.threshold(blurred_l, 0, 255, cv2.THRESH_BINARY + cv2.THRESH_OTSU)
        if otsu_val >= 80:
            low_sat = (s_ch < 85).astype(np.uint8) * 255
            m1 = cv2.bitwise_and(otsu_mask, low_sat)
            candidate_masks.append(m1)
        candidate_masks.append(otsu_mask)

        # Aday 2: Canny kenar tabanlı (dengesiz aydınlatma varsa Otsu'ya destek)
        edges = cv2.Canny(blurred_l, 45, 135)
        edges = cv2.dilate(edges, cv2.getStructuringElement(cv2.MORPH_RECT, (5, 5)), iterations=1)
        candidate_masks.append(edges)

        kernel_close = cv2.getStructuringElement(cv2.MORPH_RECT, (9, 9))
        best_quad: Optional[np.ndarray] = None
        best_score: float = -1.0

        for idx, mask in enumerate(candidate_masks):
            closed = cv2.morphologyEx(mask, cv2.MORPH_CLOSE, kernel_close)
            contours, _ = cv2.findContours(closed, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
            contours = sorted(contours, key=cv2.contourArea, reverse=True)[:5]

            for cnt in contours:
                area = cv2.contourArea(cnt)
                area_ratio = area / small_area
                if not (0.14 <= area_ratio <= 0.95):
                    continue

                peri = cv2.arcLength(cnt, True)
                if peri <= 0:
                    continue

                approx = None
                for eps in (0.02, 0.03, 0.04, 0.05, 0.015):
                    cand = cv2.approxPolyDP(cnt, eps * peri, True)
                    if len(cand) == 4:
                        approx = cand
                        break

                if approx is None or not cv2.isContourConvex(approx):
                    continue

                quad = order_quad_points(approx.reshape(4, 2))
                if not _quad_interior_angles_ok(quad):
                    continue
                if not _quad_aspect_ratio_ok(quad):
                    continue

                # Dörtgenin gerçekten konturu iyi sardığını kontrol et (rectangularity)
                quad_area = cv2.contourArea(quad)
                if quad_area <= 0:
                    continue
                fill_ratio = min(area, quad_area) / max(area, quad_area)
                if fill_ratio < 0.85:
                    continue

                # İç parlaklığı kontrol et (A4 kağıt çevresinden daha parlak olmalı)
                poly_mask = np.zeros((sh, sw), dtype=np.uint8)
                cv2.fillConvexPoly(poly_mask, quad.astype(np.int32), 255)
                inner_l = float(np.median(l_ch[poly_mask > 0]))
                outer_pixels = l_ch[poly_mask == 0]
                outer_l = float(np.median(outer_pixels)) if outer_pixels.size > 50 else 0.0
                contrast = inner_l - outer_l
                if idx < 2 and contrast < 18.0:
                    continue

                # A4 oranına yakınlık + alan + kontrast skoru
                top_w = float(np.linalg.norm(quad[1] - quad[0]))
                bot_w = float(np.linalg.norm(quad[2] - quad[3]))
                left_h = float(np.linalg.norm(quad[3] - quad[0]))
                right_h = float(np.linalg.norm(quad[2] - quad[1]))
                avg_w = 0.5 * (top_w + bot_w)
                avg_h = 0.5 * (left_h + right_h)
                aspect = max(avg_w, avg_h) / max(min(avg_w, avg_h), 1.0)
                aspect_err = abs(aspect - A4_ASPECT_RATIO)

                score = area_ratio * 2.0 + min(contrast, 80.0) / 80.0 - aspect_err * 1.2 + fill_ratio
                if score > best_score:
                    best_score = score
                    best_quad = quad / scale

            if best_quad is not None and idx == 0:
                # İlk (en güvenilir) maskede net A4 bulunduysa devam etmeye gerek yok
                break

        if best_quad is None:
            return None

        # Orijinal görüntü sınırlarına kırp ve tam çözünürlükte kenar çizgilerinden alt-piksel iyileştir
        best_quad[:, 0] = np.clip(best_quad[:, 0], 0, w - 1)
        best_quad[:, 1] = np.clip(best_quad[:, 1], 0, h - 1)
        best_quad = self._refine_quad_full_res(frame_bgr, best_quad)
        best_quad[:, 0] = np.clip(best_quad[:, 0], 0, w - 1)
        best_quad[:, 1] = np.clip(best_quad[:, 1], 0, h - 1)

        # Alanın çok küçük olmamasını teyit et
        if cv2.contourArea(best_quad) < 0.12 * frame_area:
            return None
        return best_quad

    @staticmethod
    def _refine_quad_full_res(frame_bgr: np.ndarray, quad: np.ndarray) -> np.ndarray:
        """
        Tam çözünürlüklü görüntüde A4 kağıdının 4 kenarı boyunca dışa doğru
        parlaklık düşüşü (kağıt -> koyu masa) gradyan tepe noktalarını bularak
        Huber doğru uydurma ve kesişim ile alt-piksel (<0.5 px) köşe hesabı yapar.
        """
        h, w = frame_bgr.shape[:2]
        gray = cv2.cvtColor(frame_bgr, cv2.COLOR_BGR2GRAY)
        gray_f = cv2.GaussianBlur(gray, (3, 3), 0).astype(np.float32)

        center = np.mean(quad, axis=0)
        lines: list[Tuple[float, float, float, float]] = []

        for i in range(4):
            p1 = quad[i]
            p2 = quad[(i + 1) % 4]
            edge_vec = p2 - p1
            edge_len = float(np.linalg.norm(edge_vec))
            if edge_len < 30.0:
                return quad

            # Kenarın dışa bakan birim normali
            normal = np.array([-edge_vec[1], edge_vec[0]], dtype=np.float32) / edge_len
            mid = 0.5 * (p1 + p2)
            if float(np.dot(normal, mid - center)) < 0:
                normal = -normal

            ts = np.linspace(0.14, 0.86, 36, dtype=np.float32)
            offsets = np.arange(-10.0, 10.5, 1.0, dtype=np.float32)
            pts_fit = []

            for t in ts:
                base = p1 + t * edge_vec
                xs = np.rint(base[0] + offsets * normal[0]).astype(np.int32)
                ys = np.rint(base[1] + offsets * normal[1]).astype(np.int32)
                if np.any(xs < 1) or np.any(xs >= w - 1) or np.any(ys < 1) or np.any(ys >= h - 1):
                    continue
                profile = gray_f[ys, xs]
                # İçten dışa parlaklıktan koyuluğa geçiş: profile[k] - profile[k+1]
                drop = profile[:-1] - profile[1:]
                best_k = int(np.argmax(drop))
                if drop[best_k] < 6.0:
                    continue
                off_best = 0.5 * (offsets[best_k] + offsets[best_k + 1])
                pts_fit.append(base + off_best * normal)

            if len(pts_fit) < 10:
                return quad

            pts_arr = np.asarray(pts_fit, dtype=np.float32).reshape(-1, 1, 2)
            vx, vy, x0, y0 = cv2.fitLine(pts_arr, cv2.DIST_HUBER, 0, 0.01, 0.01).ravel()
            lines.append((float(vx), float(vy), float(x0), float(y0)))

        # Komşu doğruları kesiştir -> 4 hassas köşe
        refined = np.zeros((4, 2), dtype=np.float32)
        for i in range(4):
            vx1, vy1, x1, y1 = lines[(i - 1) % 4]
            vx2, vy2, x2, y2 = lines[i]
            det = vx1 * (-vy2) - vy1 * (-vx2)
            if abs(det) < 1e-5:
                return quad
            dx = x2 - x1
            dy = y2 - y1
            t = (dx * (-vy2) - dy * (-vx2)) / det
            refined[i] = np.array([x1 + t * vx1, y1 + t * vy1], dtype=np.float32)

        # Çok aşırı kayma olduysa (ör. el kenarı bozduysa) orijinal köşeyi koru
        if float(np.max(np.linalg.norm(refined - quad, axis=1))) > 14.0:
            return quad
        if not _quad_interior_angles_ok(refined) or not _quad_aspect_ratio_ok(refined):
            return quad
        return order_quad_points(refined)

    def _warp_a4(self, frame_bgr: np.ndarray, quad: np.ndarray) -> Tuple[np.ndarray, np.ndarray]:
        """Bulunan A4 dörtgenini sabit px/mm ölçeğinde kuş bakışı dikdörtgene dönüştürür."""
        top_w = float(np.linalg.norm(quad[1] - quad[0]))
        bot_w = float(np.linalg.norm(quad[2] - quad[3]))
        left_h = float(np.linalg.norm(quad[3] - quad[0]))
        right_h = float(np.linalg.norm(quad[2] - quad[1]))

        is_landscape = (top_w + bot_w) >= (left_h + right_h)
        if is_landscape:
            dst_w = int(round(A4_LONG_MM * self.a4_px_per_mm))
            dst_h = int(round(A4_SHORT_MM * self.a4_px_per_mm))
        else:
            dst_w = int(round(A4_SHORT_MM * self.a4_px_per_mm))
            dst_h = int(round(A4_LONG_MM * self.a4_px_per_mm))

        dst_pts = np.array(
            [[0, 0], [dst_w - 1, 0], [dst_w - 1, dst_h - 1], [0, dst_h - 1]],
            dtype=np.float32,
        )
        src_pts = quad.astype(np.float32)
        M = cv2.getPerspectiveTransform(src_pts, dst_pts)
        M_inv = cv2.getPerspectiveTransform(dst_pts, src_pts)
        warped = cv2.warpPerspective(frame_bgr, M, (dst_w, dst_h), flags=cv2.INTER_LINEAR)
        return apply_a4_white_balance(warped, margin_px=16), M_inv

    def process(self, frame_bgr: np.ndarray) -> CalibrationResult:
        """Kareyi aktif kalibrasyon moduna göre işler."""
        if self.mode == "A4":
            quad = self._extract_best_quad(frame_bgr)
            if quad is not None:
                self._missed_a4_frames = 0
                if self._smooth_quad is not None:
                    max_shift = float(np.max(np.linalg.norm(quad - self._smooth_quad, axis=1)))
                    # Küçük el titremelerinde yumuşat; büyük kamera hareketinde anında güncelle
                    if max_shift < 40.0:
                        self._smooth_quad = 0.72 * self._smooth_quad + 0.28 * quad
                    else:
                        self._smooth_quad = quad.copy()
                else:
                    self._smooth_quad = quad.copy()

                warped, inv_h = self._warp_a4(frame_bgr, self._smooth_quad)
                eff_a4_px_mm = self.a4_px_per_mm * self.a4_scale_correction
                return CalibrationResult(
                    mode="A4",
                    calibrated=True,
                    px_per_mm=eff_a4_px_mm,
                    work_frame=warped,
                    quad_points=self._smooth_quad.copy(),
                    status_text=f"A4 Kilitlendi ({eff_a4_px_mm:.2f} px/mm)",
                    roi_margin_px=10,
                    is_light_background=True,
                    inv_homography=inv_h,
                )

            # A4 geçici olarak (ör. el girince) kaybolduysa son homografiyi kısa süre tut
            if self._smooth_quad is not None and self._missed_a4_frames < self._max_missed_a4_frames:
                self._missed_a4_frames += 1
                warped, inv_h = self._warp_a4(frame_bgr, self._smooth_quad)
                eff_a4_px_mm = self.a4_px_per_mm * self.a4_scale_correction
                return CalibrationResult(
                    mode="A4",
                    calibrated=True,
                    px_per_mm=eff_a4_px_mm,
                    work_frame=warped,
                    quad_points=self._smooth_quad.copy(),
                    status_text="A4 Geçiçi Hafıza (El/Gölge)",
                    roi_margin_px=10,
                    is_light_background=True,
                    inv_homography=inv_h,
                )

            self._smooth_quad = None
            return CalibrationResult(
                mode="A4",
                calibrated=False,
                px_per_mm=0.0,
                work_frame=frame_bgr.copy(),
                quad_points=None,
                status_text="Koyu zemin ustunde beyaz A4 kagit araniyor...",
                roi_margin_px=0,
                is_light_background=None,
            )

        # REFERENCE MODU (Sabit kamera)
        if self.ref_px_per_mm is not None and self.ref_px_per_mm > 0:
            effective_px_per_mm = self.ref_px_per_mm
            # Çözünürlük değiştiyse orantılı ölçekle
            if self._ref_frame_size is not None:
                ref_w, ref_h = self._ref_frame_size
                cur_h, cur_w = frame_bgr.shape[:2]
                if ref_w > 0 and cur_w != ref_w:
                    effective_px_per_mm = self.ref_px_per_mm * (cur_w / float(ref_w))

            return CalibrationResult(
                mode="REFERENCE",
                calibrated=True,
                px_per_mm=effective_px_per_mm,
                work_frame=frame_bgr.copy(),
                quad_points=None,
                status_text=f"Sabit Kalibrasyon ({effective_px_per_mm:.2f} px/mm)",
                roi_margin_px=10,
                is_light_background=None,
            )

        return CalibrationResult(
            mode="REFERENCE",
            calibrated=False,
            px_per_mm=0.0,
            work_frame=frame_bgr.copy(),
            quad_points=None,
            status_text="Duzleme tek 1 TL koyup 'C' tusuna basin",
            roi_margin_px=10,
            is_light_background=None,
        )
