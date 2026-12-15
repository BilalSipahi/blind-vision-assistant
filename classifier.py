"""
Madeni para ve banknot (kağıt para) sınıflandırma modülü (Gerçek Paradan Öğrenme Destekli).

1. Madeni Paralar (5 kr - 5 TL, eski/kararmış 1 TL ve 1 YTL dahil):
   - Birincil özellik: Kalibre edilmiş gerçek çap (mm) Gauss olabilirlik skoru
   - İkincil özellikler: CIE Lab b* iç/dış halka kontrastı + fiziksel bimetalik dikiş
     gradyanı (0.56R - 0.69R) + pirinç/gümüş sıcaklığı
   - Canlı Öğrenme (Few-Shot Prototip): Kullanıcının ekrandan dokunup öğrettiği gerçek
     paralar 'coin_profiles.json' dosyasına kaydedilir ve Gauss k-NN benzerliğiyle
     fiziksel skorla harmanlanır.

2. Banknotlar (5 TL kağıt, 10 TL, 20 TL, 50 TL, 100 TL, 200 TL):
   - Boyut özelliği: TCMB E9 resmi en (64-72 mm) ve boy (130-160 mm) Gauss skoru
   - Renk özelliği: En doygun %45 mürekkep piksellerinin dairesel HSV Hue eşleşmesi
   - Canlı Öğrenme: Öğretilen banknot profilleri de desteklenir.
"""

from __future__ import annotations

import json
import math
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

import cv2
import numpy as np

from calibration import order_quad_points
from config import (
    BANKNOTE_BY_CODE,
    BANKNOTE_COLOR_WEIGHT,
    BANKNOTE_LENGTH_SIGMA_MM,
    BANKNOTE_SPECS,
    BANKNOTE_WIDTH_SIGMA_MM,
    COIN_BY_CODE,
    COIN_SPECS,
    COLOR_WEIGHT,
    DEFAULT_PROFILES_FILE,
    DENOM_ORDER,
    DIAMETER_SIGMA_MM,
    MAX_DIAMETER_ERROR_MM,
    BanknoteSpec,
    CoinSpec,
)
from detector import DetectedBanknote, DetectedCoin


class MoneyClassifier:
    """Hem madeni paraları hem banknotları sınıflandırır; gerçek para profillerini öğrenebilir."""

    def __init__(
        self,
        diameter_sigma_mm: float = DIAMETER_SIGMA_MM,
        color_weight: float = COLOR_WEIGHT,
        max_diameter_error_mm: float = MAX_DIAMETER_ERROR_MM,
        banknote_color_weight: float = BANKNOTE_COLOR_WEIGHT,
        profiles_file: Optional[str] = DEFAULT_PROFILES_FILE,
    ) -> None:
        self.diameter_sigma_mm = float(diameter_sigma_mm)
        self.color_weight = float(color_weight)
        self.max_diameter_error_mm = float(max_diameter_error_mm)
        self.banknote_color_weight = float(banknote_color_weight)

        self.profiles_path: Optional[Path] = Path(profiles_file) if profiles_file else None
        self.coin_profiles: List[Dict[str, Any]] = []
        self.banknote_profiles: List[Dict[str, Any]] = []
        self._load_profiles()

    # ------------------------------------------------------------------
    # CANLI ÖĞRENME (FEW-SHOT PROTOTİP KAYIT / YÜKLEME)
    # ------------------------------------------------------------------
    def _load_profiles(self) -> None:
        if self.profiles_path is None or not self.profiles_path.exists():
            return
        try:
            data = json.loads(self.profiles_path.read_text(encoding="utf-8"))
            self.coin_profiles = list(data.get("coins", []))
            self.banknote_profiles = list(data.get("banknotes", []))
        except Exception:
            self.coin_profiles = []
            self.banknote_profiles = []

    def _save_profiles(self) -> None:
        if self.profiles_path is None:
            return
        payload = {
            "coins": self.coin_profiles,
            "banknotes": self.banknote_profiles,
        }
        try:
            self.profiles_path.write_text(
                json.dumps(payload, indent=2, ensure_ascii=False),
                encoding="utf-8",
            )
        except OSError:
            pass

    def get_profile_summary(self) -> Dict[str, Any]:
        """Öğretilmiş gerçek para profillerinin kupür bazlı özetini döndürür."""
        by_code: Dict[str, int] = {}
        for p in self.coin_profiles:
            code = str(p.get("code", ""))
            by_code[code] = by_code.get(code, 0) + 1
        for p in self.banknote_profiles:
            code = str(p.get("code", ""))
            by_code[code] = by_code.get(code, 0) + 1
        return {
            "total": len(self.coin_profiles) + len(self.banknote_profiles),
            "coins": len(self.coin_profiles),
            "banknotes": len(self.banknote_profiles),
            "by_code": by_code,
        }

    def teach_coin(
        self,
        code: str,
        frame_bgr: np.ndarray,
        coin: DetectedCoin,
        note: str = "",
        diameter_override_mm: Optional[float] = None,
    ) -> bool:
        """Gerçek bir madeni paranın (ör. eski 1 TL) özellik profilini kalıcı olarak öğretir."""
        if code not in COIN_BY_CODE:
            return False
        feat = self.extract_coin_color_features(frame_bgr, coin)
        saved_diam = float(diameter_override_mm) if diameter_override_mm is not None else float(coin.diameter_mm)
        entry = {
            "code": code,
            "note": note,
            "diameter_mm": round(saved_diam, 3),
            "inner_b": round(float(feat["inner_b"]), 2),
            "outer_b": round(float(feat["outer_b"]), 2),
            "delta_b": round(float(feat["delta_b"]), 2),
            "whole_b": round(float(feat["whole_b"]), 2),
            "whole_sat": round(float(feat["whole_sat"]), 2),
            "seam_strength": round(float(feat["seam_strength"]), 2),
        }
        self.coin_profiles.append(entry)
        self._save_profiles()
        return True

    def teach_banknote(self, code: str, frame_bgr: np.ndarray, banknote: DetectedBanknote, note: str = "") -> bool:
        """Gerçek bir banknotun boyut + renk profilini kalıcı olarak öğretir."""
        if code not in BANKNOTE_BY_CODE:
            return False
        feat = self.extract_banknote_color_features(frame_bgr, banknote)
        entry = {
            "code": code,
            "note": note,
            "length_mm": round(float(banknote.length_mm), 2),
            "width_mm": round(float(banknote.width_mm), 2),
            "hue_deg": round(float(feat["hue_deg"]), 2),
            "mean_sat": round(float(feat["mean_sat"]), 2),
        }
        self.banknote_profiles.append(entry)
        self._save_profiles()
        return True

    def clear_profiles(self) -> None:
        self.coin_profiles.clear()
        self.banknote_profiles.clear()
        self._save_profiles()

    # ------------------------------------------------------------------
    # MADENİ PARA SINIFLANDIRMA
    # ------------------------------------------------------------------
    @staticmethod
    def extract_coin_color_features(frame_bgr: np.ndarray, coin: DetectedCoin) -> Dict[str, float]:
        """
        Paranın iç çekirdek (0.08R - 0.50R), bimetalik dikiş bölgesi (0.56R - 0.69R)
        ve dış halka (0.70R - 0.89R) özelliklerini çıkarır.
        """
        h, w = frame_bgr.shape[:2]
        r = coin.radius_px
        pad = int(math.ceil(r)) + 2

        x0 = max(0, int(round(coin.cx)) - pad)
        y0 = max(0, int(round(coin.cy)) - pad)
        x1 = min(w, int(round(coin.cx)) + pad + 1)
        y1 = min(h, int(round(coin.cy)) + pad + 1)

        if x1 - x0 < 8 or y1 - y0 < 8 or r < 4.0:
            return {
                "inner_b": 0.0,
                "outer_b": 0.0,
                "delta_b": 0.0,
                "whole_b": 0.0,
                "whole_sat": 0.0,
                "seam_strength": 0.0,
            }

        patch_bgr = frame_bgr[y0:y1, x0:x1]
        patch_lab = cv2.cvtColor(patch_bgr, cv2.COLOR_BGR2LAB)
        patch_hsv = cv2.cvtColor(patch_bgr, cv2.COLOR_BGR2HSV)
        patch_gray = cv2.cvtColor(patch_bgr, cv2.COLOR_BGR2GRAY)

        ph, pw = patch_bgr.shape[:2]
        yy, xx = np.ogrid[:ph, :pw]
        local_cx = coin.cx - x0
        local_cy = coin.cy - y0
        dx = (xx - local_cx).astype(np.float32)
        dy = (yy - local_cy).astype(np.float32)
        dist = np.sqrt(dx * dx + dy * dy)
        r_norm = dist / max(r, 1.0)

        l_ch = patch_lab[:, :, 0]
        b_ch = patch_lab[:, :, 2].astype(np.float32) - 128.0
        s_ch = patch_hsv[:, :, 1].astype(np.float32)

        valid_lum = (l_ch >= 24) & (l_ch <= 245)

        inner_mask = (r_norm >= 0.08) & (r_norm <= 0.50) & valid_lum
        outer_mask = (r_norm >= 0.70) & (r_norm <= 0.89) & valid_lum
        whole_mask = (r_norm >= 0.08) & (r_norm <= 0.89) & valid_lum

        if np.count_nonzero(inner_mask) < 12:
            inner_mask = (r_norm >= 0.08) & (r_norm <= 0.50)
        if np.count_nonzero(outer_mask) < 12:
            outer_mask = (r_norm >= 0.70) & (r_norm <= 0.89)
        if np.count_nonzero(whole_mask) < 20:
            whole_mask = (r_norm >= 0.08) & (r_norm <= 0.89)

        inner_b = float(np.median(b_ch[inner_mask])) if np.any(inner_mask) else 0.0
        outer_b = float(np.median(b_ch[outer_mask])) if np.any(outer_mask) else 0.0
        whole_b = float(np.median(b_ch[whole_mask])) if np.any(whole_mask) else 0.0
        whole_sat = float(np.median(s_ch[whole_mask])) if np.any(whole_mask) else 0.0

        # Fiziksel bimetalik dikiş gradyanı (0.56R - 0.69R) -> kararmış eski 1 TL'de bile belirgindir
        gx = cv2.Sobel(patch_gray, cv2.CV_32F, 1, 0, ksize=3) / 4.0
        gy = cv2.Sobel(patch_gray, cv2.CV_32F, 0, 1, ksize=3) / 4.0
        safe_dist = np.maximum(dist, 1e-3)
        rad_grad = np.abs(gx * (dx / safe_dist) + gy * (dy / safe_dist))
        seam_mask = (r_norm >= 0.56) & (r_norm <= 0.69)
        seam_strength = float(np.percentile(rad_grad[seam_mask], 70)) if np.any(seam_mask) else 0.0

        return {
            "inner_b": inner_b,
            "outer_b": outer_b,
            "delta_b": outer_b - inner_b,
            "whole_b": whole_b,
            "whole_sat": whole_sat,
            "seam_strength": seam_strength,
        }

    @staticmethod
    def _coin_color_score(spec: CoinSpec, feat: Dict[str, float]) -> float:
        """
        Eski/kararmış 1 TL ve ters renkli eski 1 YTL'yi yanlışlıkla 50 kr'ye atmamak
        için yumuşak ve fiziksel dikiş destekli renk uyumluluğu hesaplar.
        """
        delta_b = feat["delta_b"]
        whole_b = feat["whole_b"]
        seam_str = feat.get("seam_strength", 0.0)

        if spec.is_bimetallic:
            aligned = spec.bimetallic_sign * delta_b
            sign_score = 0.5 + 0.5 * math.tanh(aligned / 6.0)
            seam_bonus = 0.5 + 0.5 * math.tanh((seam_str - 8.0) / 8.0)

            # Eski / kararmış 1 TL veya 2005-2008 1 YTL (ters halka renkli) için koruma:
            # renk zayıf veya ters olsa bile 1 TL'nin skorunu sıfıra indirme!
            if spec.code == "1TL":
                return max(0.42, 0.72 * sign_score + 0.28 * seam_bonus)
            return max(0.22, 0.78 * sign_score + 0.22 * seam_bonus)

        # Tek metalli paralar (5 kr, 10 kr, 25 kr)
        mono_score = math.exp(-0.5 * (delta_b / 6.5) ** 2)
        warmth_val = whole_b - 6.5
        warmth_score = 0.5 + 0.5 * math.tanh((spec.expected_warmth * warmth_val) / 6.0)
        return 0.45 * mono_score + 0.55 * warmth_score

    def _coin_prototype_score(self, code: str, diameter_mm: float, feat: Dict[str, float]) -> float:
        """Öğretilmiş gerçek para profilleriyle (k-NN) en yüksek benzerlik skorunu döndürür."""
        best_sim = 0.0
        for p in self.coin_profiles:
            if p.get("code") != code:
                continue
            d_err = (diameter_mm - float(p["diameter_mm"])) / 0.95
            db_err = (feat["delta_b"] - float(p.get("delta_b", 0.0))) / 9.0
            wb_err = (feat["whole_b"] - float(p.get("whole_b", 0.0))) / 8.5
            sat_err = (feat["whole_sat"] - float(p.get("whole_sat", 0.0))) / 38.0
            seam_err = (feat.get("seam_strength", 0.0) - float(p.get("seam_strength", 0.0))) / 14.0

            # Çap farkına en yüksek ağırlık ver (farklı kupürlerin karışmasını engeller)
            sq = 0.52 * (d_err ** 2) + 0.16 * (db_err ** 2) + 0.14 * (wb_err ** 2) + 0.10 * (sat_err ** 2) + 0.08 * (seam_err ** 2)
            sim = math.exp(-0.5 * sq)
            if sim > best_sim:
                best_sim = sim
        return best_sim

    def classify_coin(self, frame_bgr: np.ndarray, coin: DetectedCoin) -> bool:
        feat = self.extract_coin_color_features(frame_bgr, coin)
        coin.color_features = feat

        best_spec: CoinSpec | None = None
        best_score: float = -1.0

        for spec in COIN_SPECS:
            diam_err = abs(coin.diameter_mm - spec.diameter_mm)
            proto_sim = self._coin_prototype_score(spec.code, coin.diameter_mm, feat)

            # Öğretilmiş bir profil güçlü eşleşiyorsa çap toleransını genişlet (asla sessizce reddetme)
            max_err = 6.0 if proto_sim >= 0.55 else self.max_diameter_error_mm
            if diam_err > max_err:
                continue

            diam_score = math.exp(-0.5 * (diam_err / self.diameter_sigma_mm) ** 2)
            color_score = self._coin_color_score(spec, feat)
            physics_score = (1.0 - self.color_weight) * diam_score + self.color_weight * color_score

            if proto_sim > 0.0:
                total_score = max(physics_score, 0.42 * physics_score + 0.58 * proto_sim)
            else:
                total_score = physics_score

            if total_score > best_score:
                best_score = total_score
                best_spec = spec

        if best_spec is None or best_score < 0.42:
            coin.code = "UNKNOWN"
            coin.label = "?"
            coin.value_tl = 0.0
            coin.confidence = max(0.0, best_score)
            return False

        coin.code = best_spec.code
        coin.label = best_spec.label
        coin.value_tl = best_spec.value_tl
        coin.confidence = best_score
        return True

    # ------------------------------------------------------------------
    # BANKNOT (KAĞIT PARA) SINIFLANDIRMA
    # ------------------------------------------------------------------
    @staticmethod
    def _warp_banknote_patch(frame_bgr: np.ndarray, box_points: np.ndarray) -> Optional[np.ndarray]:
        quad = order_quad_points(box_points)
        top_w = float(np.linalg.norm(quad[1] - quad[0]))
        left_h = float(np.linalg.norm(quad[3] - quad[0]))

        if top_w >= left_h:
            dst = np.array([[0, 0], [239, 0], [239, 111], [0, 111]], dtype=np.float32)
        else:
            dst = np.array([[0, 111], [0, 0], [239, 0], [239, 111]], dtype=np.float32)

        M = cv2.getPerspectiveTransform(quad.astype(np.float32), dst)
        patch = cv2.warpPerspective(frame_bgr, M, (240, 112), flags=cv2.INTER_LINEAR)
        return patch[11:101, 24:216]

    @classmethod
    def extract_banknote_color_features(
        cls,
        frame_bgr: np.ndarray,
        banknote: DetectedBanknote,
    ) -> Dict[str, float]:
        interior = cls._warp_banknote_patch(frame_bgr, banknote.box_points)
        if interior is None or interior.size == 0:
            return {"hue_deg": 0.0, "hue_conc": 0.0, "mean_sat": 0.0}

        hsv = cv2.cvtColor(interior, cv2.COLOR_BGR2HSV)
        h_ch = hsv[:, :, 0].astype(np.float32)
        s_ch = hsv[:, :, 1].astype(np.float32)
        v_ch = hsv[:, :, 2].astype(np.float32)

        valid = (v_ch >= 42.0) & (v_ch <= 246.0) & (s_ch >= 20.0)
        if np.count_nonzero(valid) < 40:
            valid = (v_ch >= 25.0) & (v_ch <= 250.0)

        h_vals = h_ch[valid]
        s_vals = s_ch[valid]
        if h_vals.size == 0:
            return {"hue_deg": 0.0, "hue_conc": 0.0, "mean_sat": 0.0}

        s_thr = float(np.percentile(s_vals, 55))
        top_mask = s_vals >= max(s_thr, 1.0)
        h_top = h_vals[top_mask]
        s_top = s_vals[top_mask]

        rad = h_top * (2.0 * math.pi / 180.0)
        weights = np.maximum(s_top, 1.0)
        sin_m = float(np.sum(weights * np.sin(rad)))
        cos_m = float(np.sum(weights * np.cos(rad)))
        w_sum = float(np.sum(weights))

        hue_deg = (math.degrees(math.atan2(sin_m, cos_m)) + 360.0) % 360.0
        hue_conc = math.hypot(sin_m, cos_m) / max(w_sum, 1.0)
        mean_sat = float(np.mean(s_top))

        return {"hue_deg": hue_deg, "hue_conc": hue_conc, "mean_sat": mean_sat}

    @staticmethod
    def _circular_hue_diff_deg(h1: float, h2: float) -> float:
        d = abs(h1 - h2) % 360.0
        return min(d, 360.0 - d)

    def _banknote_prototype_score(self, code: str, banknote: DetectedBanknote, feat: Dict[str, float]) -> float:
        best_sim = 0.0
        for p in self.banknote_profiles:
            if p.get("code") != code:
                continue
            l_err = (banknote.length_mm - float(p["length_mm"])) / 6.0
            w_err = (banknote.width_mm - float(p["width_mm"])) / 4.5
            h_err = self._circular_hue_diff_deg(feat["hue_deg"], float(p.get("hue_deg", 0.0))) / 24.0
            sq = 0.35 * (l_err ** 2) + 0.20 * (w_err ** 2) + 0.45 * (h_err ** 2)
            sim = math.exp(-0.5 * sq)
            if sim > best_sim:
                best_sim = sim
        return best_sim

    def classify_banknote(self, frame_bgr: np.ndarray, banknote: DetectedBanknote) -> bool:
        feat = self.extract_banknote_color_features(frame_bgr, banknote)
        banknote.color_features = feat

        hue_deg = feat["hue_deg"]
        hue_conc = feat["hue_conc"]
        mean_sat = feat["mean_sat"]
        color_reliable = (mean_sat >= 22.0) and (hue_conc >= 0.25)

        best_spec: BanknoteSpec | None = None
        best_score: float = -1.0

        for spec in BANKNOTE_SPECS:
            len_err = abs(banknote.length_mm - spec.length_mm)
            wid_err = abs(banknote.width_mm - spec.width_mm)
            if len_err > 18.0 or wid_err > 12.0:
                continue

            size_score = math.exp(
                -0.5 * (
                    (len_err / BANKNOTE_LENGTH_SIGMA_MM) ** 2
                    + (wid_err / BANKNOTE_WIDTH_SIGMA_MM) ** 2
                )
            )

            if color_reliable:
                hue_diff = self._circular_hue_diff_deg(hue_deg, spec.hue_deg)
                color_score = math.exp(-0.5 * (hue_diff / spec.hue_sigma_deg) ** 2)
                w_col = self.banknote_color_weight
            else:
                color_score = 0.5
                w_col = 0.15

            physics_score = (1.0 - w_col) * size_score + w_col * color_score
            proto_sim = self._banknote_prototype_score(spec.code, banknote, feat)
            total_score = max(physics_score, 0.45 * physics_score + 0.55 * proto_sim) if proto_sim > 0 else physics_score

            if total_score > best_score:
                best_score = total_score
                best_spec = spec

        if best_spec is None or best_score < 0.45:
            banknote.code = "UNKNOWN"
            banknote.label = "?"
            banknote.value_tl = 0.0
            banknote.confidence = max(0.0, best_score)
            return False

        banknote.code = best_spec.code
        banknote.label = best_spec.label
        banknote.value_tl = best_spec.value_tl
        banknote.confidence = best_score
        return True

    # ------------------------------------------------------------------
    # TOPLU SINIFLANDIRMA VE ÖZET
    # ------------------------------------------------------------------
    def classify_all(
        self,
        frame_bgr: np.ndarray,
        coins: List[DetectedCoin],
        banknotes: List[DetectedBanknote] | None = None,
    ) -> Tuple[List[DetectedCoin], List[DetectedBanknote]]:
        valid_coins = [c for c in coins if self.classify_coin(frame_bgr, c)]
        valid_notes = [b for b in (banknotes or []) if self.classify_banknote(frame_bgr, b)]
        return valid_coins, valid_notes

    @staticmethod
    def summarize(
        coins: List[DetectedCoin],
        banknotes: List[DetectedBanknote] | None = None,
    ) -> Tuple[Dict[str, int], float]:
        counts: Dict[str, int] = {code: 0 for code in DENOM_ORDER}
        total_kurus = 0

        for coin in coins:
            if coin.code in counts:
                counts[coin.code] += 1
                total_kurus += int(round(coin.value_tl * 100))

        for note in banknotes or []:
            if note.code in counts:
                counts[note.code] += 1
                total_kurus += int(round(note.value_tl * 100))

        return counts, total_kurus / 100.0


# Geriye dönük uyumluluk takma adı
CoinClassifier = MoneyClassifier
