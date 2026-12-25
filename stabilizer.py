"""
Hareket algılama, zamansal kararlılık ve otomatik Excel kayıt tetikleyici.

Gerçek telefon kamerası iyileştirmesi:
- Elde tutulan telefonda tek karelik anlık sınıflandırma titremelerinin (glitch)
  1.5 saniyelik stabilite sayacını sıfırlamaması için ardışık 2 kareye kadar
  hata toleransı (debounce) uygulanır.
"""

from __future__ import annotations

import time
from dataclasses import dataclass
from typing import Dict, Optional, Tuple

import cv2
import numpy as np

from config import DEFAULT_MOTION_THRESHOLD, DEFAULT_STABLE_SECONDS, DENOM_ORDER

Signature = Tuple[int, ...]


@dataclass
class StabilityUpdate:
    """Her karede kararlılık yöneticisinin ürettiği durum."""

    state: str                   # "UNCALIBRATED", "MOVING", "STABILIZING", "EMPTY", "LOGGED", "LOCKED"
    progress: float              # 0.0 - 1.0 stabilite ilerleme oranı
    motion_score: float          # Ardışık kare farkı
    should_log: bool             # Bu karede Excel'e yeni satır yazılmalı mı?
    counts: Dict[str, int]
    total_tl: float
    message: str


class AutoLogStabilizer:
    """Paralar sabitlenip tutar/dağılım değiştiğinde otomatik kayıt tetikler."""

    def __init__(
        self,
        stable_seconds: float = DEFAULT_STABLE_SECONDS,
        motion_threshold: float = DEFAULT_MOTION_THRESHOLD,
        min_stable_frames: int = 4,
        log_zero: bool = False,
        max_glitch_frames: int = 2,
    ) -> None:
        self.stable_seconds = max(0.3, float(stable_seconds))
        self.motion_threshold = max(0.5, float(motion_threshold))
        self.min_stable_frames = max(2, int(min_stable_frames))
        self.log_zero = bool(log_zero)
        self.max_glitch_frames = max(0, int(max_glitch_frames))

        self._prev_motion_gray: Optional[np.ndarray] = None
        self._candidate_sig: Optional[Signature] = None
        self._stable_since: Optional[float] = None
        self._stable_frames: int = 0
        self._glitch_streak: int = 0
        self._last_logged_sig: Optional[Signature] = None

    def reset_session(self) -> None:
        """Son kayıt hafızasını ve sayacı sıfırlar."""
        self._candidate_sig = None
        self._stable_since = None
        self._stable_frames = 0
        self._glitch_streak = 0
        self._last_logged_sig = None
        self._prev_motion_gray = None

    def _compute_motion(self, work_frame: np.ndarray) -> float:
        small = cv2.resize(work_frame, (320, 240), interpolation=cv2.INTER_AREA)
        gray = cv2.cvtColor(small, cv2.COLOR_BGR2GRAY)
        gray = cv2.GaussianBlur(gray, (7, 7), 0)

        if self._prev_motion_gray is None or self._prev_motion_gray.shape != gray.shape:
            self._prev_motion_gray = gray
            return 0.0

        diff = cv2.absdiff(gray, self._prev_motion_gray)
        self._prev_motion_gray = gray
        return float(np.mean(diff))

    @staticmethod
    def _to_signature(counts: Dict[str, int]) -> Signature:
        return tuple(int(counts.get(code, 0)) for code in DENOM_ORDER)

    def update(
        self,
        work_frame: np.ndarray,
        calibrated: bool,
        counts: Dict[str, int],
        total_tl: float,
        now: Optional[float] = None,
    ) -> StabilityUpdate:
        ts = time.monotonic() if now is None else float(now)

        if not calibrated:
            self._candidate_sig = None
            self._stable_since = None
            self._stable_frames = 0
            self._glitch_streak = 0
            self._prev_motion_gray = None
            return StabilityUpdate(
                state="UNCALIBRATED",
                progress=0.0,
                motion_score=0.0,
                should_log=False,
                counts=counts,
                total_tl=total_tl,
                message="Kalibrasyon bekleniyor...",
            )

        motion = self._compute_motion(work_frame)
        if motion > self.motion_threshold:
            self._candidate_sig = None
            self._stable_since = None
            self._stable_frames = 0
            self._glitch_streak = 0
            return StabilityUpdate(
                state="MOVING",
                progress=0.0,
                motion_score=motion,
                should_log=False,
                counts=counts,
                total_tl=total_tl,
                message="Hareket algilandi (bekleniyor)",
            )

        sig = self._to_signature(counts)

        if self._candidate_sig is None:
            self._candidate_sig = sig
            self._stable_since = ts
            self._stable_frames = 1
            self._glitch_streak = 0
        elif sig == self._candidate_sig:
            self._stable_frames += 1
            self._glitch_streak = 0
        else:
            # Kısa 1-2 karelik anlık kamera titremesinde sayacı hemen çöpe atma
            self._glitch_streak += 1
            if self._glitch_streak > self.max_glitch_frames:
                self._candidate_sig = sig
                self._stable_since = ts
                self._stable_frames = 1
                self._glitch_streak = 0
            else:
                elapsed_tmp = 0.0 if self._stable_since is None else max(0.0, ts - self._stable_since)
                prog_tmp = min(
                    min(1.0, elapsed_tmp / self.stable_seconds),
                    min(1.0, self._stable_frames / float(self.min_stable_frames)),
                )
                return StabilityUpdate(
                    state="STABILIZING",
                    progress=prog_tmp,
                    motion_score=motion,
                    should_log=False,
                    counts=counts,
                    total_tl=total_tl,
                    message=f"Sabitleniyor... %{int(prog_tmp * 100)}",
                )

        total_coins = sum(sig)
        elapsed = 0.0 if self._stable_since is None else max(0.0, ts - self._stable_since)
        time_prog = min(1.0, elapsed / self.stable_seconds)
        frame_prog = min(1.0, self._stable_frames / float(self.min_stable_frames))
        progress = min(time_prog, frame_prog)

        if elapsed < self.stable_seconds or self._stable_frames < self.min_stable_frames:
            if sig == self._last_logged_sig and total_coins > 0:
                return StabilityUpdate(
                    state="LOCKED",
                    progress=1.0,
                    motion_score=motion,
                    should_log=False,
                    counts=counts,
                    total_tl=total_tl,
                    message="Kaydedildi - degisim bekleniyor",
                )
            return StabilityUpdate(
                state="STABILIZING",
                progress=progress,
                motion_score=motion,
                should_log=False,
                counts=counts,
                total_tl=total_tl,
                message=f"Sabitleniyor... %{int(progress * 100)}",
            )

        if total_coins == 0 and not self.log_zero:
            self._last_logged_sig = None
            return StabilityUpdate(
                state="EMPTY",
                progress=0.0,
                motion_score=motion,
                should_log=False,
                counts=counts,
                total_tl=0.0,
                message="Duzlem bos - para/banknot koyun",
            )

        if sig != self._last_logged_sig:
            self._last_logged_sig = sig
            return StabilityUpdate(
                state="LOGGED",
                progress=1.0,
                motion_score=motion,
                should_log=True,
                counts=counts,
                total_tl=total_tl,
                message=f"OTOMATIK KAYDEDILDI: {total_tl:.2f} TL",
            )

        return StabilityUpdate(
            state="LOCKED",
            progress=1.0,
            motion_score=motion,
            should_log=False,
            counts=counts,
            total_tl=total_tl,
            message="Kaydedildi - degisim bekleniyor",
        )
