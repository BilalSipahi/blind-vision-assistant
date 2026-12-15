"""
YOLOv8 Madeni Para Çıktıları İçin İkinci Aşama '1 TL' vs 'Demir 5 TL' Ayrıştırıcı.

Neden gerekli?
- Hazır madeni para YOLOv8 modeli Ağustos 2023'te eğitildiği için 5 sınıflıdır
  (5 kr, 10 kr, 25 kr, 50 kr, 1 TL) ve sonradan tedavüle giren demir 5 TL'yi
  benzer bimetalik görünümü nedeniyle '1 TL' kutusu olarak algılar.

Bu modül YOLO'nun bulduğu '1 TL' kutularını iki katmanla '1 TL' veya '5 TL' olarak ayırır:
1. Bağıl Alt-Piksel Çap Oranı (Sıfır eğitim): Aynı karede 50 kr, 25 kr, 10 kr, 5 kr
   veya başka bir 1 TL varsa kutu içi gradyan çember çapından gerçek boyut oranını
   hesaplar (28.15 mm / 26.15 mm = 1.0765; 28.15 / 23.85 = 1.180).
2. Görsel Desen Eşleştirme (Tek başına duran demir 5 TL dahil): CLAHE + dönme/ölçekten
   bağımsız SIFT anahtar nokta eşleşmesi (Selçuklu yıldızı & '5' kabartması) +
   dönmeden bağımsız Polar-FFT radyal profil benzerliği. Kullanıcının 1 dokunuşla
   öğrettiği örnekler `models/coin_5tl_refs.npz` dosyasında kalıcı saklanır.
"""

from __future__ import annotations

import json
import math
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

import cv2
import numpy as np

from classifier import MoneyClassifier
from config import COIN_BY_CODE, COIN_SPECS
from detector import DetectedCoin

BASE_DIR = Path(__file__).resolve().parent
DEFAULT_REFS_DIR = BASE_DIR / "models" / "coin_5tl_refs"

DIAM_1TL = COIN_BY_CODE["1TL"].diameter_mm  # 26.15 mm
DIAM_5TL = COIN_BY_CODE["5TL"].diameter_mm  # 28.15 mm


def _measure_crop_exact_radius(frame_bgr: np.ndarray, coin: DetectedCoin) -> float:
    """
    YOLO kutusunun içindeki madeni paranın gerçek dış çember yarıçapını (piksel)
    radyal Scharr gradyan halkası üzerinde alt-piksel hassasiyetinde ölçer.
    Ham YOLO kutu genişliğindeki %3-5 titremeyi giderir.
    """
    h, w = frame_bgr.shape[:2]
    r0 = max(8.0, float(coin.radius_px))
    pad = int(math.ceil(r0 * 1.35)) + 4
    x0 = max(0, int(round(coin.cx)) - pad)
    y0 = max(0, int(round(coin.cy)) - pad)
    x1 = min(w, int(round(coin.cx)) + pad + 1)
    y1 = min(h, int(round(coin.cy)) + pad + 1)

    if x1 - x0 < 20 or y1 - y0 < 20:
        return r0

    patch = frame_bgr[y0:y1, x0:x1]
    gray = cv2.GaussianBlur(cv2.cvtColor(patch, cv2.COLOR_BGR2GRAY), (3, 3), 0)
    gx = cv2.Scharr(gray, cv2.CV_32F, 1, 0) / 16.0
    gy = cv2.Scharr(gray, cv2.CV_32F, 0, 1) / 16.0
    ph, pw = gray.shape[:2]

    lcx = coin.cx - x0
    lcy = coin.cy - y0

    angles = np.linspace(0.0, 2.0 * math.pi, 48, endpoint=False, dtype=np.float32)
    cos_a = np.cos(angles)
    sin_a = np.sin(angles)

    r_min = max(6.0, r0 * 0.91)
    r_max = min(min(ph, pw) * 0.48, r0 * 1.14)
    if r_max <= r_min + 0.5:
        return r0

    radii = np.arange(r_min, r_max + 0.1, 0.5, dtype=np.float32)
    best_r = r0
    best_sc = -1.0

    for dy in (-2.0, 0.0, 2.0):
        for dx in (-2.0, 0.0, 2.0):
            xs = np.rint(lcx + dx + radii[:, None] * cos_a[None, :]).astype(np.int32)
            ys = np.rint(lcy + dy + radii[:, None] * sin_a[None, :]).astype(np.int32)
            valid = (xs >= 1) & (xs < pw - 1) & (ys >= 1) & (ys < ph - 1)
            xs_c = np.clip(xs, 1, pw - 2)
            ys_c = np.clip(ys, 1, ph - 2)

            norm_g = np.abs(gx[ys_c, xs_c] * cos_a[None, :] + gy[ys_c, xs_c] * sin_a[None, :])
            norm_g = np.where(valid, norm_g, 0.0)
            sorted_g = np.sort(norm_g, axis=1)
            scores = np.mean(sorted_g[:, 12:40], axis=1)
            i_best = int(np.argmax(scores))
            if float(scores[i_best]) > best_sc:
                best_sc = float(scores[i_best])
                best_r = float(radii[i_best])

    return best_r if best_sc >= 4.0 else r0


def _extract_normalized_coin_crop(frame_bgr: np.ndarray, coin: DetectedCoin, size: int = 160) -> Optional[np.ndarray]:
    """Parayı merkezleyip sabit 160x160 dairesel maskeli yama olarak kırpar."""
    h, w = frame_bgr.shape[:2]
    r = max(10.0, float(coin.radius_px))
    pad = int(math.ceil(r * 1.06))
    x0 = int(round(coin.cx)) - pad
    y0 = int(round(coin.cy)) - pad
    x1 = int(round(coin.cx)) + pad
    y1 = int(round(coin.cy)) + pad

    # Sınır dışı taşma varsa yansıtmalı/sabit dolguyla kare yap
    src_x0, src_y0 = max(0, x0), max(0, y0)
    src_x1, src_y1 = min(w, x1), min(h, y1)
    if src_x1 - src_x0 < 16 or src_y1 - src_y0 < 16:
        return None

    crop = frame_bgr[src_y0:src_y1, src_x0:src_x1]
    top = src_y0 - y0
    bot = y1 - src_y1
    left = src_x0 - x0
    right = x1 - src_x1
    if top or bot or left or right:
        crop = cv2.copyMakeBorder(crop, top, bot, left, right, cv2.BORDER_REPLICATE)

    resized = cv2.resize(crop, (size, size), interpolation=cv2.INTER_AREA)
    return resized


def _compute_polar_signature(crop_bgr: np.ndarray) -> np.ndarray:
    """
    Dönmeden %100 bağımsız Polar Radyal Profil + Açısal FFT büyüklüğü vektörü.
    Demir 5 TL'nin 8 köşeli Selçuklu yıldızı ve iç/dış halka oranları açısal
    frekanslarda belirgin bir imza oluşturur.
    """
    sz = crop_bgr.shape[0]
    center = (sz / 2.0, sz / 2.0)
    max_r = sz * 0.47

    gray = cv2.cvtColor(crop_bgr, cv2.COLOR_BGR2GRAY)
    clahe = cv2.createCLAHE(clipLimit=2.5, tileGridSize=(6, 6))
    gray_eq = clahe.apply(gray).astype(np.float32)

    lab = cv2.cvtColor(crop_bgr, cv2.COLOR_BGR2LAB).astype(np.float32)
    b_ch = lab[:, :, 2] - 128.0

    # Polar düzleme aç (64 açı x 48 yarıçap)
    polar_g = cv2.warpPolar(gray_eq, (48, 64), center, max_r, cv2.WARP_POLAR_LINEAR)
    polar_b = cv2.warpPolar(b_ch, (48, 64), center, max_r, cv2.WARP_POLAR_LINEAR)

    # 1. Radyal parlaklık ortalaması ve standart sapması (16 halka)
    g_rings = polar_g.reshape(64, 16, 3).mean(axis=2)
    rad_mean = g_rings.mean(axis=0)
    rad_std = g_rings.std(axis=0)
    rad_mean = (rad_mean - rad_mean.mean()) / (rad_mean.std() + 1e-5)
    rad_std = rad_std / (np.linalg.norm(rad_std) + 1e-5)

    # 2. Radyal sarılık (Lab b*) profili (12 halka — bimetalik halka genişliği)
    b_rings = polar_b.reshape(64, 12, 4).mean(axis=(0, 2))
    b_rings = (b_rings - b_rings.mean()) / (b_rings.std() + 1e-5)

    # 3. Açısal FFT büyüklüğü (dönmeden bağımsız harmoni spektrumu: 8 köşeli yıldız vb.)
    fft_mag = np.abs(np.fft.rfft(g_rings, axis=0))[1:13, :]  # frekans 1..12
    # İç çekirdek (0..8) ve dış halka (9..15) harmoni toplamı
    inner_fft = fft_mag[:, 1:9].mean(axis=1)
    outer_fft = fft_mag[:, 9:15].mean(axis=1)
    inner_fft = inner_fft / (np.linalg.norm(inner_fft) + 1e-5)
    outer_fft = outer_fft / (np.linalg.norm(outer_fft) + 1e-5)

    vec = np.concatenate([rad_mean * 0.4, rad_std * 0.6, b_rings * 0.5, inner_fft * 0.8, outer_fft * 1.0]).astype(np.float32)
    norm = float(np.linalg.norm(vec))
    return vec / max(norm, 1e-6)


class Coin5TLRefiner:
    """
    YOLO'nun '1 TL' olarak yakaladığı kutular içinden demir '5 TL' olanları
    hem bağıl çap oranıyla hem de SIFT + Polar-FFT görsel eşleştirmeyle ayırır.
    """

    def __init__(self, refs_dir: Path = DEFAULT_REFS_DIR) -> None:
        self.refs_dir = Path(refs_dir)
        self._sift = cv2.SIFT_create(nfeatures=240, contrastThreshold=0.025, edgeThreshold=12)
        self._bf = cv2.BFMatcher(cv2.NORM_L2)
        self._refs: List[Dict[str, Any]] = []  # {code, sift_des, polar_vec, note}
        self._load_refs()

    def _meta_path(self) -> Path:
        return self.refs_dir / "index.json"

    def _load_refs(self) -> None:
        self._refs = []
        meta_p = self._meta_path()
        if not meta_p.exists():
            return
        try:
            items = json.loads(meta_p.read_text(encoding="utf-8"))
            for item in items:
                npz_p = self.refs_dir / item["file"]
                if not npz_p.exists():
                    continue
                data = np.load(npz_p)
                sift_des = data["sift_des"] if "sift_des" in data and data["sift_des"].size > 0 else None
                polar_vec = data["polar_vec"].astype(np.float32)
                self._refs.append({
                    "code": str(item["code"]),
                    "file": str(item["file"]),
                    "note": str(item.get("note", "")),
                    "sift_des": sift_des,
                    "polar_vec": polar_vec,
                })
        except Exception:
            self._refs = []

    def _save_index(self) -> None:
        self.refs_dir.mkdir(parents=True, exist_ok=True)
        meta = [{"code": r["code"], "file": r["file"], "note": r["note"]} for r in self._refs]
        self._meta_path().write_text(json.dumps(meta, indent=2, ensure_ascii=False), encoding="utf-8")

    def get_summary(self) -> Dict[str, Any]:
        c_5tl = sum(1 for r in self._refs if r["code"] == "5TL")
        c_1tl = sum(1 for r in self._refs if r["code"] == "1TL")
        return {
            "total": len(self._refs),
            "5TL": c_5tl,
            "1TL": c_1tl,
        }

    def _extract_visual_features(self, frame_bgr: np.ndarray, coin: DetectedCoin) -> Tuple[Optional[np.ndarray], Optional[np.ndarray]]:
        crop = _extract_normalized_coin_crop(frame_bgr, coin, size=160)
        if crop is None:
            return None, None

        gray = cv2.cvtColor(crop, cv2.COLOR_BGR2GRAY)
        clahe = cv2.createCLAHE(clipLimit=2.5, tileGridSize=(6, 6))
        gray_eq = clahe.apply(gray)

        # Dairesel maske (köşelerdeki arka plan/masa dokusu SIFT'i kirletmesin)
        mask = np.zeros((160, 160), dtype=np.uint8)
        cv2.circle(mask, (80, 80), 74, 255, -1)

        _, des = self._sift.detectAndCompute(gray_eq, mask)
        polar_vec = _compute_polar_signature(crop)
        return des, polar_vec

    def teach_sample(self, code: str, frame_bgr: np.ndarray, coin: DetectedCoin, note: str = "") -> Tuple[bool, str]:
        """Gerçek bir '5TL' (demir) veya '1TL' örneğinin SIFT + Polar desenini kaydeder."""
        if code not in ("5TL", "1TL"):
            return False, "Yalnizca 5TL (demir) veya 1TL ogretilebilir"

        des, polar_vec = self._extract_visual_features(frame_bgr, coin)
        if polar_vec is None:
            return False, "Para goruntusu cok kucuk veya bulanik"

        self.refs_dir.mkdir(parents=True, exist_ok=True)
        idx = len(self._refs) + 1
        fname = f"ref_{code}_{idx:03d}.npz"
        save_des = des if des is not None else np.zeros((0, 128), dtype=np.float32)
        np.savez_compressed(self.refs_dir / fname, sift_des=save_des, polar_vec=polar_vec)

        self._refs.append({
            "code": code,
            "file": fname,
            "note": note,
            "sift_des": des,
            "polar_vec": polar_vec,
        })
        self._save_index()
        s = self.get_summary()
        kp_n = 0 if des is None else len(des)
        lbl = "Demir 5 TL" if code == "5TL" else "1 TL"
        return True, f"{lbl} deseni ogretildi ({kp_n} SIFT noktasi | 5TL:{s['5TL']}, 1TL:{s['1TL']})"

    def clear_refs(self) -> None:
        if self.refs_dir.exists():
            for p in self.refs_dir.glob("*.npz"):
                try:
                    p.unlink()
                except OSError:
                    pass
            try:
                self._meta_path().unlink()
            except OSError:
                pass
        self._refs.clear()

    def _visual_vote(self, frame_bgr: np.ndarray, coin: DetectedCoin) -> Tuple[float, float]:
        """
        Öğretilmiş SIFT + Polar örneklerine göre (score_5tl, score_1tl) döndürür.
        Referans yoksa (0.0, 0.0) döner.
        """
        if not self._refs:
            return 0.0, 0.0

        des, polar_vec = self._extract_visual_features(frame_bgr, coin)
        if polar_vec is None:
            return 0.0, 0.0

        best_5tl = 0.0
        best_1tl = 0.0

        for ref in self._refs:
            # 1. Polar-FFT kosinüs benzerliği [-1..1] -> [0..1]
            cos_sim = float(np.clip(np.dot(polar_vec, ref["polar_vec"]), 0.0, 1.0))

            # 2. SIFT Lowe oran testi eşleşme sayısı (en güçlü desen ayrıştırıcı)
            sift_score = 0.0
            ref_des = ref["sift_des"]
            if des is not None and ref_des is not None and len(des) >= 6 and len(ref_des) >= 6:
                try:
                    matches = self._bf.knnMatch(des, ref_des, k=2)
                    good = 0
                    for pair in matches:
                        if len(pair) == 2 and pair[0].distance < 0.74 * pair[1].distance:
                            good += 1
                    # SIFT eşleşme oranını (match ratio) kullan -> dairesel ortak kenarlar skoru doyurmaz
                    denom = max(12.0, 0.35 * min(len(des), len(ref_des)))
                    sift_score = min(1.0, good / denom)
                except cv2.error:
                    sift_score = 0.0

            combined = 0.68 * sift_score + 0.32 * cos_sim if sift_score > 0.0 else 0.45 * cos_sim
            if ref["code"] == "5TL":
                best_5tl = max(best_5tl, combined)
            else:
                best_1tl = max(best_1tl, combined)

        return best_5tl, best_1tl

    @staticmethod
    def _metallurgy_family(feat: Dict[str, float]) -> Optional[str]:
        """
        Yüksek çözünürlüklü madeni para kırpmasından mesafeden %100 bağımsız
        fiziksel metal/bimetalik halka ailesini belirler:
        - 'bimetallic_gold_out': Dış sarı / iç gümüş -> 1 TL veya 5 TL
        - 'bimetallic_silver_out': Dış gümüş / iç sarı -> kesin 50 kr
        - 'mono_silver': Tek renk gümüş -> 25 kr
        - 'mono_brass': Tek renk pirinç/sarı -> 5 kr veya 10 kr
        """
        delta_b = feat.get("delta_b", 0.0)
        outer_b = feat.get("outer_b", 0.0)
        inner_b = feat.get("inner_b", 0.0)
        whole_b = feat.get("whole_b", 0.0)
        whole_sat = feat.get("whole_sat", 0.0)

        if delta_b >= 6.0 and outer_b >= 8.0 and inner_b <= 6.5:
            return "bimetallic_gold_out"
        if delta_b <= -6.0 and inner_b >= 8.0 and outer_b <= 6.5:
            return "bimetallic_silver_out"
        if abs(delta_b) <= 4.0 and whole_b <= 4.5 and whole_sat <= 45.0:
            return "mono_silver"
        if whole_b >= 14.0 and whole_sat >= 60.0 and inner_b >= 10.0 and outer_b >= 7.0:
            return "mono_brass"
        return None

    def refine_scale_invariant(
        self,
        frame_bgr: np.ndarray,
        coins: List[DetectedCoin],
        has_stage2_cls: bool = False,
    ) -> List[DetectedCoin]:
        """
        Aşama-2 Mesafeden Bağımsız Madeni Para Doğrulayıcı (Yüksek Çözünürlüklü Kırpma Üzerinden):
        1. Her kutunun içindeki gerçek alt-piksel metal çember yarıçapını ölçer.
        2. Orijinal yüksek çözünürlüklü kareden CIE Lab bimetalik halka (dış-iç sarılık farkı)
           ve pirinç/gümüş profilini çıkarır (kameradan uzaklık ne olursa olsun değişmez!).
        3. Fiziksel metal ailesi ile çelişen uzak-mesafe YOLO hatalarını düzeltir (ör. uzakta
           5 kr sanılan 1 TL veya 50 kr'yi kurtarır).
        4. Çapa (anchor) paralardan anlık `px/mm` ölçeği çıkarıp aynı karedeki tüm paraların
           gerçek milimetre çaplarını hesaplayarak aynı renkli kupürleri (5kr/10kr, 1TL/5TL)
           mesafeden bağımsız ayırır.
        """
        if not coins:
            return coins

        # 1. Orijinal kareden her madeni paranın kesin alt-piksel yarıçapı ve Lab renk fiziği
        exact_radii: List[float] = []
        exact_diams_px: List[float] = []
        feats: List[Dict[str, float]] = []
        families: List[Optional[str]] = []

        for c in coins:
            r_exact = _measure_crop_exact_radius(frame_bgr, c)
            exact_radii.append(r_exact)
            exact_diams_px.append(2.0 * r_exact)
            probe_coin = DetectedCoin(
                cx=c.cx,
                cy=c.cy,
                radius_px=r_exact,
                diameter_mm=c.diameter_mm,
                circularity=c.circularity,
                rim_strength=c.rim_strength,
            )
            feat = MoneyClassifier.extract_coin_color_features(frame_bgr, probe_coin)
            feats.append(feat)
            families.append(self._metallurgy_family(feat))

        # 2. Fiziksel metal/bimetalik ailesi çok netse ve Aşama-2 özel sınıflandırıcı yoksa
        #    uzak mesafede yanlış sınıfa kayan YOLO tahminlerini kendi fiziksel ailesine çek
        if not has_stage2_cls:
            for i, c in enumerate(coins):
                fam = families[i]
                if fam is None:
                    continue
                if fam == "bimetallic_silver_out" and c.code != "50kr":
                    # Dış gümüş / iç sarı yalnızca 50 kr'dir (eski ters 1 YTL hariç - çapla ayrılır)
                    if c.confidence < 0.90:
                        spec = COIN_BY_CODE["50kr"]
                        c.code, c.label, c.value_tl = spec.code, spec.label, spec.value_tl
                        c.color_features["stage2_metal"] = 1.0
                elif fam == "bimetallic_gold_out" and c.code not in ("1TL", "5TL"):
                    if c.confidence < 0.90:
                        spec = COIN_BY_CODE["1TL"]
                        c.code, c.label, c.value_tl = spec.code, spec.label, spec.value_tl
                        c.color_features["stage2_metal"] = 1.0
                elif fam == "mono_silver" and c.code != "25kr":
                    # Tek renk gümüş yalnızca 25 kr'dir
                    if c.confidence < 0.88:
                        spec = COIN_BY_CODE["25kr"]
                        c.code, c.label, c.value_tl = spec.code, spec.label, spec.value_tl
                        c.color_features["stage2_metal"] = 1.0
                elif fam == "mono_brass" and c.code not in ("5kr", "10kr"):
                    if c.confidence < 0.85:
                        spec = COIN_BY_CODE["10kr"]
                        c.code, c.label, c.value_tl = spec.code, spec.label, spec.value_tl
                        c.color_features["stage2_metal"] = 1.0

        # 3. Fiziksel olarak kesinleşmiş veya yüksek güvenli çapa paralardan anlık px/mm ölçeği çıkar
        scale_votes: List[float] = []
        for i, c in enumerate(coins):
            fam = families[i]
            if c.code == "50kr" and (fam == "bimetallic_silver_out" or c.confidence >= 0.72):
                scale_votes.append(exact_diams_px[i] / COIN_BY_CODE["50kr"].diameter_mm)
            elif c.code == "25kr" and (fam == "mono_silver" or c.confidence >= 0.72):
                scale_votes.append(exact_diams_px[i] / COIN_BY_CODE["25kr"].diameter_mm)
            elif c.code == "1TL" and (fam == "bimetallic_gold_out" and c.confidence >= 0.78):
                scale_votes.append(exact_diams_px[i] / COIN_BY_CODE["1TL"].diameter_mm)

        frame_px_per_mm: Optional[float] = float(np.median(scale_votes)) if scale_votes else None

        # 4. Anlık ölçek biliniyorsa her paranın gerçek mm çapını ölçüp aynı ailedeki
        #    (veya kararsız) kupürleri kesinleştir (ör. 5kr 17.5mm vs 10kr 18.5mm vs 25kr 20.5mm)
        if frame_px_per_mm is not None and frame_px_per_mm > 0.5:
            family_allowed = {
                "bimetallic_gold_out": ("1TL", "5TL"),
                "bimetallic_silver_out": ("50kr", "1TL"),
                "mono_silver": ("25kr",),
                "mono_brass": ("5kr", "10kr"),
            }
            for i, c in enumerate(coins):
                est_mm = exact_diams_px[i] / frame_px_per_mm
                c.diameter_mm = round(est_mm, 2)
                if has_stage2_cls and c.confidence >= 0.80:
                    continue
                fam = families[i]
                allowed = family_allowed.get(fam, tuple(s.code for s in COIN_SPECS)) if fam else tuple(s.code for s in COIN_SPECS)
                # En yakın gerçek Darphane çapını bul (1TL vs 5TL son kararı refine() verir)
                best_code = c.code
                best_err = 999.0
                for cand_code in allowed:
                    err = abs(est_mm - COIN_BY_CODE[cand_code].diameter_mm)
                    if err < best_err:
                        best_err = err
                        best_code = cand_code
                if best_code != c.code and best_err <= 0.85:
                    # 1TL <-> 5TL geçişini aşağıdaki SIFT/Polar destekli refine() metoduna bırak
                    if {c.code, best_code} != {"1TL", "5TL"}:
                        spec = COIN_BY_CODE[best_code]
                        c.code, c.label, c.value_tl = spec.code, spec.label, spec.value_tl
                        c.color_features["stage2_ratio"] = round(est_mm, 2)

        # 5. İkinci aşama: 1 TL vs Demir 5 TL ayrıştırması (bağıl çap + SIFT/Polar-FFT)
        return self.refine(frame_bgr, coins)

    def refine(self, frame_bgr: np.ndarray, coins: List[DetectedCoin]) -> List[DetectedCoin]:
        """
        YOLO'nun '1TL' olarak etiketlediği paraları (ve gerekirse mevcut '5TL'leri)
        bağıl çap oranı + SIFT/Polar görsel eşleştirme ile günceller.
        """
        cand_indices = [i for i, c in enumerate(coins) if c.code in ("1TL", "5TL")]
        if not cand_indices:
            return coins

        # Her madeni para için kutu içi alt-piksel çember çapını ölç
        exact_diams_px: List[float] = [2.0 * _measure_crop_exact_radius(frame_bgr, c) for c in coins]

        # 1. Karedeki diğer madeni paralardan (50 kr, 25 kr, 10 kr, 5 kr) anlık px/mm ölçeği çıkar
        scale_votes: List[float] = []
        for idx, c in enumerate(coins):
            if c.code in ("50kr", "25kr", "10kr", "5kr") and c.confidence >= 0.52:
                spec = COIN_BY_CODE[c.code]
                scale_votes.append(exact_diams_px[idx] / spec.diameter_mm)
        frame_px_per_mm: Optional[float] = float(np.median(scale_votes)) if scale_votes else None

        # 2. Aynı karede birden fazla 1TL/5TL adayı varsa en küçük adaya göre bağıl oran (28.15/26.15 = 1.0765)
        cand_diams = [exact_diams_px[i] for i in cand_indices]
        min_cand_diam = min(cand_diams) if len(cand_diams) >= 2 else 0.0

        has_5tl_refs = any(r["code"] == "5TL" for r in self._refs)
        has_1tl_refs = any(r["code"] == "1TL" for r in self._refs)

        for i in cand_indices:
            c = coins[i]
            d_px = exact_diams_px[i]

            # A) Bağıl boyut puanı (pozitif -> 5 TL, negatif -> 1 TL)
            size_vote = 0.0
            if frame_px_per_mm is not None and frame_px_per_mm > 0.5:
                est_mm = d_px / frame_px_per_mm
                c.diameter_mm = round(est_mm, 2)
                if 27.25 <= est_mm <= 30.8:
                    # 28.15 mm (5 TL) bandında -> güçlü pozitif oy
                    size_vote += min(1.0, (est_mm - 27.15) / 0.85)
                elif 24.5 <= est_mm <= 27.05:
                    size_vote -= min(1.0, (27.15 - est_mm) / 0.85)

            if min_cand_diam > 10.0:
                rel_ratio = d_px / min_cand_diam
                # İki adaydan biri diğerinden %5.3 - %13.5 daha genişse büyük olan 5 TL'dir!
                if 1.053 <= rel_ratio <= 1.135:
                    size_vote += 0.90

            # B) SIFT + Polar görsel desen puanı (tek başına duran 5 TL'yi de yakalar!)
            vis_vote = 0.0
            if has_5tl_refs:
                s5, s1 = self._visual_vote(frame_bgr, c)
                if has_1tl_refs:
                    # Hem 5 TL hem 1 TL öğretildiyse baskın görsel eşleşme net oy verir
                    if s5 > s1 + 0.06 and s5 >= 0.30:
                        vis_vote = min(1.3, (s5 - s1) * 4.2)
                    elif s1 > s5 + 0.06 and s1 >= 0.30:
                        vis_vote = -min(1.3, (s1 - s5) * 4.2)
                else:
                    # Sadece 5 TL öğretildiyse güçlü SIFT/Polar eşleşmesi gerekir
                    if s5 >= 0.45:
                        vis_vote = min(1.2, (s5 - 0.30) * 3.0)

            total_vote = size_vote + vis_vote
            if total_vote >= 0.55:
                spec_5 = COIN_BY_CODE["5TL"]
                c.code = spec_5.code
                c.label = spec_5.label
                c.value_tl = spec_5.value_tl
                c.color_features["refined_5tl"] = round(total_vote, 2)
            else:
                spec_1 = COIN_BY_CODE["1TL"]
                c.code = spec_1.code
                c.label = spec_1.label
                c.value_tl = spec_1.value_tl

        return coins
