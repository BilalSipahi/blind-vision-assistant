"""
Android Mobil Web Arayüzü Sunucusu (Otomatik HTTPS + Gerçek Zamanlı WebSocket).

Bilgisayarda çalıştırılır; Android telefon tarayıcısından (Chrome) doğrudan kamera
açılarak kareler yerel Wi-Fi üzerinden mevcut Python OpenCV motoruna iletilir.
- Ek telefon uygulaması (DroidCam / IP Webcam) gerekmez.
- Android Chrome kamera izni için otomatik kendinden imzalı TLS (HTTPS) sertifikası üretir.
- Excel dosyası bilgisayarda otomatik güncellenir ve telefondan tek dokunuşla indirilir.

Kullanım:
    python mobile_server.py
    python mobile_server.py --port 8443 --mode a4
    python mobile_server.py --no-ssl --port 8000   # USB adb reverse ile localhost kullanımı
"""

from __future__ import annotations

import argparse
import asyncio
import base64
import ipaddress
import json
import math
import socket
import threading
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

import cv2
import numpy as np
import uvicorn
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.x509.oid import NameOID
from fastapi import FastAPI, Request, WebSocket, WebSocketDisconnect
from fastapi.responses import FileResponse, JSONResponse
from fastapi.staticfiles import StaticFiles

from banknote_sift import BanknoteSiftVerifier
from calibration import Calibrator
from classifier import MoneyClassifier
from config import (
    ALL_DENOMINATIONS,
    BANKNOTE_BY_CODE,
    COIN_BY_CODE,
    DEFAULT_CALIBRATION_FILE,
    DEFAULT_EXCEL_FILE,
    DEFAULT_MOTION_THRESHOLD,
    DEFAULT_STABLE_SECONDS,
    DENOM_ORDER,
)
from detector import DetectedBanknote, DetectedCoin, MoneyDetector
from excel_logger import ExcelMoneyLogger
from hizlandir import tam_hiz
from stabilizer import AutoLogStabilizer
from ui import draw_detected_money, render_debug_grid
from yolo_detector import YoloMoneyDetector

BASE_DIR = Path(__file__).resolve().parent
WEB_DIR = BASE_DIR / "web"
CERT_DIR = BASE_DIR / "certs"


def get_local_ips() -> Tuple[str, List[str]]:
    """Bilgisayarın yerel Wi-Fi IPv4 adresini ve tüm yerel IP listesini tespit eder."""
    primary_ip = "127.0.0.1"
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect(("8.8.8.8", 80))
            primary_ip = s.getsockname()[0]
    except OSError:
        try:
            primary_ip = socket.gethostbyname(socket.gethostname())
        except OSError:
            primary_ip = "127.0.0.1"

    all_ips = {"127.0.0.1", primary_ip}
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            ip = info[4][0]
            if ip and not ip.startswith("169.254."):
                all_ips.add(ip)
    except OSError:
        pass

    return primary_ip, sorted(all_ips)


def ensure_self_signed_cert(cert_dir: Path, ip_list: List[str]) -> Tuple[Path, Path]:
    """
    Android Chrome'un yerel Wi-Fi üzerinde arka kameraya (getUserMedia) izin vermesi
    için yerel IP'leri SAN olarak içeren kendinden imzalı X.509 sertifika üretir.
    """
    cert_dir.mkdir(parents=True, exist_ok=True)
    cert_path = cert_dir / "cert.pem"
    key_path = cert_dir / "key.pem"
    meta_path = cert_dir / "meta.json"

    sorted_ips = sorted(set(ip_list))
    if cert_path.exists() and key_path.exists() and meta_path.exists():
        try:
            meta = json.loads(meta_path.read_text(encoding="utf-8"))
            if meta.get("ips") == sorted_ips:
                return cert_path, key_path
        except Exception:
            pass

    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    subject = issuer = x509.Name([
        x509.NameAttribute(NameOID.COMMON_NAME, sorted_ips[0] if sorted_ips else "localhost"),
        x509.NameAttribute(NameOID.ORGANIZATION_NAME, "TL Para Sayaci Yerel Sunucu"),
    ])

    san_entries: List[x509.GeneralName] = [x509.DNSName("localhost")]
    for ip_str in sorted_ips:
        try:
            san_entries.append(x509.IPAddress(ipaddress.ip_address(ip_str)))
        except ValueError:
            pass

    now = datetime.now(timezone.utc)
    cert = (
        x509.CertificateBuilder()
        .subject_name(subject)
        .issuer_name(issuer)
        .public_key(key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(now - timedelta(days=1))
        .not_valid_after(now + timedelta(days=365))
        .add_extension(x509.SubjectAlternativeName(san_entries), critical=False)
        .sign(key, hashes.SHA256())
    )

    key_path.write_bytes(
        key.private_bytes(
            encoding=serialization.Encoding.PEM,
            format=serialization.PrivateFormat.TraditionalOpenSSL,
            encryption_algorithm=serialization.NoEncryption(),
        )
    )
    cert_path.write_bytes(cert.public_bytes(serialization.Encoding.PEM))
    meta_path.write_text(json.dumps({"ips": sorted_ips}, indent=2), encoding="utf-8")
    return cert_path, key_path


def _bgr_to_hex(bgr: Tuple[int, int, int]) -> str:
    b, g, r = bgr
    return f"#{r:02x}{g:02x}{b:02x}"


def _encode_jpeg_b64(img_bgr: np.ndarray, max_width: int = 860, quality: int = 72) -> str:
    h, w = img_bgr.shape[:2]
    if w > max_width:
        scale = max_width / float(w)
        img_bgr = cv2.resize(img_bgr, (max_width, int(round(h * scale))), interpolation=cv2.INTER_AREA)
    ok, buf = cv2.imencode(".jpg", img_bgr, [int(cv2.IMWRITE_JPEG_QUALITY), int(quality)])
    if not ok:
        return ""
    return base64.b64encode(buf.tobytes()).decode("ascii")


def _map_points_to_raw_norm(
    pts: np.ndarray,
    raw_w: int,
    raw_h: int,
    inv_h: Optional[np.ndarray],
) -> List[List[float]]:
    """Çalışma alanı koordinatlarını (gerekirse ters homografi ile) ham kamera [0..1] oranına çevirir."""
    arr = np.asarray(pts, dtype=np.float32).reshape(-1, 1, 2)
    if inv_h is not None:
        mapped = cv2.perspectiveTransform(arr, inv_h).reshape(-1, 2)
    else:
        mapped = arr.reshape(-1, 2)
    return [
        [round(float(x) / max(raw_w, 1), 4), round(float(y) / max(raw_h, 1), 4)]
        for x, y in mapped
    ]


def _brightness(frame_bgr: np.ndarray) -> int:
    """Ortalama parlaklık (0-255); telefon karanlık uyarısı ve fener için kullanır."""
    small = cv2.resize(frame_bgr, (64, 48), interpolation=cv2.INTER_AREA)
    return int(cv2.cvtColor(small, cv2.COLOR_BGR2GRAY).mean())


def _has_overlap(coins: List[DetectedCoin], banknotes: List[DetectedBanknote]) -> bool:
    """Üst üste duran para var mı? Varsa altta görünmeyen para kalmış olabilir."""
    quads = [np.asarray(n.box_points, dtype=np.float32).reshape(-1, 1, 2) for n in banknotes]
    for i, a in enumerate(quads):
        if any(cv2.pointPolygonTest(a, (float(c.cx), float(c.cy)), False) > 0 for c in coins):
            return True
        for b in quads[i + 1 :]:
            inter, _ = cv2.intersectConvexConvex(cv2.convexHull(a), cv2.convexHull(b))
            if inter > 0.04 * min(cv2.contourArea(a), cv2.contourArea(b)):
                return True
    return False


def _has_missing(frame_bgr: np.ndarray, coins: List[DetectedCoin], banknotes: List[DetectedBanknote]) -> bool:
    """Banknotlara bitişik, tanınmamış bir parça var mı? Varsa toplam eksik olabilir."""
    quads = [np.asarray(n.box_points, dtype=np.float32).reshape(4, 2) for n in banknotes]
    boxes = [(c.cx - c.radius_px, c.cy - c.radius_px, c.cx + c.radius_px, c.cy + c.radius_px) for c in coins]
    return BanknoteSiftVerifier.has_unexplained(frame_bgr, quads, boxes)


class MobileMoneyEngine:
    """Mevcut OpenCV + Excel boru hattını thread-safe biçimde mobil istemciye sunar."""

    def __init__(
        self,
        mode: str = "YOLO",
        excel_path: str = DEFAULT_EXCEL_FILE,
        stable_seconds: float = DEFAULT_STABLE_SECONDS,
        motion_threshold: float = DEFAULT_MOTION_THRESHOLD,
        log_zero: bool = False,
        px_per_mm_override: Optional[float] = None,
        enable_yolo: bool = True,
        banknote_conf: float = 0.10,
    ) -> None:
        self._lock = threading.Lock()
        self.yolo: Optional[YoloMoneyDetector] = (
            YoloMoneyDetector(banknote_conf=banknote_conf) if enable_yolo else None
        )

        req_mode = mode.upper()
        if px_per_mm_override is not None and px_per_mm_override > 0:
            self.active_mode = "REFERENCE"
            cal_mode = "REFERENCE"
        elif req_mode == "YOLO" and self.yolo is not None and self.yolo.is_ready:
            self.active_mode = "YOLO"
            cal_mode = "A4"
        else:
            self.active_mode = req_mode if req_mode in ("A4", "REFERENCE") else "A4"
            cal_mode = self.active_mode

        self.calibrator = Calibrator(
            mode=cal_mode,
            px_per_mm_override=px_per_mm_override,
            calibration_file=DEFAULT_CALIBRATION_FILE,
        )
        self.detector = MoneyDetector()
        self.classifier = MoneyClassifier()
        self.stabilizer = AutoLogStabilizer(
            stable_seconds=stable_seconds,
            motion_threshold=motion_threshold,
            log_zero=log_zero,
        )
        self.logger = ExcelMoneyLogger(excel_path=excel_path)
        self._last_raw_frame: Optional[np.ndarray] = None
        self._last_work_frame: Optional[np.ndarray] = None
        self._last_detected_coins: List[DetectedCoin] = []
        self._last_detected_banknotes: List[DetectedBanknote] = []
        self._last_flush_try: float = 0.0

        # "Tek tek say": paralar sırayla gösterilir, toplam birikir, sonunda Excel'e tek satır yazılır
        self._sum_active = False
        self._sum_armed = True
        self._sum_items: List[Tuple[Dict[str, int], float]] = []

        # Çember çokgenini ters homografi ile AR üstüne yansıtmak için önceden hesaplanan 24 açı
        angles = np.linspace(0.0, 2.0 * math.pi, 24, endpoint=False, dtype=np.float32)
        self._circle_unit = np.stack([np.cos(angles), np.sin(angles)], axis=1)

    def get_state(self) -> Dict[str, Any]:
        with self._lock:
            self.logger.try_flush()
            last_rec = None
            if self.logger.last_record is not None:
                lr = self.logger.last_record
                last_rec = {
                    "date": lr.date_str,
                    "time": lr.time_str,
                    "total_items": lr.total_items,
                    "total_tl": lr.total_tl,
                    "counts": lr.counts,
                }
            return {
                "mode": self.active_mode,
                "yolo_ready": bool(self.yolo is not None and self.yolo.is_ready),
                "yolo_status": self.yolo.status_summary if self.yolo is not None else "Kapali",
                "excel_filename": self.logger.excel_path.name,
                "total_saved_records": self.logger.total_saved_records,
                "pending_count": self.logger.pending_count,
                "last_error": self.logger.last_error,
                "last_record": last_rec,
                "sum": self._sum_state(),
                "profiles": self.classifier.get_profile_summary(),
                "a4_scale_correction": round(self.calibrator.a4_scale_correction, 4),
                "denominations": [
                    {
                        "code": d.code,
                        "label": d.label,
                        "value_tl": d.value_tl,
                        "kind": d.kind,
                        "color": _bgr_to_hex(d.draw_color_bgr),
                    }
                    for d in reversed(ALL_DENOMINATIONS)
                ],
            }

    def toggle_mode(self) -> Dict[str, Any]:
        with self._lock:
            yolo_ok = bool(self.yolo is not None and self.yolo.is_ready)
            order = ["YOLO", "A4", "REFERENCE"] if yolo_ok else ["A4", "REFERENCE"]
            cur_idx = order.index(self.active_mode) if self.active_mode in order else 0
            new_mode = order[(cur_idx + 1) % len(order)]
            self.active_mode = new_mode
            if new_mode in ("A4", "REFERENCE"):
                self.calibrator.mode = new_mode
                self.calibrator._smooth_quad = None
                self.calibrator._missed_a4_frames = 0
            if self.yolo is not None:
                self.yolo.reset_temporal()
            self.stabilizer.reset_session()
            labels = {
                "YOLO": "Yapay Zeka (YOLOv8 - A4 gerekmez)",
                "A4": "A4 Klasik (OpenCV)",
                "REFERENCE": "1 TL Referans (Klasik)",
            }
            return {
                "ok": True,
                "mode": new_mode,
                "message": f"Mod: {labels.get(new_mode, new_mode)}",
            }

    def _sum_counts(self) -> Tuple[Dict[str, int], float]:
        counts: Dict[str, int] = {code: 0 for code in DENOM_ORDER}
        for item, _ in self._sum_items:
            for code, n in item.items():
                counts[code] = counts.get(code, 0) + n
        return counts, round(sum(t for _, t in self._sum_items), 2)

    def _sum_state(self) -> Dict[str, Any]:
        counts, total = self._sum_counts()
        return {
            "active": self._sum_active,
            "armed": self._sum_armed,
            "steps": len(self._sum_items),
            "counts": counts,
            "total_tl": total,
        }

    def _write_excel(self, counts: Dict[str, int], total_tl: float) -> bool:
        written = self.logger.log(counts=counts, total_tl=total_tl)
        summary_str = ", ".join(f"{c}:{n}" for c, n in counts.items() if n > 0) or "Bos"
        if written:
            print(f"[EXCEL KAYDEDILDI] {total_tl:.2f} TL ({summary_str}) -> {self.logger.excel_path.name}")
        else:
            print(f"[EXCEL KUYRUKTA] {total_tl:.2f} TL ({summary_str}) - {self.logger.last_error}")
        return written

    def _handle_stable_result(self, stab: Any, counts: Dict[str, int], total_tl: float) -> str:
        """Sabitlenen sonucu Excel'e yazar ya da 'tek tek say' toplamına ekler; telefona olay adı döndürür."""
        if not self._sum_active:
            if not stab.should_log:
                return ""
            return "saved" if self._write_excel(counts, total_tl) else "queued"

        if stab.state == "EMPTY":
            if not self._sum_armed:
                self._sum_armed = True
                return "ready_next"
            return ""
        if not stab.should_log or total_tl <= 0:
            return ""
        if not self._sum_armed:
            # Önceki para kaldırılmadan okunan değişiklik eklenmez: aynı para iki kez sayılabilir
            return "remove_first"
        self._sum_items.append((dict(counts), float(total_tl)))
        self._sum_armed = False
        return "added"

    def sum_command(self, action: str) -> Dict[str, Any]:
        """'Tek tek say' modu: start / undo / finish / cancel."""
        with self._lock:
            res: Dict[str, Any] = {"ok": True, "action": action, "written": False}
            if action == "start":
                self._sum_active, self._sum_armed, self._sum_items = True, True, []
                self.stabilizer.reset_session()
            elif not self._sum_active:
                res["ok"] = False
            elif action == "undo":
                res["ok"] = bool(self._sum_items)
                if self._sum_items:
                    item, total = self._sum_items.pop()
                    res["removed_counts"], res["removed_tl"] = item, total
            elif action in ("finish", "cancel"):
                counts, total = self._sum_counts()
                res["final_counts"], res["final_tl"] = counts, total
                if action == "finish" and self._sum_items:
                    res["written"] = self._write_excel(counts, total)
                # Kamera altında kalan son para normal modda bir kez daha kaydedilmesin
                self._sum_active, self._sum_armed, self._sum_items = False, True, []
            else:
                res["ok"] = False
            res["sum"] = self._sum_state()
            return res

    def reset_session(self) -> Dict[str, Any]:
        with self._lock:
            if self.yolo is not None:
                self.yolo.reset_temporal()
            self.stabilizer.reset_session()
            return {"ok": True, "message": "Oturum hafizasi sifirlandi"}

    def calibrate_1tl(self) -> Dict[str, Any]:
        with self._lock:
            if self.active_mode == "YOLO":
                return {
                    "ok": True,
                    "mode": "YOLO",
                    "message": "Yapay Zeka (YOLO) modunda kalibrasyona gerek yoktur!",
                }
            if self._last_raw_frame is None:
                return {"ok": False, "message": "Henuz kamera goruntusu gelmedi"}

            # A4 modundaysa A4 uzerindeki 1 TL'den lens/kalinlik paralaks ince ayari yap!
            if self.calibrator.mode == "A4":
                if self._last_work_frame is None or not self._last_detected_coins:
                    return {
                        "ok": False,
                        "mode": "A4",
                        "message": "A4 ustunde tek bir 1 TL koyup tekrar deneyin",
                    }
                # En belirgin / merkeze en yakin madeni parayi 1 TL kabul edip ince ayar yap
                cand = max(self._last_detected_coins, key=lambda c: c.rim_strength + c.diameter_mm * 0.5)
                corr = self.calibrator.calibrate_a4_with_known_coin(
                    cand.diameter_mm, COIN_BY_CODE["1TL"].diameter_mm
                )
                self.stabilizer.reset_session()
                return {
                    "ok": True,
                    "mode": "A4",
                    "a4_scale_correction": round(corr, 4),
                    "message": f"A4 1 TL ince ayari yapildi ({cand.diameter_mm:.1f}mm -> 26.15mm, x{corr:.3f})",
                }

            # REFERENCE modunda tek 1 TL'den tam px/mm kalibrasyonu
            res = self.detector.detect_reference_coin_diameter_px(self._last_raw_frame, roi_margin_px=12)
            if res is None:
                return {
                    "ok": False,
                    "mode": "REFERENCE",
                    "message": "1 TL bulunamadi! Duzleme net tek bir 1 TL koyup tekrar deneyin",
                }
            _, _, diam_px = res
            px_mm = self.calibrator.calibrate_with_1tl_diameter_px(diam_px, self._last_raw_frame.shape)
            self.stabilizer.reset_session()
            return {
                "ok": True,
                "mode": "REFERENCE",
                "px_per_mm": round(px_mm, 3),
                "message": f"1 TL kalibre edildi ({px_mm:.2f} px/mm)",
            }

    def teach_item(
        self,
        kind: str,
        code: str,
        index: Optional[int] = None,
        note: str = "",
    ) -> Dict[str, Any]:
        """Kullanıcının seçtiği (veya yüzeydeki tek) madeni parayı / banknotu kalıcı olarak öğretir."""
        with self._lock:
            if self.active_mode == "YOLO":
                return {"ok": False, "message": "Yapay zeka modunda ogretmeye gerek yoktur"}
            if self._last_work_frame is None:
                return {"ok": False, "message": "Henuz kalibre edilmis goruntu yok"}

            if kind == "banknote":
                if not self._last_detected_banknotes:
                    return {"ok": False, "message": "Duzlemde algilanan banknot bulunamadi"}
                idx = 0 if index is None else int(index)
                if not (0 <= idx < len(self._last_detected_banknotes)):
                    idx = 0
                target = self._last_detected_banknotes[idx]
                ok = self.classifier.teach_banknote(code, self._last_work_frame, target, note=note)
                if not ok:
                    return {"ok": False, "message": f"Gecersiz banknot kupuru: {code}"}
                self.stabilizer.reset_session()
                prof = self.classifier.get_profile_summary()
                return {
                    "ok": True,
                    "profiles": prof,
                    "message": f"{BANKNOTE_BY_CODE[code].label} banknot profili ogretildi (Toplam {prof['total']})",
                }

            # Madeni para öğretme
            if not self._last_detected_coins:
                return {"ok": False, "message": "Duzlemde algilanan madeni para bulunamadi"}
            idx = 0 if index is None else int(index)
            if not (0 <= idx < len(self._last_detected_coins)):
                idx = max(range(len(self._last_detected_coins)), key=lambda i: self._last_detected_coins[i].rim_strength)
            target_coin = self._last_detected_coins[idx]

            spec = COIN_BY_CODE.get(code)
            if spec is None:
                return {"ok": False, "message": f"Gecersiz madeni para kupuru: {code}"}

            measured_mm = float(target_coin.diameter_mm)
            true_mm = float(spec.diameter_mm)
            ratio = measured_mm / max(true_mm, 1.0)
            scale_adjusted = False

            # Ölçülen çap ile resmi Darphane çapı arasında >1.1 mm sistematik fark varsa
            # (ör. B5 defter sayfası / A5 kağıt / lens paralaksı -> 31.0 mm yerine 26.15 mm)
            # kağıt/kamera ölçeğini de otomatik hizala!
            if abs(measured_mm - true_mm) >= 1.1 and (0.55 <= ratio <= 1.85):
                if self.calibrator.mode == "A4":
                    self.calibrator.calibrate_a4_with_known_coin(measured_mm, true_mm)
                    scale_adjusted = True
                elif self.calibrator.ref_px_per_mm and self._last_raw_frame is not None:
                    self.calibrator.save_reference_calibration(
                        self.calibrator.ref_px_per_mm * ratio, self._last_raw_frame.shape
                    )
                    scale_adjusted = True

            ok = self.classifier.teach_coin(
                code,
                self._last_work_frame,
                target_coin,
                note=note,
                diameter_override_mm=true_mm if scale_adjusted else None,
            )
            if not ok:
                return {"ok": False, "message": f"Gecersiz madeni para kupuru: {code}"}

            self.stabilizer.reset_session()
            prof = self.classifier.get_profile_summary()
            if scale_adjusted:
                msg = (
                    f"{spec.label} ogretildi + Olcek duzeltildi "
                    f"({measured_mm:.1f}mm -> {true_mm:.2f}mm)!"
                )
            else:
                msg = f"{spec.label} ogretildi ({measured_mm:.1f}mm) — Toplam {prof['total']} profil"
            return {
                "ok": True,
                "profiles": prof,
                "scale_adjusted": scale_adjusted,
                "a4_scale_correction": round(self.calibrator.a4_scale_correction, 4),
                "message": msg,
            }

    def clear_profiles(self) -> Dict[str, Any]:
        with self._lock:
            self.classifier.clear_profiles()
            self.calibrator.reset_a4_scale_correction()
            self.stabilizer.reset_session()
            return {
                "ok": True,
                "profiles": self.classifier.get_profile_summary(),
                "message": "Ogretilen tum para profilleri sifirlandi",
            }

    def _serialize_detections(
        self,
        coins: List[DetectedCoin],
        banknotes: List[DetectedBanknote],
        raw_w: int,
        raw_h: int,
        inv_h: Optional[np.ndarray],
    ) -> Tuple[List[Dict[str, Any]], List[Dict[str, Any]]]:
        coin_items: List[Dict[str, Any]] = []
        for idx, c in enumerate(coins):
            spec = COIN_BY_CODE.get(c.code)
            ring_pts = np.array([c.cx, c.cy], dtype=np.float32) + c.radius_px * self._circle_unit
            center_norm = _map_points_to_raw_norm(np.array([[c.cx, c.cy]], dtype=np.float32), raw_w, raw_h, inv_h)[0]
            poly_norm = _map_points_to_raw_norm(ring_pts, raw_w, raw_h, inv_h)
            coin_items.append({
                "index": idx,
                "code": c.code,
                "label": c.label,
                "value_tl": c.value_tl,
                "diameter_mm": round(c.diameter_mm, 1),
                "confidence": round(c.confidence, 2),
                "unknown": c.code == "UNKNOWN",
                "color": _bgr_to_hex(spec.draw_color_bgr) if spec else "#facc15",
                "center": center_norm,
                "polygon": poly_norm,
            })

        note_items: List[Dict[str, Any]] = []
        for idx, n in enumerate(banknotes):
            spec = BANKNOTE_BY_CODE.get(n.code)
            center_norm = _map_points_to_raw_norm(np.array([[n.cx, n.cy]], dtype=np.float32), raw_w, raw_h, inv_h)[0]
            box_norm = _map_points_to_raw_norm(n.box_points, raw_w, raw_h, inv_h)
            note_items.append({
                "index": idx,
                "code": n.code,
                "label": n.label,
                "value_tl": n.value_tl,
                "length_mm": round(n.length_mm, 1),
                "width_mm": round(n.width_mm, 1),
                "confidence": round(n.confidence, 2),
                "unknown": n.code == "UNKNOWN",
                "color": _bgr_to_hex(spec.draw_color_bgr) if spec else "#facc15",
                "center": center_norm,
                "polygon": box_norm,
            })

        return coin_items, note_items

    def process_frame_bytes(self, jpeg_bytes: bytes, view_mode: str = "ar") -> Dict[str, Any]:
        """Tek bir kamera karesini işler, gerekirse otomatik Excel'e yazar ve hafif JSON döndürür."""
        t0 = time.perf_counter()
        arr = np.frombuffer(jpeg_bytes, dtype=np.uint8)
        raw_frame = cv2.imdecode(arr, cv2.IMREAD_COLOR)
        if raw_frame is None:
            return {"type": "error", "message": "Gecersiz goruntu karesi"}

        raw_h, raw_w = raw_frame.shape[:2]

        with self._lock:
            self._last_raw_frame = raw_frame
            now = time.monotonic()

            if self.active_mode == "YOLO" and self.yolo is not None and self.yolo.is_ready:
                # Zamansal hafıza burada SIFIRLANMAZ: çoklu kare banknot oylaması buna dayanır
                coins, banknotes = self.yolo.detect(raw_frame)
                self._last_work_frame = raw_frame
                self._last_detected_coins = list(coins)
                self._last_detected_banknotes = list(banknotes)
                counts, total_tl = self.classifier.summarize(coins, banknotes)
                stab = self.stabilizer.update(
                    work_frame=raw_frame,
                    calibrated=True,
                    counts=counts,
                    total_tl=total_tl,
                    now=now,
                )
                event = self._handle_stable_result(stab, counts, total_tl)

                if self.logger.pending_count > 0 and (now - self._last_flush_try) > 1.5:
                    self._last_flush_try = now
                    self.logger.try_flush()

                coin_items, note_items = self._serialize_detections(coins, banknotes, raw_w, raw_h, None)
                preview_b64 = ""
                if view_mode in ("warped", "debug"):
                    annotated = draw_detected_money(raw_frame, coins, banknotes)
                    preview_b64 = _encode_jpeg_b64(annotated, max_width=860, quality=74)

                proc_ms = (time.perf_counter() - t0) * 1000.0
                last_rec = None
                if self.logger.last_record is not None:
                    lr = self.logger.last_record
                    last_rec = {"time": lr.time_str, "total_items": lr.total_items, "total_tl": lr.total_tl}

                return {
                    "type": "frame_result",
                    "mode": "YOLO",
                    "calibrated": True,
                    "px_per_mm": 0.0,
                    "cal_status": self.yolo.status_summary,
                    "quad": None,
                    "coins": coin_items,
                    "banknotes": note_items,
                    "counts": counts,
                    "total_tl": round(total_tl, 2),
                    "total_coins": len(coins),
                    "total_banknotes": len(banknotes),
                    "stability": {
                        "state": stab.state,
                        "progress": round(stab.progress, 3),
                        "message": stab.message,
                    },
                    "logged_event": event in ("saved", "queued"),
                    "logged_written": event == "saved",
                    "event": event,
                    "sum": self._sum_state(),
                    "overlap": _has_overlap(coins, banknotes),
                    "missing": _has_missing(raw_frame, coins, banknotes),
                    "brightness": _brightness(raw_frame),
                    "excel": {
                        "filename": self.logger.excel_path.name,
                        "total_saved": self.logger.total_saved_records,
                        "pending": self.logger.pending_count,
                        "error": self.logger.last_error,
                        "last": last_rec,
                    },
                    "view_mode": view_mode,
                    "preview_b64": preview_b64,
                    "profiles_total": self.classifier.get_profile_summary()["total"],
                    "proc_ms": round(proc_ms, 1),
                }

            calib = self.calibrator.process(raw_frame)

            if calib.calibrated:
                det_out = self.detector.detect(
                    calib.work_frame,
                    px_per_mm=calib.px_per_mm,
                    roi_margin_px=calib.roi_margin_px,
                    is_light_background=calib.is_light_background,
                )
                coins, banknotes = self.classifier.classify_all(
                    calib.work_frame, det_out.coins, det_out.banknotes
                )
                self._last_work_frame = calib.work_frame
                # Ekrandan dokunup öğretme için tüm (bilinmeyen '?' dahil) adayları sakla
                self._last_detected_coins = list(det_out.coins)
                self._last_detected_banknotes = list(det_out.banknotes)
            else:
                det_out = self.detector.detect(calib.work_frame, px_per_mm=0.0)
                coins, banknotes = [], []
                self._last_work_frame = None
                self._last_detected_coins = []
                self._last_detected_banknotes = []

            counts, total_tl = self.classifier.summarize(coins, banknotes)

            stab = self.stabilizer.update(
                work_frame=calib.work_frame,
                calibrated=calib.calibrated,
                counts=counts,
                total_tl=total_tl,
                now=now,
            )

            event = self._handle_stable_result(stab, counts, total_tl)

            if self.logger.pending_count > 0 and (now - self._last_flush_try) > 1.5:
                self._last_flush_try = now
                if self.logger.try_flush():
                    print(f"[EXCEL] Kuyruktaki kayitlar {self.logger.excel_path.name} dosyasina aktarildi.")

            quad_norm = None
            if calib.quad_points is not None:
                quad_norm = [
                    [round(float(x) / max(raw_w, 1), 4), round(float(y) / max(raw_h, 1), 4)]
                    for x, y in calib.quad_points
                ]

            coin_items, note_items = self._serialize_detections(
                self._last_detected_coins, self._last_detected_banknotes, raw_w, raw_h, calib.inv_homography
            )

            preview_b64 = ""
            if view_mode == "warped":
                annotated = draw_detected_money(calib.work_frame, coins, banknotes)
                preview_b64 = _encode_jpeg_b64(annotated, max_width=840, quality=72)
            elif view_mode == "debug":
                dbg = render_debug_grid(calib.work_frame, det_out, coins, banknotes)
                preview_b64 = _encode_jpeg_b64(dbg, max_width=900, quality=68)

            proc_ms = (time.perf_counter() - t0) * 1000.0
            last_rec = None
            if self.logger.last_record is not None:
                lr = self.logger.last_record
                last_rec = {
                    "time": lr.time_str,
                    "total_items": lr.total_items,
                    "total_tl": lr.total_tl,
                }

            cal_status_txt = calib.status_text
            if (
                calib.mode == "A4"
                and calib.calibrated
                and abs(self.calibrator.a4_scale_correction - 1.0) < 0.01
                and any(c.code == "UNKNOWN" and c.diameter_mm > 29.8 for c in self._last_detected_coins)
            ):
                cal_status_txt = "Olcek buyuk! Tek 1 TL koyup '1 TL Kalibre' dokunun"

            return {
                "type": "frame_result",
                "mode": calib.mode,
                "calibrated": calib.calibrated,
                "px_per_mm": round(calib.px_per_mm, 2),
                "cal_status": cal_status_txt,
                "quad": quad_norm,
                "coins": coin_items,
                "banknotes": note_items,
                "counts": counts,
                "total_tl": round(total_tl, 2),
                "total_coins": len(coins),
                "total_banknotes": len(banknotes),
                "stability": {
                    "state": stab.state,
                    "progress": round(stab.progress, 3),
                    "message": stab.message,
                },
                "logged_event": event in ("saved", "queued"),
                "logged_written": event == "saved",
                "event": event,
                "sum": self._sum_state(),
                "overlap": _has_overlap(coins, banknotes),
                "brightness": _brightness(raw_frame),
                "excel": {
                    "filename": self.logger.excel_path.name,
                    "total_saved": self.logger.total_saved_records,
                    "pending": self.logger.pending_count,
                    "error": self.logger.last_error,
                    "last": last_rec,
                },
                "view_mode": view_mode,
                "preview_b64": preview_b64,
                "profiles_total": self.classifier.get_profile_summary()["total"],
                "proc_ms": round(proc_ms, 1),
            }

    def analyze_single_photo(self, image_bytes: bytes, save_to_excel: bool = True) -> Dict[str, Any]:
        """Tek bir fotoğraf dosyasını analiz eder (canlı kamera olmadan hızlı test / yedek mod)."""
        arr = np.frombuffer(image_bytes, dtype=np.uint8)
        raw_frame = cv2.imdecode(arr, cv2.IMREAD_COLOR)
        if raw_frame is None:
            return {"ok": False, "message": "Fotograf okunamadi"}

        with self._lock:
            self._last_raw_frame = raw_frame
            if self.active_mode == "YOLO" and self.yolo is not None and self.yolo.is_ready:
                self.yolo.reset_temporal()
                coins, banknotes = self.yolo.detect(raw_frame)
                counts, total_tl = self.classifier.summarize(coins, banknotes)
                saved = False
                if save_to_excel and (len(coins) + len(banknotes)) > 0:
                    saved = self.logger.log(counts=counts, total_tl=total_tl)
                annotated = draw_detected_money(raw_frame, coins, banknotes)
                preview_b64 = _encode_jpeg_b64(annotated, max_width=960, quality=80)
                return {
                    "ok": True,
                    "calibrated": True,
                    "mode": "YOLO",
                    "counts": counts,
                    "total_tl": round(total_tl, 2),
                    "total_coins": len(coins),
                    "total_banknotes": len(banknotes),
                    "saved_to_excel": saved,
                    "total_saved": self.logger.total_saved_records,
                    "preview_b64": preview_b64,
                    "message": f"{total_tl:.2f} TL algilandi ({len(banknotes)} banknot, {len(coins)} madeni)",
                }

            calib = self.calibrator.process(raw_frame)
            if not calib.calibrated:
                return {
                    "ok": False,
                    "calibrated": False,
                    "mode": calib.mode,
                    "message": calib.status_text,
                }

            det_out = self.detector.detect(
                calib.work_frame,
                px_per_mm=calib.px_per_mm,
                roi_margin_px=calib.roi_margin_px,
                is_light_background=calib.is_light_background,
            )
            coins, banknotes = self.classifier.classify_all(
                calib.work_frame, det_out.coins, det_out.banknotes
            )
            counts, total_tl = self.classifier.summarize(coins, banknotes)

            saved = False
            if save_to_excel and (len(coins) + len(banknotes)) > 0:
                saved = self.logger.log(counts=counts, total_tl=total_tl)

            annotated = draw_detected_money(calib.work_frame, coins, banknotes)
            preview_b64 = _encode_jpeg_b64(annotated, max_width=960, quality=78)
            return {
                "ok": True,
                "calibrated": True,
                "mode": calib.mode,
                "counts": counts,
                "total_tl": round(total_tl, 2),
                "total_coins": len(coins),
                "total_banknotes": len(banknotes),
                "saved_to_excel": saved,
                "total_saved": self.logger.total_saved_records,
                "preview_b64": preview_b64,
                "message": f"{total_tl:.2f} TL algilandi ({len(banknotes)} banknot, {len(coins)} madeni)",
            }


def create_app(engine: MobileMoneyEngine) -> FastAPI:
    """FastAPI uygulamasını REST + WebSocket uç noktalarıyla oluşturur."""
    app = FastAPI(title="TL Para & Banknot Sayaci - Mobil Web Sunucu")

    @app.middleware("http")
    async def disable_static_cache(request: Request, call_next):
        response = await call_next(request)
        if request.url.path == "/" or request.url.path.startswith("/static/"):
            response.headers["Cache-Control"] = "no-store, no-cache, must-revalidate, max-age=0"
        return response

    if WEB_DIR.exists():
        app.mount("/static", StaticFiles(directory=str(WEB_DIR)), name="static")

    @app.get("/")
    async def index() -> FileResponse:
        return FileResponse(str(WEB_DIR / "index.html"), headers={"Cache-Control": "no-store"})

    @app.get("/manifest.json")
    async def manifest() -> FileResponse:
        return FileResponse(str(WEB_DIR / "manifest.json"), media_type="application/manifest+json")

    @app.get("/api/state")
    async def api_state() -> JSONResponse:
        return JSONResponse(engine.get_state())

    @app.get("/api/records")
    async def api_records(limit: int = 50) -> JSONResponse:
        with engine._lock:
            engine.logger.try_flush()
            records = engine.logger.read_recent_records(limit=max(1, min(limit, 200)))
            return JSONResponse({
                "records": records,
                "total_saved": engine.logger.total_saved_records,
                "pending": engine.logger.pending_count,
                "error": engine.logger.last_error,
                "denominations": DENOM_ORDER,
            })

    @app.get("/api/excel/download")
    async def api_download_excel() -> FileResponse:
        with engine._lock:
            engine.logger.try_flush()
            excel_path = engine.logger.excel_path
            if not excel_path.exists():
                engine.logger._ensure_workbook_initialized()
        return FileResponse(
            path=str(excel_path),
            filename=excel_path.name,
            media_type="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            headers={"Cache-Control": "no-store"},
        )

    @app.post("/api/analyze-photo")
    async def api_analyze_photo(request: Request, save: bool = True) -> JSONResponse:
        body = await request.body()
        if not body:
            return JSONResponse({"ok": False, "message": "Bos dosya gonderildi"}, status_code=400)
        result = await asyncio.to_thread(engine.analyze_single_photo, body, save)
        return JSONResponse(result)

    @app.websocket("/ws/stream")
    async def ws_stream(websocket: WebSocket) -> None:
        await websocket.accept()
        view_mode = "ar"
        await websocket.send_json({"type": "init", **engine.get_state()})

        try:
            while True:
                msg = await websocket.receive()
                if msg.get("type") == "websocket.disconnect":
                    break

                if msg.get("bytes") is not None:
                    result = await asyncio.to_thread(
                        engine.process_frame_bytes, msg["bytes"], view_mode
                    )
                    await websocket.send_json(result)
                elif msg.get("text") is not None:
                    try:
                        payload = json.loads(msg["text"])
                    except json.JSONDecodeError:
                        continue

                    cmd = payload.get("cmd")
                    if cmd == "toggle_mode":
                        res = await asyncio.to_thread(engine.toggle_mode)
                        await websocket.send_json({"type": "command_result", "cmd": cmd, **res})
                    elif cmd == "calibrate_1tl":
                        res = await asyncio.to_thread(engine.calibrate_1tl)
                        await websocket.send_json({"type": "command_result", "cmd": cmd, **res})
                    elif cmd == "reset_session":
                        res = await asyncio.to_thread(engine.reset_session)
                        await websocket.send_json({"type": "command_result", "cmd": cmd, **res})
                    elif cmd == "sum":
                        res = await asyncio.to_thread(engine.sum_command, str(payload.get("action", "")))
                        await websocket.send_json({"type": "sum_result", **res})
                    elif cmd == "teach_item":
                        kind = str(payload.get("kind", "coin"))
                        code = str(payload.get("code", ""))
                        idx_val = payload.get("index")
                        note_txt = str(payload.get("note", ""))
                        res = await asyncio.to_thread(engine.teach_item, kind, code, idx_val, note_txt)
                        await websocket.send_json({"type": "command_result", "cmd": cmd, **res})
                    elif cmd == "clear_profiles":
                        res = await asyncio.to_thread(engine.clear_profiles)
                        await websocket.send_json({"type": "command_result", "cmd": cmd, **res})
                    elif cmd == "set_view":
                        cand = str(payload.get("view", "ar"))
                        if cand in ("ar", "warped", "debug"):
                            view_mode = cand
                        await websocket.send_json({
                            "type": "command_result",
                            "cmd": cmd,
                            "ok": True,
                            "view_mode": view_mode,
                        })
        except WebSocketDisconnect:
            pass
        except Exception:
            pass

    return app


def _print_startup_banner(url: str, excel_path: Path, use_ssl: bool, engine: MobileMoneyEngine) -> None:
    print("\n" + "=" * 66)
    print("  TL MADENI PARA & BANKNOT SAYACI — ANDROID MOBIL WEB SUNUCUSU")
    print("=" * 66)
    print(f"  Telefon Adresi : {url}")
    print(f"  Aktif Mod      : {engine.active_mode}  ({engine.yolo.status_summary if engine.yolo else 'Klasik OpenCV'})")
    print(f"  Excel Dosyasi  : {excel_path.resolve()}")
    print("-" * 66)

    try:
        import qrcode

        qr = qrcode.QRCode(border=1)
        qr.add_data(url)
        qr.make(fit=True)
        print("  Android kamerasiyla QR kodu okutun veya adresi Chrome'a yazin:\n")
        qr.print_ascii(invert=True)
    except Exception:
        pass

    print("-" * 66)
    if use_ssl:
        print("  [Ilk Acilis Notu - Android Chrome]")
        print("  Yerel HTTPS sertifikasi nedeniyle Chrome uyari verirse:")
        print("  'Gelismis' (Advanced) -> 'Siteye devam et' (Proceed) dokunun.")
        print("  Sonrasinda arka kamera otomatik acilir.")
    else:
        print("  [HTTP Modu] USB 'adb reverse tcp:PORT tcp:PORT' ile http://localhost:PORT acin.")
    print("  [Not] Telefon acilmazsa Windows Guvenlik Duvarinda Python'a ozel ag izni verin.")
    print("=" * 66 + "\n")


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Android telefon tarayicisi icin gercek zamanli HTTPS/WebSocket para sayaci sunucusu."
    )
    parser.add_argument("--host", default="0.0.0.0", help="Dinlenecek ag arayuzu (varsayilan: 0.0.0.0)")
    parser.add_argument("--port", type=int, default=8443, help="Sunucu portu (varsayilan: 8443)")
    parser.add_argument(
        "--mode",
        choices=["yolo", "a4", "reference"],
        default="yolo",
        help="Algilama modu: 'yolo' (onerilen Yapay Zeka - A4 gerekmez), 'a4' veya 'reference'",
    )
    parser.add_argument("--px-per-mm", type=float, default=None, help="Opsiyonel sabit px/mm kalibrasyonu")
    parser.add_argument("--excel", default=DEFAULT_EXCEL_FILE, help=f"Excel dosya yolu (varsayilan: {DEFAULT_EXCEL_FILE})")
    parser.add_argument("--stable-seconds", type=float, default=DEFAULT_STABLE_SECONDS, help="Otomatik kayit bekleme suresi (sn)")
    parser.add_argument("--motion-threshold", type=float, default=DEFAULT_MOTION_THRESHOLD, help="Hareket algilama esigi")
    parser.add_argument("--banknote-conf", type=float, default=0.10, help="Banknot (katli dahil) hassasiyet esigi (varsayilan: 0.10)")
    parser.add_argument("--log-zero", action="store_true", help="Bos masayi (0 TL) da Excel'e yaz")
    parser.add_argument("--no-ssl", action="store_true", help="HTTPS kapat (sadece localhost / adb reverse icin)")
    return parser


def main(argv: Optional[List[str]] = None) -> int:
    args = build_arg_parser().parse_args(argv)
    tam_hiz()
    primary_ip, all_ips = get_local_ips()

    engine = MobileMoneyEngine(
        mode=args.mode.upper(),
        excel_path=args.excel,
        stable_seconds=args.stable_seconds,
        motion_threshold=args.motion_threshold,
        log_zero=args.log_zero,
        px_per_mm_override=args.px_per_mm,
        banknote_conf=args.banknote_conf,
    )
    app = create_app(engine)

    use_ssl = not args.no_ssl
    ssl_kwargs: Dict[str, Any] = {}
    if use_ssl:
        cert_path, key_path = ensure_self_signed_cert(CERT_DIR, all_ips)
        ssl_kwargs["ssl_certfile"] = str(cert_path)
        ssl_kwargs["ssl_keyfile"] = str(key_path)
        url = f"https://{primary_ip}:{args.port}"
    else:
        url = f"http://{primary_ip}:{args.port}"

    # Port başka bir eski sunucu tarafından tutuluyorsa başlangıçta net uyar
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as probe:
        if probe.connect_ex(("127.0.0.1", args.port)) == 0:
            print(f"\n[HATA] {args.port} portu zaten baska bir sunucu tarafindan kullaniliyor!")
            print("       Once eski acik Python terminalini kapatin (Ctrl+C) veya '--port 8444' ile baslatin.\n")
            return 1

    _print_startup_banner(url, engine.logger.excel_path, use_ssl, engine)

    uvicorn.run(
        app,
        host=args.host,
        port=args.port,
        log_level="warning",
        **ssl_kwargs,
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
