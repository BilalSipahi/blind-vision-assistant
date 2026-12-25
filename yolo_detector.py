"""
Derin Öğrenme (YOLOv8) tabanlı Türk Lirası Madeni Para & Banknot Algılayıcı.

A4 kağıt veya milimetre kalibrasyonu gerektirmez:
- Madeni paralar (5 kr, 10 kr, 25 kr, 50 kr, 1 TL — eski/yeni/kararmış tüm yüzeyler):
  Ultralytics YOLOv8 (`models/tr_coins_yolov8.pt` veya hızlı ONNX karşılığı)
- Banknotlar (5 TL, 10 TL, 20 TL, 50 TL, 100 TL, 200 TL):
  ONNXRuntime YOLOv8 (`models/tr_banknotes_yolov8.onnx`, otomatik `.tflite` dönüşümü destekli)

İki model birlikte çalışır, sınıflar arası çakışma (cross-class NMS) ve banknot içi
sahte madeni para filtrelemesi uygular.
"""

from __future__ import annotations

import json
import math
import os
import re
import time
from pathlib import Path
from typing import Dict, List, Optional, Tuple

import cv2
import numpy as np

from banknote_sift import BanknoteSiftVerifier, DEFAULT_E9_SIFT_BANK
from config import BANKNOTE_BY_CODE, COIN_BY_CODE
from detector import DetectedBanknote, DetectedCoin

BASE_DIR = Path(__file__).resolve().parent
DEFAULT_COIN_PT = BASE_DIR / "models" / "tr_coins_yolov8.pt"
DEFAULT_COIN_ONNX = BASE_DIR / "models" / "tr_coins_yolov8.onnx"
DEFAULT_COIN_NAMES = BASE_DIR / "models" / "tr_coins_names.json"
# Gerçek etiketli fotoğraflarla yeniden eğitilen model (egit_madeni.py); varsa eskisinin yerine kullanılır
_REAL_COIN_ONNX = BASE_DIR / "models" / "tr_coins_yolov8n_gercek.onnx"
_REAL_COIN_NAMES = BASE_DIR / "models" / "tr_coins_gercek_names.json"
if _REAL_COIN_ONNX.exists() and _REAL_COIN_NAMES.exists():
    DEFAULT_COIN_ONNX, DEFAULT_COIN_NAMES = _REAL_COIN_ONNX, _REAL_COIN_NAMES
DEFAULT_COIN_CLS_ONNX = BASE_DIR / "models" / "tr_coins_sinif.onnx"
DEFAULT_BANKNOTE_TFLITE = BASE_DIR / "models" / "tr_banknotes_yolov8.tflite"
DEFAULT_BANKNOTE_ONNX = BASE_DIR / "models" / "tr_banknotes_yolov8.onnx"
DEFAULT_BANKNOTE_CLS_TFLITE = BASE_DIR / "models" / "tr_banknotes_cls_yolo11.tflite"

BANKNOTE_TFLITE_LABELS = ["100lira", "10lira", "200lira", "20lira", "50lira", "5lira"]
# EchoVision YOLOv11n-cls alfabetik sınıf sırası (97.2% Top-1 doğruluk)
BANKNOTE_CLS_CODES = ["10TL", "100TL", "20TL", "200TL", "5TL", "50TL"]


def normalize_coin_label(raw: str) -> Optional[str]:
    """Farklı veri setlerindeki madeni para sınıf adlarını standart koda çevirir."""
    s = re.sub(r"[\s_\-]+", "", str(raw).strip().lower())
    mapping = {
        "5": "5kr",
        "5kr": "5kr",
        "5kurus": "5kr",
        "5krs": "5kr",
        "0.05": "5kr",
        "10": "10kr",
        "10kr": "10kr",
        "10kurus": "10kr",
        "10krs": "10kr",
        "0.1": "10kr",
        "0.10": "10kr",
        "25": "25kr",
        "25kr": "25kr",
        "25kurus": "25kr",
        "25krs": "25kr",
        "0.25": "25kr",
        "50": "50kr",
        "50kr": "50kr",
        "50kurus": "50kr",
        "50krs": "50kr",
        "0.5": "50kr",
        "0.50": "50kr",
        "100": "1TL",
        "1": "1TL",
        "1tl": "1TL",
        "1lira": "1TL",
        "100kr": "1TL",
        "500": "5TL",
        "5tl": "5TL",
        "5lira": "5TL",
    }
    return mapping.get(s)


def normalize_banknote_label(raw: str) -> Optional[str]:
    """Farklı veri setlerindeki banknot sınıf adlarını standart koda çevirir."""
    s = re.sub(r"[\s_\-]+", "", str(raw).strip().lower())
    mapping = {
        "5": "5TL",
        "5tl": "5TL",
        "5lira": "5TL",
        "10": "10TL",
        "10tl": "10TL",
        "10lira": "10TL",
        "20": "20TL",
        "20tl": "20TL",
        "20lira": "20TL",
        "50": "50TL",
        "50tl": "50TL",
        "50lira": "50TL",
        "100": "100TL",
        "100tl": "100TL",
        "100lira": "100TL",
        "200": "200TL",
        "200tl": "200TL",
        "200lira": "200TL",
    }
    return mapping.get(s)


def _letterbox(
    img: np.ndarray,
    new_shape: Tuple[int, int] = (640, 640),
    color: Tuple[int, int, int] = (114, 114, 114),
) -> Tuple[np.ndarray, float, Tuple[float, float]]:
    """En-boy oranını koruyarak görüntüyü YOLOv8 giriş boyutuna (640x640) sığdırır."""
    h, w = img.shape[:2]
    th, tw = new_shape
    r = min(tw / float(w), th / float(h))
    nw, nh = int(round(w * r)), int(round(h * r))
    dw = (tw - nw) / 2.0
    dh = (th - nh) / 2.0

    if (w, h) != (nw, nh):
        img = cv2.resize(img, (nw, nh), interpolation=cv2.INTER_LINEAR)

    top = int(round(dh - 0.1))
    bottom = int(round(dh + 0.1))
    left = int(round(dw - 0.1))
    right = int(round(dw + 0.1))
    out = cv2.copyMakeBorder(img, top, bottom, left, right, cv2.BORDER_CONSTANT, value=color)
    return out, r, (dw, dh)


def _box_iou(a: Tuple[float, float, float, float], b: Tuple[float, float, float, float]) -> float:
    x1 = max(a[0], b[0])
    y1 = max(a[1], b[1])
    x2 = min(a[2], b[2])
    y2 = min(a[3], b[3])
    inter = max(0.0, x2 - x1) * max(0.0, y2 - y1)
    if inter <= 0.0:
        return 0.0
    area_a = max(0.0, a[2] - a[0]) * max(0.0, a[3] - a[1])
    area_b = max(0.0, b[2] - b[0]) * max(0.0, b[3] - b[1])
    return inter / max(area_a + area_b - inter, 1e-6)


def _containment_ratio(inner: Tuple[float, float, float, float], outer: Tuple[float, float, float, float]) -> float:
    x1 = max(inner[0], outer[0])
    y1 = max(inner[1], outer[1])
    x2 = min(inner[2], outer[2])
    y2 = min(inner[3], outer[3])
    inter = max(0.0, x2 - x1) * max(0.0, y2 - y1)
    area_in = max(1e-6, (inner[2] - inner[0]) * (inner[3] - inner[1]))
    return inter / area_in


def _decode_yolo_output(
    pred: np.ndarray,
    class_names: List[str],
    img_w: int,
    img_h: int,
    orig_w: int,
    orig_h: int,
    ratio: float,
    dw: float,
    dh: float,
    conf_thr: float,
    iou_thr: float,
) -> List[Tuple[float, float, float, float, float, str]]:
    """Standart YOLOv8 çıkış tensörünü ([1, 4+nc, N] veya [1, N, 4+nc]) NMS sonrası kutulara çevirir."""
    pred = np.asarray(pred, dtype=np.float32)
    if pred.ndim == 3:
        pred = pred[0]

    expected_cols = 4 + len(class_names)
    if pred.shape[0] == expected_cols and pred.shape[1] != expected_cols:
        pred = pred.T

    if pred.ndim != 2 or pred.shape[1] < 5:
        return []

    boxes_xywh = pred[:, :4]
    cls_scores = pred[:, 4:]
    cls_ids = np.argmax(cls_scores, axis=1)
    confs = cls_scores[np.arange(len(cls_ids)), cls_ids]

    keep = confs >= conf_thr
    if not np.any(keep):
        return []

    boxes_xywh = boxes_xywh[keep]
    cls_ids = cls_ids[keep]
    confs = confs[keep]

    if float(np.max(boxes_xywh[:, 2:4])) <= 2.0:
        boxes_xywh = boxes_xywh.copy()
        boxes_xywh[:, 0] *= img_w
        boxes_xywh[:, 2] *= img_w
        boxes_xywh[:, 1] *= img_h
        boxes_xywh[:, 3] *= img_h

    cx, cy, bw, bh = boxes_xywh[:, 0], boxes_xywh[:, 1], boxes_xywh[:, 2], boxes_xywh[:, 3]
    x1 = np.clip((cx - bw * 0.5 - dw) / ratio, 0, orig_w - 1)
    y1 = np.clip((cy - bh * 0.5 - dh) / ratio, 0, orig_h - 1)
    x2 = np.clip((cx + bw * 0.5 - dw) / ratio, 0, orig_w - 1)
    y2 = np.clip((cy + bh * 0.5 - dh) / ratio, 0, orig_h - 1)

    nms_boxes = np.stack([x1, y1, np.maximum(1.0, x2 - x1), np.maximum(1.0, y2 - y1)], axis=1).tolist()
    idxs = cv2.dnn.NMSBoxes(nms_boxes, confs.tolist(), conf_thr, iou_thr)
    if len(idxs) == 0:
        return []

    results: List[Tuple[float, float, float, float, float, str]] = []
    for idx in np.asarray(idxs).ravel():
        cid = int(cls_ids[idx])
        if 0 <= cid < len(class_names):
            results.append((
                float(x1[idx]),
                float(y1[idx]),
                float(x2[idx]),
                float(y2[idx]),
                float(confs[idx]),
                class_names[cid],
            ))
    return results


class OnnxYoloRunner:
    """
    Ultralytics YOLOv8 ONNX modelini (NCHW veya NHWC, normalize veya piksel kutu)
    otomatik algılayarak yüksek hızda çalıştıran hafif ONNXRuntime sarmalayıcısı.
    """

    def __init__(self, onnx_path: Path, class_names: List[str]) -> None:
        import onnxruntime as ort

        self.onnx_path = Path(onnx_path)
        self.class_names = list(class_names)

        providers = ["CUDAExecutionProvider", "CPUExecutionProvider"]
        avail = ort.get_available_providers()
        use_providers = [p for p in providers if p in avail] or ["CPUExecutionProvider"]

        sess_opts = ort.SessionOptions()
        sess_opts.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_ALL
        # Türkçe karakterli Windows yollarında (Masaüstü vb.) C++ fopen sorununu aşmak için bellekten yükle
        self.session = ort.InferenceSession(
            self.onnx_path.read_bytes(), sess_options=sess_opts, providers=use_providers
        )

        inp = self.session.get_inputs()[0]
        self.input_name = inp.name
        shape = list(inp.shape)

        if len(shape) == 4 and shape[1] == 3:
            self.is_nhwc = False
            self.img_h = int(shape[2]) if isinstance(shape[2], int) and shape[2] > 0 else 640
            self.img_w = int(shape[3]) if isinstance(shape[3], int) and shape[3] > 0 else 640
        else:
            self.is_nhwc = True
            self.img_h = int(shape[1]) if len(shape) == 4 and isinstance(shape[1], int) and shape[1] > 0 else 640
            self.img_w = int(shape[2]) if len(shape) == 4 and isinstance(shape[2], int) and shape[2] > 0 else 640

    def predict(
        self,
        frame_bgr: np.ndarray,
        conf_thr: float = 0.42,
        iou_thr: float = 0.45,
    ) -> List[Tuple[float, float, float, float, float, str]]:
        orig_h, orig_w = frame_bgr.shape[:2]
        lb, ratio, (dw, dh) = _letterbox(frame_bgr, (self.img_h, self.img_w))
        rgb = cv2.cvtColor(lb, cv2.COLOR_BGR2RGB).astype(np.float32) / 255.0

        if self.is_nhwc:
            tensor = np.expand_dims(rgb, axis=0)
        else:
            tensor = np.expand_dims(np.transpose(rgb, (2, 0, 1)), axis=0)

        outputs = self.session.run(None, {self.input_name: tensor})
        return _decode_yolo_output(
            outputs[0], self.class_names, self.img_w, self.img_h, orig_w, orig_h, ratio, dw, dh, conf_thr, iou_thr
        )


class TfliteYoloRunner:
    """Google LiteRT (ai-edge-litert / TFLite) üzerinden YOLOv8 banknot modelini çalıştırır."""

    def __init__(
        self,
        tflite_path: Path,
        class_names: List[str],
        use_letterbox: bool = False,
    ) -> None:
        from ai_edge_litert.interpreter import Interpreter

        self.tflite_path = Path(tflite_path)
        self.class_names = list(class_names)
        self.use_letterbox = bool(use_letterbox)
        # Türkçe karakterli Windows yollarında (Masaüstü vb.) sorun yaşamamak için model_content ile yükle
        self._model_bytes = self.tflite_path.read_bytes()
        self.interpreter = Interpreter(model_content=self._model_bytes, num_threads=4)
        self.interpreter.allocate_tensors()

        inp = self.interpreter.get_input_details()[0]
        out = self.interpreter.get_output_details()[0]
        self.input_index = inp["index"]
        self.output_index = out["index"]
        shape = list(inp["shape"])
        if len(shape) == 4 and shape[1] == 3:
            self.is_nhwc = False
            self.img_h, self.img_w = int(shape[2]), int(shape[3])
        else:
            self.is_nhwc = True
            self.img_h, self.img_w = int(shape[1]), int(shape[2])

    def predict(
        self,
        frame_bgr: np.ndarray,
        conf_thr: float = 0.24,
        iou_thr: float = 0.45,
    ) -> List[Tuple[float, float, float, float, float, str]]:
        orig_h, orig_w = frame_bgr.shape[:2]

        if self.use_letterbox:
            lb, ratio, (dw, dh) = _letterbox(frame_bgr, (self.img_h, self.img_w))
            rgb = cv2.cvtColor(lb, cv2.COLOR_BGR2RGB).astype(np.float32) / 255.0
            tensor = np.expand_dims(rgb if self.is_nhwc else np.transpose(rgb, (2, 0, 1)), axis=0)
            self.interpreter.set_tensor(self.input_index, tensor)
            self.interpreter.invoke()
            out_arr = self.interpreter.get_tensor(self.output_index)
            return _decode_yolo_output(
                out_arr, self.class_names, self.img_w, self.img_h, orig_w, orig_h, ratio, dw, dh, conf_thr, iou_thr
            )

        # Doğrudan 640x640 ölçekleme (orijinal ahmet0402/lira_detector eğitim/çıkarım biçimi)
        resized = cv2.resize(frame_bgr, (self.img_w, self.img_h), interpolation=cv2.INTER_LINEAR)
        rgb = cv2.cvtColor(resized, cv2.COLOR_BGR2RGB).astype(np.float32) / 255.0
        tensor = np.expand_dims(rgb if self.is_nhwc else np.transpose(rgb, (2, 0, 1)), axis=0)

        self.interpreter.set_tensor(self.input_index, tensor)
        self.interpreter.invoke()
        pred = np.asarray(self.interpreter.get_tensor(self.output_index), dtype=np.float32)
        if pred.ndim == 3:
            pred = pred[0]
        expected_cols = 4 + len(self.class_names)
        if pred.shape[0] == expected_cols and pred.shape[1] != expected_cols:
            pred = pred.T
        if pred.ndim != 2 or pred.shape[1] < 5:
            return []

        boxes_xywh = pred[:, :4]
        cls_scores = pred[:, 4:]
        cls_ids = np.argmax(cls_scores, axis=1)
        confs = cls_scores[np.arange(len(cls_ids)), cls_ids]
        keep = confs >= conf_thr
        if not np.any(keep):
            return []

        boxes_xywh = boxes_xywh[keep].copy()
        cls_ids = cls_ids[keep]
        confs = confs[keep]

        if float(np.max(boxes_xywh[:, 2:4])) <= 2.0:
            boxes_xywh[:, [0, 2]] *= float(orig_w)
            boxes_xywh[:, [1, 3]] *= float(orig_h)
        else:
            boxes_xywh[:, [0, 2]] *= float(orig_w) / float(self.img_w)
            boxes_xywh[:, [1, 3]] *= float(orig_h) / float(self.img_h)

        cx, cy, bw, bh = boxes_xywh[:, 0], boxes_xywh[:, 1], boxes_xywh[:, 2], boxes_xywh[:, 3]
        x1 = np.clip(cx - bw * 0.5, 0, orig_w - 1)
        y1 = np.clip(cy - bh * 0.5, 0, orig_h - 1)
        x2 = np.clip(cx + bw * 0.5, 0, orig_w - 1)
        y2 = np.clip(cy + bh * 0.5, 0, orig_h - 1)

        nms_boxes = np.stack([x1, y1, np.maximum(1.0, x2 - x1), np.maximum(1.0, y2 - y1)], axis=1).tolist()
        idxs = cv2.dnn.NMSBoxes(nms_boxes, confs.tolist(), conf_thr, iou_thr)
        if len(idxs) == 0:
            return []

        results: List[Tuple[float, float, float, float, float, str]] = []
        for idx in np.asarray(idxs).ravel():
            cid = int(cls_ids[idx])
            if 0 <= cid < len(self.class_names):
                results.append((
                    float(x1[idx]),
                    float(y1[idx]),
                    float(x2[idx]),
                    float(y2[idx]),
                    float(confs[idx]),
                    self.class_names[cid],
                ))
        return results


def crop_coin_for_cls(frame_bgr: np.ndarray, box: Tuple[float, float, float, float], size: int = 112) -> np.ndarray:
    """Parayı orijinal çözünürlükten %8 payla kare kırpar (eğik görünen para yuvarlağa açılır)."""
    x1, y1, x2, y2 = box
    cx, cy = 0.5 * (x1 + x2), 0.5 * (y1 + y2)
    w, h = max(4.0, (x2 - x1) * 1.08), max(4.0, (y2 - y1) * 1.08)
    M = np.array([[size / w, 0, size / 2 - cx * size / w], [0, size / h, size / 2 - cy * size / h]], dtype=np.float64)
    f = frame_bgr
    if max(w, h) > 2 * size:  # büyük parada örtüşme gürültüsünü önle
        x0, y0 = max(0, int(cx - w)), max(0, int(cy - h))
        k = size * 1.5 / max(w, h)
        f = cv2.resize(frame_bgr[y0 : int(cy + h) + 1, x0 : int(cx + w) + 1], None, fx=k, fy=k, interpolation=cv2.INTER_AREA)
        M = np.array(
            [[size / (w * k), 0, size / 2 - (cx - x0) * size / w], [0, size / (h * k), size / 2 - (cy - y0) * size / h]]
        )
    return cv2.warpAffine(f, M, (size, size), flags=cv2.INTER_LINEAR, borderMode=cv2.BORDER_REPLICATE)


def relative_size_features(boxes: List[Tuple[float, float, float, float]]) -> np.ndarray:
    """Her paranın karedeki medyan ve en büyük paraya göre log boyutu; tek para varsa (0, 0)."""
    if len(boxes) < 2:
        return np.zeros((len(boxes), 2), dtype=np.float32)
    d = np.log([max(x2 - x1, y2 - y1, 1.0) for x1, y1, x2, y2 in boxes])
    return np.stack([d - np.median(d), d - d.max()], axis=1).astype(np.float32) * 3.0


class CoinClsRunner:
    """2. aşama madeni para sınıflandırıcısı (egit_siniflandirici.py): kupürü yakın plandan okur."""

    CODES = ["5kr", "10kr", "25kr", "50kr", "1TL", "5TL"]
    # 5 TL yanlış okunursa toplam çok şişer; model bu kadar emin değilse ikinci tahmini kullanılır
    MIN_5TL_PROB = 0.50
    # Gerçek 5 TL'de kararsızlık yalnız 1 TL ile olur, ikisinin toplamı yüksektir. Toplam düşükse nesne para
    # değildir (ölçümde hep benek veya çizim çıktı) ve sayılmaz.
    BIMETAL_PROB = 0.88
    # Dedektör 5 TL'yi hiç görmeden eğitildi, puanı çoğu zaman 0.50'nin altında kalır. Karede net para yoksa
    # zayıf adaylar da okunur, ama yalnız sınıflandırıcı bu kadar emin 5 TL derse sayılır.
    WEAK_COIN_CONF = 0.30
    WEAK_5TL_PROB = 0.90

    def __init__(self, onnx_path: Path) -> None:
        import onnxruntime as ort

        self.session = ort.InferenceSession(onnx_path.read_bytes(), providers=["CPUExecutionProvider"])

    def classify(
        self, frame_bgr: np.ndarray, boxes: List[Tuple[float, float, float, float]]
    ) -> List[Tuple[str, float]]:
        """Her kutu için (kupür, olasılık); kupür boşsa nesne para sayılmamalıdır."""
        if not boxes:
            return []
        crops = np.stack([crop_coin_for_cls(frame_bgr, b) for b in boxes])
        x = (crops[..., ::-1].transpose(0, 3, 1, 2).astype(np.float32) / 255.0).copy()
        size = relative_size_features(boxes)
        # Paranın yönü belli olmadığı için düz ve baş aşağı okunup ortalaması alınır
        p = 0.0
        for view in (x, x[:, :, ::-1, ::-1].copy()):
            logits = self.session.run(None, {"goruntu": view, "boyut": size})[0]
            e = np.exp(logits - logits.max(axis=1, keepdims=True))
            p = p + 0.5 * e / e.sum(axis=1, keepdims=True)
        pair = p[:, 4] + p[:, -1]
        if p.shape[1] == 6:
            p[(p[:, 5] < self.MIN_5TL_PROB), 5] = 0.0
        out = [(self.CODES[int(i)], float(q[i])) for i, q in zip(p.argmax(axis=1), p)]
        return [("" if code == "5TL" and s < self.BIMETAL_PROB else code, prob) for (code, prob), s in zip(out, pair)]


class BanknoteClsRunner:
    """
    Aşama 2 Banknot Doğrulayıcı ve Yeniden Sınıflandırıcı (EchoVision YOLOv11n-cls, %97.2 Top-1).
    Aşama 1'in yakaladığı her banknot kutusunu kırpıp 5/10/20/50/100/200 TL arasında
    yüksek doğrulukla doğrular ve uzak masa mesafesindeki sınıf karışmalarını düzeltir.
    """

    def __init__(self, tflite_path: Path = DEFAULT_BANKNOTE_CLS_TFLITE) -> None:
        from ai_edge_litert.interpreter import Interpreter

        self.tflite_path = Path(tflite_path)
        self._model_bytes = self.tflite_path.read_bytes()
        self.interpreter = Interpreter(model_content=self._model_bytes, num_threads=4)
        self.interpreter.allocate_tensors()

        inp = self.interpreter.get_input_details()[0]
        out = self.interpreter.get_output_details()[0]
        self.input_index = inp["index"]
        self.output_index = out["index"]
        shape = list(inp["shape"])
        self.img_h = int(shape[1]) if len(shape) == 4 else 640
        self.img_w = int(shape[2]) if len(shape) == 4 else 640

    def classify_crop(self, crop_bgr: np.ndarray) -> Tuple[str, float, float]:
        """Dönüş: (top1_code, top1_prob, top2_prob)."""
        if crop_bgr is None or crop_bgr.size == 0:
            return "", 0.0, 0.0
        resized = cv2.resize(crop_bgr, (self.img_w, self.img_h), interpolation=cv2.INTER_LINEAR)
        rgb = cv2.cvtColor(resized, cv2.COLOR_BGR2RGB).astype(np.float32) / 255.0
        self.interpreter.set_tensor(self.input_index, np.expand_dims(rgb, axis=0))
        self.interpreter.invoke()
        probs = np.asarray(self.interpreter.get_tensor(self.output_index)[0], dtype=np.float32)
        if probs.size != len(BANKNOTE_CLS_CODES):
            return "", 0.0, 0.0
        order = np.argsort(probs)[::-1]
        best_i = int(order[0])
        second_p = float(probs[int(order[1])]) if order.size > 1 else 0.0
        return BANKNOTE_CLS_CODES[best_i], float(probs[best_i]), second_p


def _red_minus_green(frame_bgr: np.ndarray, box: Tuple[float, float, float, float]) -> float:
    """Kutunun iç bölgesinde parlaklıktan bağımsız kırmızı-yeşil farkı (yüzde, ortanca)."""
    x1, y1, x2, y2 = (int(v) for v in box)
    dx, dy = (x2 - x1) // 6, (y2 - y1) // 6
    px = frame_bgr[y1 + dy : y2 - dy, x1 + dx : x2 - dx].reshape(-1, 3).astype(np.float32)
    if px.size == 0:
        return 0.0
    return 100.0 * float(np.median((px[:, 2] - px[:, 1]) / (px.sum(axis=1) + 1.0)))


def _banknote_crop_color_and_texture(crop_bgr: np.ndarray, code: str) -> Tuple[float, float, float]:
    """
    Bir banknot kırpmasının:
    - color_match (0..1): TCMB E9 kupür rengiyle (50 TL turuncu, 100 TL mavi, 200 TL mor vb.) uyumu
    - top_sat (0..255): En doygun %40 piksellerin ortalama doygunluğu (beyaz kağıdı/gri masayı eler)
    - tex_energy: İç baskı/kabartma kenar yoğunluğu (düz tek renkli yüzeyleri eler)
    """
    if crop_bgr is None or crop_bgr.size == 0:
        return 0.0, 0.0, 0.0

    ch, cw = crop_bgr.shape[:2]
    # Kenarlardan %8 içeri kırp -> masa arka planı rengi bozmasın
    my, mx = max(2, int(ch * 0.08)), max(2, int(cw * 0.08))
    inner = crop_bgr[my : max(my + 4, ch - my), mx : max(mx + 4, cw - mx)]
    if inner.size == 0:
        inner = crop_bgr
    small = cv2.resize(inner, (128, 96), interpolation=cv2.INTER_AREA)

    # 1. Baskı dokusu (Sobel gradyan ortalaması)
    gray = cv2.cvtColor(small, cv2.COLOR_BGR2GRAY)
    gx = cv2.Sobel(gray, cv2.CV_32F, 1, 0, ksize=3) / 4.0
    gy = cv2.Sobel(gray, cv2.CV_32F, 0, 1, ksize=3) / 4.0
    tex_energy = float(np.mean(cv2.magnitude(gx, gy)))

    # 2. En doygun %40 mürekkep piksellerinin dairesel HSV Hue ortalaması
    hsv = cv2.cvtColor(small, cv2.COLOR_BGR2HSV)
    h_ch = hsv[:, :, 0].astype(np.float32)
    s_ch = hsv[:, :, 1].astype(np.float32)
    v_ch = hsv[:, :, 2].astype(np.float32)

    valid = (v_ch >= 35.0) & (v_ch <= 248.0)
    s_vals = s_ch[valid]
    h_vals = h_ch[valid]
    if s_vals.size < 30:
        return 0.0, 0.0, tex_energy

    s_thr = float(np.percentile(s_vals, 60))
    top_mask = s_vals >= max(s_thr, 1.0)
    s_top = s_vals[top_mask]
    if s_top.size == 0:
        return 0.0, 0.0, tex_energy
    h_top = h_vals[top_mask]
    top_sat = float(np.mean(s_top))

    spec = BANKNOTE_BY_CODE.get(code)
    if spec is None or top_sat < 16.0:
        return 0.0, top_sat, tex_energy

    rad = h_top * (2.0 * math.pi / 180.0)
    weights = np.maximum(s_top, 1.0)
    sin_m = float(np.sum(weights * np.sin(rad)))
    cos_m = float(np.sum(weights * np.cos(rad)))
    hue_deg = (math.degrees(math.atan2(sin_m, cos_m)) + 360.0) % 360.0

    dh = abs(hue_deg - spec.hue_deg) % 360.0
    hue_diff = min(dh, 360.0 - dh)
    sigma = max(26.0, spec.hue_sigma_deg * 1.20)
    color_match = math.exp(-0.5 * (hue_diff / sigma) ** 2)
    return color_match, top_sat, tex_energy


def _crop_banknote_context(
    frame_bgr: np.ndarray,
    x1: float,
    y1: float,
    x2: float,
    y2: float,
    scale: float = 1.28,
    square: bool = True,
) -> np.ndarray:
    """Banknot kutusunun çevresinden hafif bağlam paylı (kare veya dikdörtgen) kırpma alır."""
    fh, fw = frame_bgr.shape[:2]
    bw, bh = max(1.0, x2 - x1), max(1.0, y2 - y1)
    cx, cy = 0.5 * (x1 + x2), 0.5 * (y1 + y2)
    if square:
        side = max(bw, bh) * scale
        half_w = half_h = side * 0.5
    else:
        half_w = bw * scale * 0.5
        half_h = bh * scale * 0.5
    cx0, cy0 = max(0, int(round(cx - half_w))), max(0, int(round(cy - half_h)))
    cx1, cy1 = min(fw, int(round(cx + half_w))), min(fh, int(round(cy + half_h)))
    return frame_bgr[cy0:cy1, cx0:cx1]


def _gentle_wb_crop(crop_bgr: np.ndarray) -> Tuple[np.ndarray, bool]:
    """
    Sıcak/sarı oda ışığında banknot kağıdındaki sarı kaymayı (p96 beyaz vurgusundan)
    yumuşak ve sınırlı biçimde nötralize eder (50/100/200 TL'nin 5 TL sanılmasını önler).
    """
    if crop_bgr is None or crop_bgr.size == 0:
        return crop_bgr, False
    small = cv2.resize(crop_bgr, (96, 96), interpolation=cv2.INTER_AREA).astype(np.float32)
    p96 = np.percentile(small.reshape(-1, 3), 96, axis=0)  # B, G, R
    b96, g96, r96 = float(p96[0]), float(p96[1]), float(p96[2])
    if b96 < 25.0 or r96 < 25.0:
        return crop_bgr, False
    if (r96 / max(b96, 1.0)) < 1.18:
        return crop_bgr, False
    target = (b96 + g96 + r96) / 3.0
    gains = np.clip(target / np.maximum(p96, 1.0), 0.76, 1.38).astype(np.float32)
    out = np.clip(crop_bgr.astype(np.float32) * gains.reshape(1, 1, 3), 0, 255).astype(np.uint8)
    return out, True


def _propose_folded_banknotes(
    frame_bgr: np.ndarray,
    existing_boxes: List[Tuple[float, float, float, float]],
) -> List[Tuple[float, float, float, float]]:
    """
    İkiye/dörde katlandığı veya 50 TL gibi zor ışıkta kaldığı için Aşama-1 YOLO'nun
    kaçırdığı banknotları renk + yerel arka plan farkı konturlarıyla aday kutu olarak bulur.
    """
    fh, fw = frame_bgr.shape[:2]
    scale = min(1.0, 480.0 / max(fh, fw))
    sw, sh = max(64, int(round(fw * scale))), max(64, int(round(fh * scale)))
    small = cv2.resize(frame_bgr, (sw, sh), interpolation=cv2.INTER_AREA)

    lab = cv2.cvtColor(small, cv2.COLOR_BGR2LAB).astype(np.float32)
    # Kenar şeridinden yerel masa arka plan rengini tahmin et
    m = max(6, min(sw, sh) // 20)
    border = np.concatenate([
        lab[:m, :, :].reshape(-1, 3),
        lab[sh - m :, :, :].reshape(-1, 3),
        lab[:, :m, :].reshape(-1, 3),
        lab[:, sw - m :, :].reshape(-1, 3),
    ], axis=0)
    bg_med = np.median(border, axis=0)

    dl = np.abs(lab[:, :, 0] - bg_med[0])
    da = lab[:, :, 1] - bg_med[1]
    db = lab[:, :, 2] - bg_med[2]
    dist_bg = np.sqrt((0.75 * dl) ** 2 + (2.0 * da) ** 2 + (2.0 * db) ** 2)

    p25, p50 = np.percentile(dist_bg[::2, ::2], [25, 50])
    spread = max(2.0, float(p50 - p25))
    thr = float(np.clip(p50 + 4.0 * spread, 18.0, 42.0))
    mask = (dist_bg >= thr).astype(np.uint8) * 255

    # Kenar bilgisiyle destekle (masa rengine yakın 50 TL için)
    gray = cv2.cvtColor(small, cv2.COLOR_BGR2GRAY)
    edges = cv2.Canny(cv2.GaussianBlur(gray, (5, 5), 0), 32, 96)
    edges_c = cv2.morphologyEx(edges, cv2.MORPH_CLOSE, cv2.getStructuringElement(cv2.MORPH_RECT, (7, 7)), iterations=2)

    combined = cv2.bitwise_or(mask, edges_c)
    combined = cv2.morphologyEx(combined, cv2.MORPH_OPEN, cv2.getStructuringElement(cv2.MORPH_RECT, (5, 5)))
    combined = cv2.morphologyEx(combined, cv2.MORPH_CLOSE, cv2.getStructuringElement(cv2.MORPH_RECT, (9, 9)))

    cnts, _ = cv2.findContours(combined, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    small_area = float(sw * sh)
    proposals: List[Tuple[float, float, float, float, float]] = []

    for cnt in cnts:
        area = float(cv2.contourArea(cnt))
        area_ratio = area / small_area
        # Katlı yarım/çeyrek banknot (%2.2) ile tam banknot (%62) arası
        if not (0.022 <= area_ratio <= 0.62):
            continue

        hull_area = float(cv2.contourArea(cv2.convexHull(cnt)))
        solidity = area / max(hull_area, 1.0)
        if solidity < 0.72:
            continue

        x, y, bw, bh = cv2.boundingRect(cnt)
        aspect = max(bw, bh) / max(min(bw, bh), 1)
        # Kareye yakın katlı banknot (~1.0) ile tam uzun banknot (~2.8) arası
        if not (0.65 <= aspect <= 3.10):
            continue

        box = (x / scale, y / scale, (x + bw) / scale, (y + bh) / scale)
        if any(_box_iou(box, ex) > 0.30 for ex in existing_boxes):
            continue
        proposals.append((*box, area_ratio))

    # En büyük 3 adayı döndür (hız için)
    proposals.sort(key=lambda t: t[4], reverse=True)
    return [p[:4] for p in proposals[:3]]


def ensure_banknote_onnx(
    tflite_path: Path = DEFAULT_BANKNOTE_TFLITE,
    onnx_path: Path = DEFAULT_BANKNOTE_ONNX,
) -> Optional[Path]:
    """Banknot TFLite modelini ilk açılışta tek seferliğine hızlı ONNX'e çevirir."""
    if onnx_path.exists() and onnx_path.stat().st_size > 100_000:
        return onnx_path
    if not tflite_path.exists() or tflite_path.stat().st_size < 100_000:
        return None
    try:
        import tflite2onnx

        tflite2onnx.convert(str(tflite_path), str(onnx_path))
        if onnx_path.exists() and onnx_path.stat().st_size > 100_000:
            return onnx_path
    except Exception as exc:
        print(f"[YOLO] Banknot tflite->onnx donusum uyarisi: {exc}")
    return None


class YoloMoneyDetector:
    """
    A4 veya kalibrasyon gerektirmeden gerçek Türk Lirası madeni paralarını
    ve banknotlarını derin öğrenme (YOLOv8) ile doğrudan tanıyan birleşik motor.
    """

    # SIFT ile doğrulanamayan banknot için gereken en düşük model güveni
    UNVERIFIED_NOTE_CONF = 0.93

    def __init__(
        self,
        coin_pt_path: Path = DEFAULT_COIN_PT,
        coin_onnx_path: Path = DEFAULT_COIN_ONNX,
        banknote_tflite_path: Path = DEFAULT_BANKNOTE_TFLITE,
        banknote_onnx_path: Path = DEFAULT_BANKNOTE_ONNX,
        banknote_cls_tflite_path: Path = DEFAULT_BANKNOTE_CLS_TFLITE,
        banknote_sift_path: Path = DEFAULT_E9_SIFT_BANK,
        coin_conf: float = 0.40,
        banknote_conf: float = 0.10,
        iou_thr: float = 0.45,
    ) -> None:
        self.coin_conf = float(coin_conf)
        self.banknote_conf = float(banknote_conf)
        self.iou_thr = float(iou_thr)

        self._coin_yolo = None
        self._coin_onnx: Optional[OnnxYoloRunner] = None
        self._coin_names: Dict[int, str] = {}
        self._banknote_runner: Optional[OnnxYoloRunner | TfliteYoloRunner] = None
        self._banknote_cls: Optional[BanknoteClsRunner] = None
        self._banknote_sift: Optional[BanknoteSiftVerifier] = None
        self._device: str = "cpu"
        self.load_errors: List[str] = []

        # Çoklu kare SIFT-kilitli oylama + anlık titreme engelleyici zamansal hafıza
        self._prev_gray_small: Optional[np.ndarray] = None
        self._held_notes: List[Dict[str, object]] = []
        self._frame_counter: int = 0

        self._init_models(
            coin_pt_path,
            coin_onnx_path,
            banknote_tflite_path,
            banknote_onnx_path,
            banknote_cls_tflite_path,
            banknote_sift_path,
        )

    def _init_models(
        self,
        coin_pt_path: Path,
        coin_onnx_path: Path,
        banknote_tflite_path: Path,
        banknote_onnx_path: Path,
        banknote_cls_tflite_path: Path,
        banknote_sift_path: Path,
    ) -> None:
        os.environ.setdefault("TORCH_FORCE_NO_WEIGHTS_ONLY_LOAD", "1")
        self._device = "cpu"

        # 1. Madeni para YOLOv8 modeli (önce hızlı ve bağımsız ONNX + JSON sınıf haritası)
        if coin_onnx_path.exists() and coin_onnx_path.stat().st_size > 100_000:
            try:
                names_dict: Dict[int, str] = {}
                if DEFAULT_COIN_NAMES.exists():
                    raw_map = json.loads(DEFAULT_COIN_NAMES.read_text(encoding="utf-8"))
                    names_dict = {int(k): str(v) for k, v in raw_map.items()}
                elif coin_pt_path.exists():
                    from ultralytics import YOLO

                    tmp_m = YOLO(str(coin_pt_path))
                    raw_n = tmp_m.names
                    names_dict = raw_n if isinstance(raw_n, dict) else {i: n for i, n in enumerate(raw_n)}
                else:
                    names_dict = {0: "10", 1: "100", 2: "25", 3: "5", 4: "50"}

                class_list = [names_dict[i] for i in sorted(names_dict.keys())]
                self._coin_names = names_dict
                self._coin_onnx = OnnxYoloRunner(coin_onnx_path, class_list)
            except Exception as exc:
                self.load_errors.append(f"Coin ONNX: {exc}")
                print(f"[YOLO] UYARI: {coin_onnx_path.name} yuklenemedi, eski modele donuluyor: {exc}")

        self._coin_cls: Optional[CoinClsRunner] = None
        if self._coin_onnx is not None and DEFAULT_COIN_CLS_ONNX.exists():
            try:
                self._coin_cls = CoinClsRunner(DEFAULT_COIN_CLS_ONNX)
                # Kupürü artık 2. aşama okuyor; dedektörden yalnız konum istendiği için eşik düşebilir
                self.coin_conf = min(self.coin_conf, 0.20)
            except Exception as exc:
                self.load_errors.append(f"Coin CLS: {exc}")
                print(f"[YOLO] UYARI: madeni para siniflandiricisi yuklenemedi: {exc}")

        if self._coin_onnx is None and coin_pt_path.exists() and coin_pt_path.stat().st_size > 100_000:
            try:
                import torch
                from ultralytics import YOLO

                self._device = "cuda:0" if torch.cuda.is_available() else "cpu"
                self._coin_yolo = YOLO(str(coin_pt_path))
                names = self._coin_yolo.names
                self._coin_names = names if isinstance(names, dict) else {i: n for i, n in enumerate(names)}
            except Exception as exc:
                self.load_errors.append(f"Coin PT: {exc}")

        # 2. Banknot Aşama-1 dedektörü (doğrudan 640x640 stretch ölçekleme + 0.24 eşik)
        if banknote_tflite_path.exists() and banknote_tflite_path.stat().st_size > 100_000:
            try:
                self._banknote_runner = TfliteYoloRunner(
                    banknote_tflite_path, BANKNOTE_TFLITE_LABELS, use_letterbox=False
                )
            except Exception as exc:
                self.load_errors.append(f"Banknote TFLite: {exc}")

        if self._banknote_runner is None:
            bn_onnx = ensure_banknote_onnx(banknote_tflite_path, banknote_onnx_path)
            if bn_onnx is not None:
                try:
                    self._banknote_runner = OnnxYoloRunner(bn_onnx, BANKNOTE_TFLITE_LABELS)
                except Exception as exc:
                    self.load_errors.append(f"Banknote ONNX: {exc}")

        # 3. Banknot Aşama-2 sınıflandırıcısı (EchoVision YOLOv11n-cls, %97.2 Top-1)
        if banknote_cls_tflite_path.exists() and banknote_cls_tflite_path.stat().st_size > 100_000:
            try:
                self._banknote_cls = BanknoteClsRunner(banknote_cls_tflite_path)
            except Exception as exc:
                self.load_errors.append(f"Banknote CLS: {exc}")

        # 4. Banknot Aşama-3 resmi TCMB E9 12-yüz RootSIFT + RANSAC geometrik doğrulayıcı
        if banknote_sift_path.exists() and banknote_sift_path.stat().st_size > 10_000:
            try:
                verifier = BanknoteSiftVerifier(bank_path=banknote_sift_path)
                if verifier.is_ready:
                    self._banknote_sift = verifier
            except Exception as exc:
                self.load_errors.append(f"Banknote SIFT: {exc}")

    @property
    def is_ready(self) -> bool:
        return (
            (self._coin_onnx is not None)
            or (self._coin_yolo is not None)
            or (self._banknote_runner is not None)
            or (self._banknote_sift is not None)
        )

    @property
    def status_summary(self) -> str:
        parts = []
        if self._coin_onnx is not None or self._coin_yolo is not None:
            parts.append("Madeni")
        if self._banknote_runner is not None or self._banknote_sift is not None:
            if self._banknote_sift is not None and self._banknote_cls is not None:
                parts.append("Banknot-3A+E9-SIFT")
            elif self._banknote_sift is not None:
                parts.append("Banknot+E9-SIFT")
            elif self._banknote_cls is not None:
                parts.append("Banknot-2A")
            else:
                parts.append("Banknot")
        if not parts:
            return "YOLO modeli yuklenemedi"
        dev = "GPU" if "cuda" in self._device else "ONNX+LiteRT"
        return f"YOLOv8+v11+SIFT Aktif ({'+'.join(parts)} · {dev})"

    def reset_temporal(self) -> None:
        """Zamansal banknot hafızasını temizler (mod değişimi / tek fotoğraf analizi / oturum sıfırlama)."""
        self._held_notes.clear()
        self._prev_gray_small = None
        self._frame_counter = 0

    def detect(self, frame_bgr: np.ndarray) -> Tuple[List[DetectedCoin], List[DetectedBanknote]]:
        """Tek bir kamera karesinden tüm madeni para ve banknotları doğrudan algılar."""
        self._frame_counter += 1
        fh, fw = frame_bgr.shape[:2]
        frame_area = float(max(1, fh * fw))
        # (x1, y1, x2, y2, conf, code, is_sift_locked)
        raw_banknotes: List[Tuple[float, float, float, float, float, str, bool]] = []
        raw_coins: List[Tuple[float, float, float, float, float, str]] = []

        # 0. Madeni para ham tahminlerini önce al (böylece katlı banknot kontur araması paraları hariç tutar)
        if self._coin_onnx is not None:
            for x1, y1, x2, y2, conf, raw_name in self._coin_onnx.predict(
                frame_bgr, conf_thr=self.coin_conf, iou_thr=0.60  # üst üste duran aynı tür paralar elenmesin
            ):
                code = normalize_coin_label(raw_name)
                if code and code in COIN_BY_CODE:
                    raw_coins.append((x1, y1, x2, y2, conf, code))
        elif self._coin_yolo is not None:
            preds = self._coin_yolo.predict(
                frame_bgr,
                imgsz=640,
                conf=self.coin_conf,
                iou=self.iou_thr,
                device=self._device,
                verbose=False,
            )
            if preds and preds[0].boxes is not None:
                boxes = preds[0].boxes
                xyxy = boxes.xyxy.cpu().numpy()
                confs = boxes.conf.cpu().numpy()
                clss = boxes.cls.cpu().numpy()
                for box, conf, cid in zip(xyxy, confs, clss):
                    raw_name = self._coin_names.get(int(cid), str(int(cid)))
                    code = normalize_coin_label(raw_name)
                    if code and code in COIN_BY_CODE:
                        raw_coins.append((
                            float(box[0]),
                            float(box[1]),
                            float(box[2]),
                            float(box[3]),
                            float(conf),
                            code,
                        ))

        # Düşük eşik yalnız gerçek para sahnesinde geçerli: karede net tanınan tek para bile yoksa
        # zayıf adaylar büyük olasılıkla başka yuvarlak nesnelerdir (ayakkabı burnu, düğme, banknot deseni)
        weak_coins = self._coin_cls is not None and max((c[4] for c in raw_coins), default=0.0) < 0.50
        if weak_coins:
            raw_coins = [c for c in raw_coins if c[4] >= CoinClsRunner.WEAK_COIN_CONF]

        confident_coin_boxes = [c[:4] for c in raw_coins if c[4] >= 0.55]

        # 0B. Üst üste duranlar dahil bütün banknotları gravür deseninden tek tek bul
        stacked: List[Tuple[Tuple[float, float, float, float], str, float, np.ndarray]] = []
        if self._banknote_sift is not None:
            hits = self._banknote_sift.find_all(frame_bgr)
            if len(hits) == 1:
                # Tek banknotta ikinci görüş: ortak portre yüzünden 200 TL'nin 100 TL okunmasını önler
                q = hits[0][3]
                crop = frame_bgr[
                    max(0, int(q[:, 1].min())) : min(fh, int(q[:, 1].max()) + 1),
                    max(0, int(q[:, 0].min())) : min(fw, int(q[:, 0].max()) + 1),
                ]
                m = self._banknote_sift.verify_crop(crop) if min(crop.shape[:2]) >= 28 else None
                if m is not None and m.code != hits[0][0] and m.weighted_inliers >= 9.5 and m.raw_inliers >= 10 and m.ratio >= 1.32:
                    hits = [(m.code, m.weighted_inliers, m.raw_inliers, q)]
            single = len(hits) == 1
            hits += self._banknote_sift.find_missed(
                frame_bgr, [t[0] for t in hits], [t[3] for t in hits], [c[:4] for c in raw_coins]
            )
            for code, _, n_match, quad in hits:
                if code not in BANKNOTE_BY_CODE:
                    continue
                q = np.clip(quad, [0, 0], [fw - 1, fh - 1]).astype(np.float32)
                bx = (float(q[:, 0].min()), float(q[:, 1].min()), float(q[:, 0].max()), float(q[:, 1].max()))
                # 100 TL mavidir; tek başına duran pembe/kırmızı bir "100 TL" büyük olasılıkla 200 TL'dir
                if code == "100TL" and single and _red_minus_green(frame_bgr, bx) > 7.0:
                    continue
                stacked.append((bx, code, min(0.99, 0.80 + 0.004 * n_match), q))

        def _explained(b) -> bool:
            """Kutu, desenle zaten bulunmuş banknot(lar)a mı ait? (ör. YOLO'nun tüm yığını saran kutusu)"""
            return any(
                _box_iou(b[:4], s[0]) > 0.30
                or _containment_ratio(b[:4], s[0]) > 0.50
                or _containment_ratio(s[0], b[:4]) > 0.60
                # Aynı kupürün az örtüşen kutusu, banknotun kenarını ikinci kez sayan kutudur
                or (len(b) > 5 and b[5] == s[1] and _containment_ratio(b[:4], s[0]) > 0.12)
                for s in stacked
            )

        # 1. Banknot tespiti (Aşama-1 esnek yakalama + sıcak ışık WB + yakınlaştırmalı doğrulama + Aşama-2 kare bağlam füzyonu)
        if self._banknote_runner is not None:
            stage1_preds = self._banknote_runner.predict(
                frame_bgr, conf_thr=self.banknote_conf, iou_thr=self.iou_thr
            )
            stage1_preds.sort(key=lambda t: t[4], reverse=True)
            dedup_s1: List[Tuple[float, float, float, float, float, str]] = []
            for cand in stage1_preds:
                if any(
                    _box_iou(cand[:4], prev[:4]) > 0.45
                    or _containment_ratio(cand[:4], prev[:4]) > 0.72
                    or _containment_ratio(prev[:4], cand[:4]) > 0.78
                    for prev in dedup_s1
                ):
                    continue
                if not _explained(cand):
                    dedup_s1.append(cand)

            for x1, y1, x2, y2, s1_conf, raw_name in dedup_s1:
                s1_code = normalize_banknote_label(raw_name)
                if not s1_code or s1_code not in BANKNOTE_BY_CODE:
                    continue

                bw = x2 - x1
                bh = y2 - y1
                box_area = bw * bh
                full_frame = (box_area / frame_area) > 0.92
                if bw < 28 or bh < 28:
                    continue

                tight_crop = frame_bgr[max(0, int(y1)) : min(fh, int(y2)), max(0, int(x1)) : min(fw, int(x2))]
                pad_crop = _crop_banknote_context(frame_bgr, x1, y1, x2, y2, scale=1.14, square=False)
                col_s1, top_sat, tex_e = _banknote_crop_color_and_texture(tight_crop, s1_code)

                # Düz / dokusuz masa yansımalarını anında ele
                if tex_e < 4.0 and s1_conf < 0.75:
                    continue

                final_code = s1_code
                final_conf = s1_conf
                sift_locked = False

                # Aşama-3 (Resmi TCMB E9 RootSIFT + RANSAC geometrik gravür kilidi) -> dönme, ışık, katlanmaya duyarsız!
                sift_m = self._banknote_sift.verify_crop(pad_crop) if self._banknote_sift is not None else None
                if sift_m is not None and sift_m.code in BANKNOTE_BY_CODE:
                    sift_strong = (
                        sift_m.weighted_inliers >= 9.5
                        and sift_m.raw_inliers >= 10
                        and sift_m.ratio >= 1.32
                    )
                    sift_agrees = (
                        sift_m.code == s1_code
                        and sift_m.weighted_inliers >= 5.5
                        and sift_m.raw_inliers >= 8
                        and sift_m.ratio >= 1.15
                    )
                    if sift_strong or sift_agrees:
                        final_code = sift_m.code
                        final_conf = max(sift_m.confidence, s1_conf if sift_m.code == s1_code else 0.0)
                        sift_locked = True

                # Kareyi tümüyle kaplayan kutu ancak gravür kilidiyle banknottur (yoksa renkli masa örtüsü)
                if full_frame and not sift_locked:
                    continue

                if not sift_locked:
                    sq_crop = _crop_banknote_context(frame_bgr, x1, y1, x2, y2, scale=1.28, square=True)
                    s2_cached: Optional[Tuple[str, float, float]] = None

                    if s1_conf >= 0.42 and s1_code == "5TL":
                        # Aşama-1 sıcak oda ışığında 20/50/100/200 TL'yi 5 TL'ye kaydırabilir -> beyaz dengeli doğrulama
                        wb_sq, was_warm = _gentle_wb_crop(sq_crop)
                        if was_warm:
                            z_preds = self._banknote_runner.predict(wb_sq, conf_thr=0.35, iou_thr=self.iou_thr)
                            if z_preds:
                                z_code = normalize_banknote_label(z_preds[0][5])
                                if z_code and z_code != "5TL" and z_preds[0][4] >= 0.42:
                                    final_code = z_code
                                    final_conf = max(z_preds[0][4], 0.55)
                        if final_code == "5TL" and self._banknote_cls is not None:
                            s2_cached = self._banknote_cls.classify_crop(sq_crop)
                            s2_code, p1, p2 = s2_cached
                            if s2_code and s2_code != "5TL" and p1 >= 0.48 and (p1 - p2) >= 0.14:
                                final_code = s2_code
                                final_conf = 0.35 * s1_conf + 0.65 * p1

                    elif s1_conf >= 0.42:
                        # Aşama-1 emin: birincildir; Aşama-2'nin 50/200 TL'yi 10 TL'ye bozmasına izin verme!
                        if self._banknote_cls is not None:
                            s2_cached = self._banknote_cls.classify_crop(sq_crop)
                            s2_code, p1, p2 = s2_cached
                            margin = p1 - p2
                            if s2_code == s1_code:
                                final_conf = max(s1_conf, p1)
                            elif s1_code == "10TL" and s2_code == "200TL" and p1 >= 0.80 and margin >= 0.50:
                                final_code = "200TL"
                                final_conf = 0.35 * s1_conf + 0.65 * p1
                            elif s1_conf < 0.68 and s2_code in ("100TL", "200TL", "20TL") and p1 >= 0.80 and margin >= 0.50:
                                final_code = s2_code
                                final_conf = 0.35 * s1_conf + 0.65 * p1

                    else:
                        # Düşük güvenli / katlı / uzak Aşama-1 (0.10 <= s1_conf < 0.42):
                        # SIFT kilitlenmediyse siyah-beyaz yazılı defter/kağıtları elemek için mürekkep doygunluğu şart!
                        if top_sat < 20.0:
                            continue
                        accepted = False
                        z_crop = _crop_banknote_context(frame_bgr, x1, y1, x2, y2, scale=1.45, square=True)
                        z_wb, _ = _gentle_wb_crop(z_crop)
                        z_preds = self._banknote_runner.predict(z_wb, conf_thr=0.38, iou_thr=self.iou_thr)
                        if z_preds and tex_e >= 4.5:
                            z_code = normalize_banknote_label(z_preds[0][5])
                            if z_code and z_code in BANKNOTE_BY_CODE:
                                final_code = z_code
                                final_conf = max(s1_conf, z_preds[0][4] * 0.90)
                                accepted = True

                        if not accepted and self._banknote_cls is not None:
                            s2_cached = self._banknote_cls.classify_crop(sq_crop)
                            s2_code, p1, p2 = s2_cached
                            margin = p1 - p2
                            if s2_code == s1_code and p1 >= 0.36 and margin >= 0.14 and tex_e >= 4.2 and top_sat >= 22.0:
                                final_code = s1_code
                                final_conf = 0.35 * s1_conf + 0.65 * p1
                                accepted = True
                            elif s2_code and p1 >= 0.64 and margin >= 0.30 and tex_e >= 4.8 and top_sat >= 22.0:
                                if s1_code in ("50TL", "200TL") and s2_code == "10TL" and s1_conf >= 0.22:
                                    final_code = s1_code
                                    final_conf = max(s1_conf, 0.45)
                                else:
                                    final_code = s2_code
                                    final_conf = 0.30 * s1_conf + 0.70 * p1
                                accepted = True

                        if not accepted and s1_conf >= 0.22 and tex_e >= 6.5 and top_sat >= 22.0 and col_s1 >= 0.45:
                            accepted = True

                        if not accepted:
                            continue

                    # Bulanık karelerde 20 TL'nin benzersiz yeşil mürekkep koruması (SIFT eşiğe ulaşamazsa bile!)
                    if final_code in ("50TL", "5TL", "10TL") and final_conf < 0.88:
                        wb_tight, _ = _gentle_wb_crop(tight_crop)
                        g_match, g_sat, _ = _banknote_crop_color_and_texture(wb_tight, "20TL")
                        sift_leans_20 = bool(sift_m is not None and sift_m.code == "20TL" and sift_m.raw_inliers >= 5)
                        s2_leans_20 = bool(s2_cached is not None and s2_cached[0] == "20TL" and s2_cached[1] >= 0.35)
                        if g_match >= 0.62 and g_sat >= 26.0 and (sift_leans_20 or s2_leans_20):
                            final_code = "20TL"
                            final_conf = max(final_conf, 0.72)

                raw_banknotes.append((x1, y1, x2, y2, final_conf, final_code, sift_locked))

        # 1B. Katlı / 20 TL / 50 TL Banknot Kontur Destekleyicisi (madeni paraları ve mevcut banknotları hariç tutar)
        if self._banknote_sift is not None or self._banknote_runner is not None or self._banknote_cls is not None:
            exclude_boxes = [b[:4] for b in raw_banknotes] + confident_coin_boxes
            for px1, py1, px2, py2 in _propose_folded_banknotes(frame_bgr, exclude_boxes):
                if _explained((px1, py1, px2, py2)):
                    continue
                tight = frame_bgr[max(0, int(py1)) : min(fh, int(py2)), max(0, int(px1)) : min(fw, int(px2))]
                if tight.size == 0:
                    continue
                _, top_sat, tex_e = _banknote_crop_color_and_texture(tight, "50TL")
                # Hızlı ön filtre: düz masa, boş A4 veya tek renkli yapışkan not kağıtlarını 0.5 ms'de ele
                if tex_e < 5.5 or top_sat < 16.0:
                    continue

                matched = False
                # Önce kesin E9 RootSIFT + RANSAC ile kontrol et
                if self._banknote_sift is not None:
                    pad_p = _crop_banknote_context(frame_bgr, px1, py1, px2, py2, scale=1.15, square=False)
                    sm = self._banknote_sift.verify_crop(pad_p)
                    if (
                        sm is not None
                        and sm.code in BANKNOTE_BY_CODE
                        and sm.weighted_inliers >= 10.0
                        and sm.raw_inliers >= 11
                        and sm.ratio >= 1.38
                    ):
                        raw_banknotes.append((px1, py1, px2, py2, sm.confidence, sm.code, True))
                        matched = True

                if not matched and self._banknote_runner is not None:
                    z_crop = _crop_banknote_context(frame_bgr, px1, py1, px2, py2, scale=1.45, square=True)
                    z_wb, _ = _gentle_wb_crop(z_crop)
                    z_preds = self._banknote_runner.predict(z_wb, conf_thr=0.45, iou_thr=self.iou_thr)
                    if z_preds:
                        z_code = normalize_banknote_label(z_preds[0][5])
                        if z_code and z_code in BANKNOTE_BY_CODE:
                            raw_banknotes.append((px1, py1, px2, py2, z_preds[0][4] * 0.88, z_code, False))
                            matched = True

                if not matched and self._banknote_cls is not None:
                    sq = _crop_banknote_context(frame_bgr, px1, py1, px2, py2, scale=1.28, square=True)
                    s2_code, p1, p2 = self._banknote_cls.classify_crop(sq)
                    if s2_code and p1 >= 0.58 and (p1 - p2) >= 0.26:
                        col_match, ts, te = _banknote_crop_color_and_texture(tight, s2_code)
                        if col_match >= 0.42 and ts >= 24.0 and te >= 6.5:
                            raw_banknotes.append((px1, py1, px2, py2, p1 * 0.88, s2_code, False))

        # 1C. Maskelenmiş Tam-Kare E9 RootSIFT + RANSAC Kurtarma (YOLO ve konturun tamamen kaçırdığı dönük/katlı 20 TL vb.)
        if self._banknote_sift is not None and not stacked and len(raw_banknotes) == 0:
            mask_boxes = [b[:4] for b in raw_banknotes] + confident_coin_boxes
            rec = self._banknote_sift.locate_in_frame(frame_bgr, exclude_boxes=mask_boxes, max_side=500)
            if rec is not None and rec.box_xyxy is not None and rec.code in BANKNOTE_BY_CODE:
                rx1, ry1, rx2, ry2 = rec.box_xyxy
                rcrop = frame_bgr[max(0, int(ry1)) : min(fh, int(ry2)), max(0, int(rx1)) : min(fw, int(rx2))]
                _, _, r_tex = _banknote_crop_color_and_texture(rcrop, rec.code)
                if r_tex >= 4.5 and not any(_box_iou(rec.box_xyxy, b[:4]) > 0.35 for b in raw_banknotes):
                    raw_banknotes.append((rx1, ry1, rx2, ry2, rec.confidence, rec.code, True))

        # Banknot modelleri düz renkli zeminleri (mavi örtü -> 100 TL) yüksek güvenle banknot sanabiliyor.
        # E9 gravürü doğrulanmayan aday, ancak model çok eminse ve içinde madeni para yoksa kabul edilir.
        def _plausible(b: Tuple[float, float, float, float, float, str, bool]) -> bool:
            if b[6]:
                return True
            n_in = sum(1 for c in raw_coins if c[4] >= 0.5 and _containment_ratio(c[:4], b[:4]) > 0.6)
            return b[4] >= self.UNVERIFIED_NOTE_CONF and n_in < 1

        raw_banknotes = [b for b in raw_banknotes if _plausible(b)]

        # Son çapraz NMS (örtüşen + aynı banknot içindeki iç içe alt kutuları temizle; SIFT kilitli olanlara öncelik)
        raw_banknotes.sort(key=lambda t: (1 if t[6] else 0, t[4]), reverse=True)
        kept_notes_raw: List[Tuple[float, float, float, float, float, str, bool]] = []
        for cand in raw_banknotes:
            if any(
                _box_iou(cand[:4], prev[:4]) > 0.45
                or _containment_ratio(cand[:4], prev[:4]) > 0.72
                or _containment_ratio(prev[:4], cand[:4]) > 0.78
                for prev in kept_notes_raw
            ):
                continue
            kept_notes_raw.append(cand)

        # Desenle bulunanlar kendi aralarında elenmez: üst üste iki banknotun kutuları doğal olarak örtüşür
        kept_notes_raw = [k for k in kept_notes_raw if not _explained(k)]
        quads: List[Optional[np.ndarray]] = [None] * len(kept_notes_raw) + [s[3] for s in stacked]
        kept_notes_raw += [(*s[0], s[2], s[1], True) for s in stacked]

        banknotes: List[DetectedBanknote] = []
        for (x1, y1, x2, y2, conf, code, sift_locked), quad in zip(kept_notes_raw, quads):
            spec = BANKNOTE_BY_CODE[code]
            box_pts = np.array([[x1, y1], [x2, y1], [x2, y2], [x1, y2]], dtype=np.float32) if quad is None else quad
            banknotes.append(
                DetectedBanknote(
                    cx=0.5 * (x1 + x2),
                    cy=0.5 * (y1 + y2),
                    width_mm=spec.width_mm,
                    length_mm=spec.length_mm,
                    angle_deg=0.0,
                    box_points=box_pts,
                    rectangularity=1.0,
                    code=spec.code,
                    label=spec.label,
                    value_tl=spec.value_tl,
                    confidence=conf,
                    color_features={"yolo": 1.0, "sift": 1.0 if sift_locked else 0.0},
                )
            )

        # 2. Madeni paralarda en-boy kontrolü + banknot içi sahte tespit filtresi + sınıflar arası NMS
        raw_coins.sort(key=lambda t: t[4], reverse=True)
        kept_coins_raw: List[Tuple[float, float, float, float, float, str]] = []
        for cand in raw_coins:
            x1, y1, x2, y2, conf, _ = cand
            bw, bh = max(1.0, x2 - x1), max(1.0, y2 - y1)
            aspect = max(bw, bh) / min(bw, bh)
            # Eğik kamerada para ovalleşir; 1.75 sınırı gerçek paraların ~%22'sini eliyordu
            if aspect > 2.6:
                continue
            # Banknot üzerindeki dairesel baskıların düşük güvenli sahte madeni para üretmesini engelle
            inside_note = any(_containment_ratio(cand[:4], n[:4]) > 0.80 for n in kept_notes_raw)
            if inside_note and conf < 0.60:
                continue
            if any(_box_iou(cand[:4], prev[:4]) > 0.60 for prev in kept_coins_raw):
                continue
            kept_coins_raw.append(cand)

        # 2. aşama: her paranın kupürünü orijinal çözünürlükteki kırpmadan yeniden oku
        if self._coin_cls is not None and kept_coins_raw:
            labels = self._coin_cls.classify(frame_bgr, [c[:4] for c in kept_coins_raw])
            kept_coins_raw = [
                (*c[:4], max(c[4], prob), code) for c, (code, prob) in zip(kept_coins_raw, labels)
                if code and not weak_coins or (code == "5TL" and prob >= CoinClsRunner.WEAK_5TL_PROB)
            ]

        coins: List[DetectedCoin] = []
        for x1, y1, x2, y2, conf, code in kept_coins_raw:
            spec = COIN_BY_CODE[code]
            r_px = 0.25 * ((x2 - x1) + (y2 - y1))
            coins.append(
                DetectedCoin(
                    cx=0.5 * (x1 + x2),
                    cy=0.5 * (y1 + y2),
                    radius_px=r_px,
                    diameter_mm=spec.diameter_mm,
                    circularity=1.0,
                    rim_strength=100.0 * conf,
                    code=spec.code,
                    label=spec.label,
                    value_tl=spec.value_tl,
                    confidence=conf,
                    color_features={"yolo": 1.0},
                )
            )

        # Sınırda yanıp sönen banknot kutuları için kısa zamansal hafıza (yalnızca sahne sakinken!)
        banknotes = self._smooth_banknotes_temporal(frame_bgr, banknotes)

        return coins, banknotes

    def _smooth_banknotes_temporal(
        self,
        frame_bgr: np.ndarray,
        current_notes: List[DetectedBanknote],
    ) -> List[DetectedBanknote]:
        """
        Kamera sabitken çoklu kare SIFT-ağırlıklı kupür oylaması ve 2 karelik
        titreme koruması uygular; el/para hareket edince hafızayı anında temizler.
        """
        now = time.monotonic()
        small_g = cv2.cvtColor(cv2.resize(frame_bgr, (160, 120), interpolation=cv2.INTER_AREA), cv2.COLOR_BGR2GRAY)
        motion = 0.0
        if self._prev_gray_small is not None and self._prev_gray_small.shape == small_g.shape:
            motion = float(np.mean(cv2.absdiff(small_g, self._prev_gray_small)))
        self._prev_gray_small = small_g

        def vote_weight(n: DetectedBanknote) -> float:
            is_sift = bool(n.color_features.get("sift", 0.0) >= 0.5)
            return (3.5 if is_sift else 1.0) * max(0.25, float(n.confidence))

        def note_box(n: DetectedBanknote) -> Tuple[float, float, float, float]:
            pts = n.box_points
            return (float(np.min(pts[:, 0])), float(np.min(pts[:, 1])), float(np.max(pts[:, 0])), float(np.max(pts[:, 1])))

        # El/para hareket ediyorsa hafızayı hemen temizle (kaldırılan para anında silinsin!)
        if motion > 5.0:
            self._held_notes = [
                {"note": n, "last_ts": now, "missed": 0, "votes": {n.code: vote_weight(n)}}
                for n in current_notes
            ]
            return current_notes

        used_prev: set[int] = set()
        out_notes: List[DetectedBanknote] = []
        next_held: List[Dict[str, object]] = []

        for cur_n in current_notes:
            cbox = note_box(cur_n)
            best_idx = -1
            best_iou = 0.35
            for idx, entry in enumerate(self._held_notes):
                if idx in used_prev:
                    continue
                pnote: DetectedBanknote = entry["note"]  # type: ignore[assignment]
                ov = _box_iou(cbox, note_box(pnote))
                if pnote.code == cur_n.code:
                    ov += 0.5 if ov > 0.35 else 0.0
                elif ov < 0.75 and (cur_n.color_features.get("sift", 0.0) >= 0.5):
                    continue  # üst üste duran başka bir banknot; oyları karışmasın
                if ov > best_iou:
                    best_iou = ov
                    best_idx = idx

            if best_idx >= 0:
                used_prev.add(best_idx)
                prev_votes: Dict[str, float] = dict(self._held_notes[best_idx]["votes"])  # type: ignore[arg-type]
                votes: Dict[str, float] = {k: v * 0.78 for k, v in prev_votes.items()}
                votes[cur_n.code] = votes.get(cur_n.code, 0.0) + vote_weight(cur_n)
                win_code = max(votes.items(), key=lambda kv: kv[1])[0]
                if win_code != cur_n.code and win_code in BANKNOTE_BY_CODE:
                    spec = BANKNOTE_BY_CODE[win_code]
                    prev_note: DetectedBanknote = self._held_notes[best_idx]["note"]  # type: ignore[assignment]
                    cur_n = DetectedBanknote(
                        cx=cur_n.cx,
                        cy=cur_n.cy,
                        width_mm=spec.width_mm,
                        length_mm=spec.length_mm,
                        angle_deg=cur_n.angle_deg,
                        box_points=cur_n.box_points,
                        rectangularity=cur_n.rectangularity,
                        code=spec.code,
                        label=spec.label,
                        value_tl=spec.value_tl,
                        confidence=max(cur_n.confidence, prev_note.confidence * 0.96),
                        color_features=dict(cur_n.color_features),
                    )
                out_notes.append(cur_n)
                next_held.append({"note": cur_n, "last_ts": now, "missed": 0, "votes": votes})
            else:
                out_notes.append(cur_n)
                next_held.append({"note": cur_n, "last_ts": now, "missed": 0, "votes": {cur_n.code: vote_weight(cur_n)}})

        for idx, entry in enumerate(self._held_notes):
            if idx in used_prev:
                continue
            prev_n: DetectedBanknote = entry["note"]  # type: ignore[assignment]
            last_ts: float = entry["last_ts"]  # type: ignore[assignment]
            missed: int = entry["missed"]  # type: ignore[assignment]
            if missed < 2 and (now - last_ts) <= 0.55:
                out_notes.append(prev_n)
                next_held.append({
                    "note": prev_n,
                    "last_ts": last_ts,
                    "missed": missed + 1,
                    "votes": entry["votes"],
                })

        self._held_notes = next_held
        return out_notes
