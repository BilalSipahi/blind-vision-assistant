"""
Telefon kamerası ve video/görüntü kaynakları için gecikmesiz (threaded) akış okuyucu.

Desteklenen kaynaklar:
- Sanal kamera indeksi: "0", "1", "2" (DroidCam, Iriun Webcam, EpocCam, USB webcam)
- Ağ akışı URL'si: "http://192.168.1.35:8080/video" (Android IP Webcam), "rtsp://..."
- Video dosyası: "ornek.mp4"
- Tek fotoğraf dosyası: "test.jpg", "test.png"
"""

from __future__ import annotations

import threading
import time
from pathlib import Path
from typing import Optional, Tuple, Union

import cv2
import numpy as np


IMAGE_EXTENSIONS = {".jpg", ".jpeg", ".png", ".bmp", ".webp", ".tif", ".tiff"}


def read_image(path: Union[str, Path]) -> Optional[np.ndarray]:
    """cv2.imread Windows'ta Türkçe karakterli yolları (Masaüstü vb.) açamaz; bellekten çözer."""
    try:
        data = np.fromfile(str(path), dtype=np.uint8)
    except OSError:
        return None
    return cv2.imdecode(data, cv2.IMREAD_COLOR) if data.size else None


def parse_camera_source(source_str: str) -> Union[int, str]:
    """Komut satırından gelen kamera kaynağını int indeks veya str URL/dosya yoluna çevirir."""
    s = str(source_str).strip()
    if s.isdigit():
        return int(s)
    return s


def rotate_frame(frame: np.ndarray, angle_deg: int) -> np.ndarray:
    """Telefon kamerasının duruşuna göre kareyi 90/180/270 derece döndürür."""
    angle = angle_deg % 360
    if angle == 90:
        return cv2.rotate(frame, cv2.ROTATE_90_CLOCKWISE)
    if angle == 180:
        return cv2.rotate(frame, cv2.ROTATE_180)
    if angle == 270:
        return cv2.rotate(frame, cv2.ROTATE_90_COUNTERCLOCKWISE)
    return frame


class FrameStream:
    """
    Canlı kamera ve IP Webcam akışlarında tampon birikmesini (gecikmeyi) önlemek için
    arka plan iş parçacığı ile her zaman en güncel kareyi okur.
    """

    def __init__(
        self,
        source: Union[int, str] = 0,
        width: int = 1280,
        height: int = 720,
        rotate_deg: int = 0,
    ) -> None:
        self.source = source
        self.req_width = width
        self.req_height = height
        self.rotate_deg = rotate_deg % 360

        self.is_image = False
        self.is_video_file = False
        self.is_live = False

        self._static_image: Optional[np.ndarray] = None
        self._cap: Optional[cv2.VideoCapture] = None
        self._thread: Optional[threading.Thread] = None
        self._lock = threading.Lock()
        self._stop_event = threading.Event()
        self._latest_frame: Optional[np.ndarray] = None
        self._connected = False

    def open(self) -> Tuple[bool, str]:
        """Kaynağı açar ve gerekirse arka plan okuyucu thread'ini başlatır."""
        if isinstance(self.source, str):
            p = Path(self.source)
            if p.exists() and p.suffix.lower() in IMAGE_EXTENSIONS:
                img = read_image(p)
                if img is None:
                    return False, f"Goruntu dosyasi okunamadi: {p}"
                self.is_image = True
                self._static_image = rotate_frame(img, self.rotate_deg)
                self._connected = True
                return True, f"Fotograf yuklendi: {p.name}"
            if p.exists():
                self.is_video_file = True

        self.is_live = not (self.is_image or self.is_video_file)

        cap = self._create_capture()
        if not cap.isOpened():
            return False, f"Kamera/akis acilamadi: {self.source}"

        self._cap = cap
        self._connected = True

        if self.is_live:
            self._stop_event.clear()
            self._thread = threading.Thread(target=self._reader_loop, daemon=True)
            self._thread.start()
            # İlk karenin gelmesini kısa süre bekle
            deadline = time.monotonic() + 3.0
            while time.monotonic() < deadline:
                with self._lock:
                    if self._latest_frame is not None:
                        break
                time.sleep(0.02)

        return True, f"Kaynak baglandi: {self.source}"

    def _create_capture(self) -> cv2.VideoCapture:
        if isinstance(self.source, int):
            # Windows'ta DirectShow genelde DroidCam / Iriun ve USB kameralarda daha hızlı açılır
            cap = cv2.VideoCapture(self.source, cv2.CAP_DSHOW)
            if not cap.isOpened():
                cap = cv2.VideoCapture(self.source)
            cap.set(cv2.CAP_PROP_FRAME_WIDTH, self.req_width)
            cap.set(cv2.CAP_PROP_FRAME_HEIGHT, self.req_height)
            cap.set(cv2.CAP_PROP_BUFFERSIZE, 1)
            return cap

        cap = cv2.VideoCapture(self.source)
        cap.set(cv2.CAP_PROP_BUFFERSIZE, 1)
        return cap

    def _reader_loop(self) -> None:
        fail_count = 0
        while not self._stop_event.is_set():
            if self._cap is None or not self._cap.isOpened():
                time.sleep(0.3)
                self._cap = self._create_capture()
                continue

            ok, frame = self._cap.read()
            if ok and frame is not None:
                fail_count = 0
                if self.rotate_deg:
                    frame = rotate_frame(frame, self.rotate_deg)
                with self._lock:
                    self._latest_frame = frame
                    self._connected = True
            else:
                fail_count += 1
                if fail_count >= 25:
                    # Wi-Fi IP Webcam bağlantısı koptuysa yeniden bağlanmayı dene
                    with self._lock:
                        self._connected = False
                    try:
                        self._cap.release()
                    except Exception:
                        pass
                    time.sleep(0.6)
                    self._cap = self._create_capture()
                    fail_count = 0
                else:
                    time.sleep(0.01)

    def read(self) -> Tuple[bool, Optional[np.ndarray]]:
        """En güncel kareyi döndürür."""
        if self.is_image:
            if self._static_image is None:
                return False, None
            return True, self._static_image.copy()

        if self.is_video_file:
            if self._cap is None:
                return False, None
            ok, frame = self._cap.read()
            if not ok or frame is None:
                # Videoyu başa sar
                self._cap.set(cv2.CAP_PROP_POS_FRAMES, 0)
                ok, frame = self._cap.read()
                if not ok or frame is None:
                    return False, None
            if self.rotate_deg:
                frame = rotate_frame(frame, self.rotate_deg)
            return True, frame

        with self._lock:
            if self._latest_frame is None:
                return False, None
            return True, self._latest_frame.copy()

    def close(self) -> None:
        self._stop_event.set()
        if self._thread is not None and self._thread.is_alive():
            self._thread.join(timeout=1.5)
        if self._cap is not None:
            try:
                self._cap.release()
            except Exception:
                pass
            self._cap = None
