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

from coin_refiner import Coin5TLRefiner
from config import BANKNOTE_BY_CODE, COIN_BY_CODE
from detector import DetectedBanknote, DetectedCoin

BASE_DIR = Path(__file__).resolve().parent
DEFAULT_COIN_PT = BASE_DIR / "models" / "tr_coins_yolov8.pt"
DEFAULT_COIN_ONNX = BASE_DIR / "models" / "tr_coins_yolov8.onnx"
DEFAULT_COIN_NAMES = BASE_DIR / "models" / "tr_coins_names.json"
DEFAULT_BANKNOTE_TFLITE = BASE_DIR / "models" / "tr_banknotes_yolov8.tflite"
DEFAULT_BANKNOTE_ONNX = BASE_DIR / "models" / "tr_banknotes_yolov8.onnx"
DEFAULT_BANKNOTE_CLS_TFLITE = BASE_DIR / "models" / "tr_banknotes_cls_yolo11.tflite"
DEFAULT_BANKNOTE_CLS_LABELS = BASE_DIR / "models" / "tr_banknotes_cls_labels.json"
DEFAULT_COIN_CLS_TFLITE = BASE_DIR / "models" / "tr_coins_cls_yolo11.tflite"
DEFAULT_COIN_CLS_LABELS = BASE_DIR / "models" / "tr_coins_cls_labels.json"

BANKNOTE_TFLITE_LABELS = ["100lira", "10lira", "200lira", "20lira", "50lira", "5lira"]
# EchoVision YOLOv11n-cls alfabetik sınıf sırası (97.2% Top-1 doğruluk)
BANKNOTE_CLS_CODES = ["10TL", "100TL", "20TL", "200TL", "5TL", "50TL"]
# 7 sınıflı (not_money dahil) kendi eğittiğimiz YOLOv11n-cls alfabetik sırası
NOT_MONEY_CODE = "not_money"
BANKNOTE_CLS_CODES_7 = ["10TL", "100TL", "20TL", "200TL", "5TL", "50TL", NOT_MONEY_CODE]
# 2. Aşama Madeni Para Crop Sınıflandırıcısı (YOLOv11n-cls — mesafeden bağımsız)
NOT_COIN_CODE = "not_coin"
COIN_CLS_CODES_6 = ["10kr", "1TL", "25kr", "50kr", "5TL", "5kr"]
COIN_CLS_CODES_7 = ["10kr", "1TL", "25kr", "50kr", "5TL", "5kr", NOT_COIN_CODE]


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


class BanknoteClsRunner:
    """
    Aşama 2 Banknot Doğrulayıcı ve Yeniden Sınıflandırıcı (YOLOv11n-cls).
    Hem hazır 6 sınıflı modeli hem de `not_money` (para değil) sınıfı eklenerek
    eğitilmiş 7 sınıflı modeli otomatik olarak algılar ve çalıştırır.
    """

    def __init__(
        self,
        tflite_path: Path = DEFAULT_BANKNOTE_CLS_TFLITE,
        labels_path: Path = DEFAULT_BANKNOTE_CLS_LABELS,
    ) -> None:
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
        if len(shape) == 4 and int(shape[1]) == 3:
            self.is_nhwc = False
            self.img_h = int(shape[2])
            self.img_w = int(shape[3])
        else:
            self.is_nhwc = True
            self.img_h = int(shape[1]) if len(shape) == 4 else 640
            self.img_w = int(shape[2]) if len(shape) == 4 else 640

        out_shape = list(out["shape"])
        num_classes = int(out_shape[-1]) if out_shape else len(BANKNOTE_CLS_CODES)
        self.class_codes: List[str] = self._resolve_class_codes(labels_path, num_classes)
        self.has_not_money: bool = NOT_MONEY_CODE in self.class_codes

    @staticmethod
    def _resolve_class_codes(labels_path: Path, num_classes: int) -> List[str]:
        if labels_path.exists():
            try:
                loaded = json.loads(labels_path.read_text(encoding="utf-8"))
                if isinstance(loaded, list) and len(loaded) == num_classes:
                    return [str(x) for x in loaded]
                if isinstance(loaded, dict) and len(loaded) == num_classes:
                    return [str(loaded[str(i)]) for i in range(num_classes)]
            except Exception:
                pass
        if num_classes == len(BANKNOTE_CLS_CODES_7):
            return list(BANKNOTE_CLS_CODES_7)
        return list(BANKNOTE_CLS_CODES)

    def classify_crop(self, crop_bgr: np.ndarray) -> Tuple[str, float, float]:
        """Dönüş: (top1_code, top1_prob, top2_prob)."""
        if crop_bgr is None or crop_bgr.size == 0:
            return "", 0.0, 0.0
        resized = cv2.resize(crop_bgr, (self.img_w, self.img_h), interpolation=cv2.INTER_LINEAR)
        rgb = cv2.cvtColor(resized, cv2.COLOR_BGR2RGB).astype(np.float32) / 255.0
        tensor = np.expand_dims(rgb if self.is_nhwc else np.transpose(rgb, (2, 0, 1)), axis=0)
        self.interpreter.set_tensor(self.input_index, tensor)
        self.interpreter.invoke()
        probs = np.asarray(self.interpreter.get_tensor(self.output_index)[0], dtype=np.float32)
        if probs.size != len(self.class_codes):
            return "", 0.0, 0.0
        order = np.argsort(probs)[::-1]
        best_i = int(order[0])
        second_p = float(probs[int(order[1])]) if order.size > 1 else 0.0
        return self.class_codes[best_i], float(probs[best_i]), second_p


class CoinClsRunner:
    """
    Aşama 2 Madeni Para Yüksek Çözünürlüklü Kırpma Sınıflandırıcısı (YOLOv11n-cls).
    Aşama 1'in bulduğu her madeni parayı orijinal yüksek çözünürlüklü kamera karesinden
    sıkıca kırpıp mesafeden bağımsız olarak (5kr..5TL + isteğe bağlı not_coin) sınıflandırır.
    """

    def __init__(
        self,
        tflite_path: Path = DEFAULT_COIN_CLS_TFLITE,
        labels_path: Path = DEFAULT_COIN_CLS_LABELS,
    ) -> None:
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
        if len(shape) == 4 and int(shape[1]) == 3:
            self.is_nhwc = False
            self.img_h = int(shape[2])
            self.img_w = int(shape[3])
        else:
            self.is_nhwc = True
            self.img_h = int(shape[1]) if len(shape) == 4 else 224
            self.img_w = int(shape[2]) if len(shape) == 4 else 224

        out_shape = list(out["shape"])
        num_classes = int(out_shape[-1]) if out_shape else len(COIN_CLS_CODES_7)
        self.class_codes: List[str] = self._resolve_class_codes(labels_path, num_classes)
        self.has_not_coin: bool = NOT_COIN_CODE in self.class_codes

    @staticmethod
    def _resolve_class_codes(labels_path: Path, num_classes: int) -> List[str]:
        if labels_path.exists():
            try:
                loaded = json.loads(labels_path.read_text(encoding="utf-8"))
                if isinstance(loaded, list) and len(loaded) == num_classes:
                    return [str(x) for x in loaded]
                if isinstance(loaded, dict) and len(loaded) == num_classes:
                    return [str(loaded[str(i)]) for i in range(num_classes)]
            except Exception:
                pass
        if num_classes == len(COIN_CLS_CODES_6):
            return list(COIN_CLS_CODES_6)
        return list(COIN_CLS_CODES_7)

    def classify_crop(self, crop_bgr: np.ndarray) -> Tuple[str, float, float]:
        """Dönüş: (top1_code, top1_prob, top2_prob)."""
        if crop_bgr is None or crop_bgr.size == 0:
            return "", 0.0, 0.0
        resized = cv2.resize(crop_bgr, (self.img_w, self.img_h), interpolation=cv2.INTER_LINEAR)
        rgb = cv2.cvtColor(resized, cv2.COLOR_BGR2RGB).astype(np.float32) / 255.0
        tensor = np.expand_dims(rgb if self.is_nhwc else np.transpose(rgb, (2, 0, 1)), axis=0)
        self.interpreter.set_tensor(self.input_index, tensor)
        self.interpreter.invoke()
        probs = np.asarray(self.interpreter.get_tensor(self.output_index)[0], dtype=np.float32)
        if probs.size != len(self.class_codes):
            return "", 0.0, 0.0
        order = np.argsort(probs)[::-1]
        best_i = int(order[0])
        second_p = float(probs[int(order[1])]) if order.size > 1 else 0.0
        return self.class_codes[best_i], float(probs[best_i]), second_p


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


def _skin_pixel_ratio(crop_bgr: np.ndarray) -> float:
    """
    Kırpmadaki insan teni (el/parmak) piksellerinin oranını (0..1) hesaplar.
    Cb alt sınırı 92 tutularak turuncu 50 TL (Cb~82) ve sarı pirinç paralarla çakışma önlenir.
    """
    if crop_bgr is None or crop_bgr.size == 0:
        return 0.0
    small = cv2.resize(crop_bgr, (96, 96), interpolation=cv2.INTER_AREA)
    ycrcb = cv2.cvtColor(small, cv2.COLOR_BGR2YCrCb)
    y_ch = ycrcb[:, :, 0]
    cr_ch = ycrcb[:, :, 1]
    cb_ch = ycrcb[:, :, 2]
    skin = (y_ch > 60) & (cr_ch >= 141) & (cr_ch <= 168) & (cb_ch >= 92) & (cb_ch <= 126)
    return float(np.mean(skin))


def _coin_box_rim_strength(frame_bgr: np.ndarray, x1: float, y1: float, x2: float, y2: float) -> float:
    """
    YOLO madeni para kutusunun içindeki dairesel metal kenar gücünü (radyal Scharr) ölçer.
    Düz leke, gölge, parmak ucu veya kumaş dokusu gibi sahte tespitleri elemek için kullanılır.
    """
    fh, fw = frame_bgr.shape[:2]
    cx = 0.5 * (x1 + x2)
    cy = 0.5 * (y1 + y2)
    r0 = 0.25 * ((x2 - x1) + (y2 - y1))
    if r0 < 7.0:
        return 0.0

    pad = int(math.ceil(r0 * 1.30)) + 3
    px0 = max(0, int(round(cx)) - pad)
    py0 = max(0, int(round(cy)) - pad)
    px1 = min(fw, int(round(cx)) + pad + 1)
    py1 = min(fh, int(round(cy)) + pad + 1)
    if px1 - px0 < 16 or py1 - py0 < 16:
        return 0.0

    patch = frame_bgr[py0:py1, px0:px1]
    gray = cv2.GaussianBlur(cv2.cvtColor(patch, cv2.COLOR_BGR2GRAY), (3, 3), 0)
    gx = cv2.Scharr(gray, cv2.CV_32F, 1, 0) / 16.0
    gy = cv2.Scharr(gray, cv2.CV_32F, 0, 1) / 16.0
    ph, pw = gray.shape[:2]

    lcx = cx - px0
    lcy = cy - py0
    angles = np.linspace(0.0, 2.0 * math.pi, 36, endpoint=False, dtype=np.float32)
    cos_a = np.cos(angles)
    sin_a = np.sin(angles)

    r_min = max(5.0, r0 * 0.85)
    r_max = min(min(ph, pw) * 0.48, r0 * 1.12)
    if r_max <= r_min:
        return 0.0

    radii = np.linspace(r_min, r_max, 9, dtype=np.float32)
    xs = np.rint(lcx + radii[:, None] * cos_a[None, :]).astype(np.int32)
    ys = np.rint(lcy + radii[:, None] * sin_a[None, :]).astype(np.int32)
    valid = (xs >= 1) & (xs < pw - 1) & (ys >= 1) & (ys < ph - 1)
    xs_c = np.clip(xs, 1, pw - 2)
    ys_c = np.clip(ys, 1, ph - 2)

    rad_g = np.abs(gx[ys_c, xs_c] * cos_a[None, :] + gy[ys_c, xs_c] * sin_a[None, :])
    rad_g = np.where(valid, rad_g, 0.0)
    sorted_g = np.sort(rad_g, axis=1)
    # Çevrenin en güçlü 1/3'ü değil, orta %50 dilimi -> gerçek tam çember kenarı ister!
    scores = np.mean(sorted_g[:, 9:27], axis=1)
    return float(np.max(scores))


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

    def __init__(
        self,
        coin_pt_path: Path = DEFAULT_COIN_PT,
        coin_onnx_path: Path = DEFAULT_COIN_ONNX,
        banknote_tflite_path: Path = DEFAULT_BANKNOTE_TFLITE,
        banknote_onnx_path: Path = DEFAULT_BANKNOTE_ONNX,
        banknote_cls_tflite_path: Path = DEFAULT_BANKNOTE_CLS_TFLITE,
        coin_cls_tflite_path: Path = DEFAULT_COIN_CLS_TFLITE,
        coin_conf: float = 0.56,
        banknote_conf: float = 0.26,
        iou_thr: float = 0.45,
        confirm_frames: int = 1,
    ) -> None:
        self.coin_conf = float(coin_conf)
        self.banknote_conf = float(banknote_conf)
        self.iou_thr = float(iou_thr)
        self.confirm_frames = max(1, int(confirm_frames))

        self._coin_yolo = None
        self._coin_onnx: Optional[OnnxYoloRunner] = None
        self._coin_cls: Optional[CoinClsRunner] = None
        self._coin_names: Dict[int, str] = {}
        self._banknote_runner: Optional[OnnxYoloRunner | TfliteYoloRunner] = None
        self._banknote_cls: Optional[BanknoteClsRunner] = None
        self._device: str = "cpu"
        self.load_errors: List[str] = []
        self.refiner = Coin5TLRefiner()

        # Sınırda yanıp sönen banknot kutuları ve çoklu-kare onay için zamansal hafıza
        self._prev_gray_small: Optional[np.ndarray] = None
        self._held_notes: List[Tuple[DetectedBanknote, float, int]] = []  # (note, last_seen_ts, missed_frames)
        self._coin_hits: List[Tuple[Tuple[float, float, float, float], str, int, float]] = []
        self._note_hits: List[Tuple[Tuple[float, float, float, float], str, int, float]] = []

        self._init_models(
            coin_pt_path,
            coin_onnx_path,
            banknote_tflite_path,
            banknote_onnx_path,
            banknote_cls_tflite_path,
            coin_cls_tflite_path,
        )

    def _init_models(
        self,
        coin_pt_path: Path,
        coin_onnx_path: Path,
        banknote_tflite_path: Path,
        banknote_onnx_path: Path,
        banknote_cls_tflite_path: Path,
        coin_cls_tflite_path: Path = DEFAULT_COIN_CLS_TFLITE,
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

        # 4. Madeni Para Aşama-2 yüksek çözünürlüklü kırpma sınıflandırıcısı (varsa otomatik aktif)
        if coin_cls_tflite_path.exists() and coin_cls_tflite_path.stat().st_size > 100_000:
            try:
                self._coin_cls = CoinClsRunner(coin_cls_tflite_path)
            except Exception as exc:
                self.load_errors.append(f"Coin CLS: {exc}")

    @property
    def is_ready(self) -> bool:
        return (self._coin_onnx is not None) or (self._coin_yolo is not None) or (self._banknote_runner is not None)

    @property
    def status_summary(self) -> str:
        parts = []
        if self._coin_onnx is not None or self._coin_yolo is not None:
            parts.append("Madeni-2A" if self._coin_cls is not None else "Madeni-Fizik")
        if self._banknote_runner is not None:
            if self._banknote_cls is not None:
                parts.append("Banknot-7S" if self._banknote_cls.has_not_money else "Banknot-2A")
            else:
                parts.append("Banknot")
        if not parts:
            return "YOLO modeli yuklenemedi"
        dev = "GPU" if "cuda" in self._device else "ONNX+LiteRT"
        return f"YOLOv8+v11 Aktif ({'+'.join(parts)} · {dev})"

    def reset_temporal(self) -> None:
        """Zamansal banknot hafızasını ve çoklu-kare onay geçmişini temizler."""
        self._held_notes.clear()
        self._coin_hits.clear()
        self._note_hits.clear()
        self._prev_gray_small = None

    def detect(self, frame_bgr: np.ndarray) -> Tuple[List[DetectedCoin], List[DetectedBanknote]]:
        """Tek bir kamera karesinden tüm madeni para ve banknotları doğrudan algılar."""
        fh, fw = frame_bgr.shape[:2]
        frame_area = float(max(1, fh * fw))
        raw_banknotes: List[Tuple[float, float, float, float, float, str]] = []
        raw_coins: List[Tuple[float, float, float, float, float, str]] = []

        # 0. Madeni para ham tahminlerini önce al (böylece katlı banknot kontur araması paraları hariç tutar)
        if self._coin_onnx is not None:
            for x1, y1, x2, y2, conf, raw_name in self._coin_onnx.predict(
                frame_bgr, conf_thr=self.coin_conf, iou_thr=self.iou_thr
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

        confident_coin_boxes = [c[:4] for c in raw_coins if c[4] >= 0.55]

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
                dedup_s1.append(cand)

            for x1, y1, x2, y2, s1_conf, raw_name in dedup_s1:
                s1_code = normalize_banknote_label(raw_name)
                if not s1_code or s1_code not in BANKNOTE_BY_CODE:
                    continue

                bw = x2 - x1
                bh = y2 - y1
                box_area = bw * bh
                box_aspect = max(bw, bh) / max(min(bw, bh), 1.0)
                if bw < 32 or bh < 32 or (box_area / frame_area) > 0.85 or box_aspect > 3.4:
                    continue

                tight_crop = frame_bgr[max(0, int(y1)) : min(fh, int(y2)), max(0, int(x1)) : min(fw, int(x2))]
                sq_crop = _crop_banknote_context(frame_bgr, x1, y1, x2, y2, scale=1.28, square=True)
                col_s1, top_sat, tex_e = _banknote_crop_color_and_texture(tight_crop, s1_code)

                # Düz / dokusuz masa yansımalarını ve çıplak el/cilt bölgelerini anında ele
                if tex_e < 4.8 and s1_conf < 0.78:
                    continue
                if s1_conf < 0.72 and tex_e < 10.0 and _skin_pixel_ratio(tight_crop) >= 0.42:
                    continue

                # 7 sınıflı 'not_money' modeli yüklüyse para-dışı nesneleri doğrudan veto et
                s2_cached: Optional[Tuple[str, float, float]] = None
                if self._banknote_cls is not None and self._banknote_cls.has_not_money:
                    s2_cached = self._banknote_cls.classify_crop(sq_crop)
                    if s2_cached[0] == NOT_MONEY_CODE and s2_cached[1] >= 0.50 and s1_conf < 0.85:
                        continue

                final_code = s1_code
                final_conf = s1_conf

                if s1_code == "5TL":
                    # Aşama-1 sıcak oda ışığında 50/100/200 TL'yi 5 TL'ye kaydırabilir -> beyaz dengeli doğrulama
                    wb_sq, was_warm = _gentle_wb_crop(sq_crop)
                    if was_warm:
                        z_preds = self._banknote_runner.predict(wb_sq, conf_thr=0.40, iou_thr=self.iou_thr)
                        if z_preds:
                            z_code = normalize_banknote_label(z_preds[0][5])
                            if z_code and z_code != "5TL" and z_preds[0][4] >= 0.48:
                                final_code = z_code
                                final_conf = max(z_preds[0][4], 0.55)
                    if final_code == "5TL" and self._banknote_cls is not None:
                        s2_code, p1, p2 = s2_cached or self._banknote_cls.classify_crop(sq_crop)
                        if s2_code == NOT_MONEY_CODE and p1 >= 0.50:
                            continue
                        if s2_code and s2_code not in ("5TL", NOT_MONEY_CODE) and p1 >= 0.54 and (p1 - p2) >= 0.18:
                            final_code = s2_code
                            final_conf = 0.35 * s1_conf + 0.65 * p1
                    if final_code == "5TL" and s1_conf < 0.50 and (tex_e < 6.0 or top_sat < 20.0):
                        continue

                elif s1_conf >= 0.52:
                    # Aşama-1 emin (50/100/200/20/10 TL): Aşama-1 birincildir; Aşama-2'nin 50/200 TL'yi 10 TL'ye bozmasına izin verme!
                    if self._banknote_cls is not None:
                        s2_code, p1, p2 = s2_cached or self._banknote_cls.classify_crop(sq_crop)
                        margin = p1 - p2
                        if s2_code == s1_code:
                            final_conf = max(s1_conf, p1)
                        elif s1_code == "10TL" and s2_code == "200TL" and p1 >= 0.82 and margin >= 0.52:
                            # Katlı 200 TL arka yüz kurtarması
                            final_code = "200TL"
                            final_conf = 0.35 * s1_conf + 0.65 * p1
                        elif s1_conf < 0.68 and s2_code in ("100TL", "200TL", "20TL") and p1 >= 0.82 and margin >= 0.52:
                            final_code = s2_code
                            final_conf = 0.35 * s1_conf + 0.65 * p1

                else:
                    # Orta/düşük güvenli Aşama-1 (0.26 <= s1_conf < 0.52): sıkı çoklu doğrulama (para-dışı nesneleri reddet!)
                    accepted = False
                    z_crop = _crop_banknote_context(frame_bgr, x1, y1, x2, y2, scale=1.45, square=True)
                    z_wb, _ = _gentle_wb_crop(z_crop)
                    z_preds = self._banknote_runner.predict(z_wb, conf_thr=0.48, iou_thr=self.iou_thr)
                    if z_preds and tex_e >= 5.2:
                        z_code = normalize_banknote_label(z_preds[0][5])
                        if z_code and z_code in BANKNOTE_BY_CODE:
                            final_code = z_code
                            final_conf = max(s1_conf, z_preds[0][4] * 0.90)
                            accepted = True

                    if not accepted and self._banknote_cls is not None:
                        s2_code, p1, p2 = s2_cached or self._banknote_cls.classify_crop(sq_crop)
                        margin = p1 - p2
                        if s2_code == NOT_MONEY_CODE:
                            continue
                        if s2_code == s1_code and p1 >= 0.48 and margin >= 0.18 and tex_e >= 5.2 and top_sat >= 20.0:
                            final_code = s1_code
                            final_conf = 0.35 * s1_conf + 0.65 * p1
                            accepted = True
                        elif (
                            s1_conf >= 0.34
                            and s2_code
                            and s2_code in BANKNOTE_BY_CODE
                            and p1 >= 0.78
                            and margin >= 0.48
                            and tex_e >= 6.0
                        ):
                            col_s2, ts2, _ = _banknote_crop_color_and_texture(tight_crop, s2_code)
                            if col_s2 >= 0.42 and ts2 >= 24.0:
                                if s1_code in ("50TL", "200TL") and s2_code == "10TL":
                                    final_code = s1_code
                                    final_conf = max(s1_conf, 0.48)
                                else:
                                    final_code = s2_code
                                    final_conf = 0.30 * s1_conf + 0.70 * p1
                                accepted = True

                    if not accepted and s1_conf >= 0.36 and tex_e >= 7.5 and top_sat >= 26.0 and col_s1 >= 0.55:
                        accepted = True

                    if not accepted:
                        continue

                raw_banknotes.append((x1, y1, x2, y2, final_conf, final_code))

        # 1B. Katlı / 50 TL Banknot Kontur Destekleyicisi (yalnızca Aşama-1 yakından onaylarsa veya 7-sınıflı not_money modeli onaylarsa!)
        if self._banknote_runner is not None:
            exclude_boxes = [b[:4] for b in raw_banknotes] + confident_coin_boxes
            for px1, py1, px2, py2 in _propose_folded_banknotes(frame_bgr, exclude_boxes):
                tight = frame_bgr[max(0, int(py1)) : min(fh, int(py2)), max(0, int(px1)) : min(fw, int(px2))]
                if tight.size == 0:
                    continue
                _, top_sat, tex_e = _banknote_crop_color_and_texture(tight, "50TL")
                # Hızlı ön filtre: düz masa, boş A4, cilt/el veya tek renkli not kağıtlarını ele
                if tex_e < 6.5 or top_sat < 22.0:
                    continue
                if tex_e < 10.5 and _skin_pixel_ratio(tight) >= 0.40:
                    continue

                matched = False
                z_crop = _crop_banknote_context(frame_bgr, px1, py1, px2, py2, scale=1.45, square=True)
                z_wb, _ = _gentle_wb_crop(z_crop)
                z_preds = self._banknote_runner.predict(z_wb, conf_thr=0.54, iou_thr=self.iou_thr)
                if z_preds:
                    z_code = normalize_banknote_label(z_preds[0][5])
                    if z_code and z_code in BANKNOTE_BY_CODE:
                        # 7 sınıflı not_money modeli varsa onun da veto etmediğini doğrula
                        vetoed = False
                        if self._banknote_cls is not None and self._banknote_cls.has_not_money:
                            sq = _crop_banknote_context(frame_bgr, px1, py1, px2, py2, scale=1.28, square=True)
                            c_code, c_p1, _ = self._banknote_cls.classify_crop(sq)
                            if c_code == NOT_MONEY_CODE and c_p1 >= 0.50:
                                vetoed = True
                        if not vetoed:
                            raw_banknotes.append((px1, py1, px2, py2, z_preds[0][4] * 0.88, z_code))
                            matched = True

                # Kapalı-küme 6 sınıflı Aşama-2 tek başına onay VEREMEZ (sahte alarm kaynağı!).
                # Yalnızca `not_money` sınıfıyla eğitilmiş 7 sınıflı model yüklüyse ek kurtarma yapar.
                if not matched and self._banknote_cls is not None and self._banknote_cls.has_not_money:
                    sq = _crop_banknote_context(frame_bgr, px1, py1, px2, py2, scale=1.28, square=True)
                    s2_code, p1, p2 = self._banknote_cls.classify_crop(sq)
                    if s2_code and s2_code != NOT_MONEY_CODE and p1 >= 0.72 and (p1 - p2) >= 0.40:
                        col_match, ts, te = _banknote_crop_color_and_texture(tight, s2_code)
                        if col_match >= 0.48 and ts >= 26.0 and te >= 7.0:
                            raw_banknotes.append((px1, py1, px2, py2, p1 * 0.85, s2_code))

        # Son çapraz NMS (örtüşen + aynı banknot içindeki iç içe alt kutuları temizle)
        raw_banknotes.sort(key=lambda t: t[4], reverse=True)
        kept_notes_raw: List[Tuple[float, float, float, float, float, str]] = []
        for cand in raw_banknotes:
            if any(
                _box_iou(cand[:4], prev[:4]) > 0.45
                or _containment_ratio(cand[:4], prev[:4]) > 0.72
                or _containment_ratio(prev[:4], cand[:4]) > 0.78
                for prev in kept_notes_raw
            ):
                continue
            kept_notes_raw.append(cand)

        banknotes: List[DetectedBanknote] = []
        for x1, y1, x2, y2, conf, code in kept_notes_raw:
            spec = BANKNOTE_BY_CODE[code]
            box_pts = np.array([[x1, y1], [x2, y1], [x2, y2], [x1, y2]], dtype=np.float32)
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
                    color_features={"yolo": 1.0},
                )
            )

        # 2. Madeni paralarda minimum piksel çapı + en-boy + dairesel kenar + el/cilt + banknot içi filtre + NMS
        raw_coins.sort(key=lambda t: t[4], reverse=True)
        kept_coins_raw: List[Tuple[float, float, float, float, float, str]] = []
        for cand in raw_coins:
            x1, y1, x2, y2, conf, code = cand
            bw, bh = max(1.0, x2 - x1), max(1.0, y2 - y1)
            # 24 px altı madeni paralar fiziksel olarak okunamayacak kadar uzaktır -> yanlış değer üretme
            if min(bw, bh) < 24.0 or ((bw * bh) / frame_area) > 0.35:
                continue
            aspect = max(bw, bh) / min(bw, bh)
            if aspect > 1.50:
                continue
            # Orta güvenli madeni para adaylarında gerçek dairesel metal kenar + cilt dışı doğrulaması
            if conf < 0.78:
                rim_str = _coin_box_rim_strength(frame_bgr, x1, y1, x2, y2)
                if rim_str < 5.5:
                    continue
                coin_crop = frame_bgr[max(0, int(y1)) : min(fh, int(y2)), max(0, int(x1)) : min(fw, int(x2))]
                if _skin_pixel_ratio(coin_crop) >= 0.48:
                    continue
            # Banknot üzerindeki dairesel baskıların düşük güvenli sahte madeni para üretmesini engelle
            inside_note = any(_containment_ratio(cand[:4], n[:4]) > 0.80 for n in kept_notes_raw)
            if inside_note and conf < 0.82:
                continue
            if any(_box_iou(cand[:4], prev[:4]) > 0.45 for prev in kept_coins_raw):
                continue

            # Aşama-2A: Özel yüksek çözünürlüklü madeni para kırpma sınıflandırıcısı (tr_coins_cls_yolo11.tflite)
            final_coin_code = code
            final_coin_conf = conf
            if self._coin_cls is not None:
                hi_crop = _crop_banknote_context(frame_bgr, x1, y1, x2, y2, scale=1.20, square=True)
                c2_code, p1, p2 = self._coin_cls.classify_crop(hi_crop)
                if c2_code == NOT_COIN_CODE and p1 >= 0.50 and conf < 0.88:
                    continue
                if c2_code in COIN_BY_CODE and p1 >= 0.55 and (p1 - p2) >= 0.16:
                    final_coin_code = c2_code
                    final_coin_conf = 0.35 * conf + 0.65 * p1

            kept_coins_raw.append((x1, y1, x2, y2, final_coin_conf, final_coin_code))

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

        # Aşama-2B: Orijinal yüksek çözünürlüklü kareden mesafeden bağımsız metal/bimetalik doğrulama
        # + anlık bağıl çap oranı + 1 TL vs Demir 5 TL ayrıştırması
        if coins:
            coins = self.refiner.refine_scale_invariant(
                frame_bgr, coins, has_stage2_cls=(self._coin_cls is not None)
            )

        # Çoklu-kare onay (canlı kamera akışında tek karelik hayalet yanlış alarmları eler)
        if self.confirm_frames > 1:
            coins, banknotes = self._apply_multi_frame_confirmation(coins, banknotes)

        # Sınırda yanıp sönen banknot kutuları için kısa zamansal hafıza (yalnızca sahne sakinken!)
        banknotes = self._smooth_banknotes_temporal(frame_bgr, banknotes)

        return coins, banknotes

    def _apply_multi_frame_confirmation(
        self,
        coins: List[DetectedCoin],
        banknotes: List[DetectedBanknote],
    ) -> Tuple[List[DetectedCoin], List[DetectedBanknote]]:
        """
        Canlı video akışında bir nesnenin ekrana basılabilmesi için en az `confirm_frames`
        ardışık karede aynı konumda görülmesini ister (tek karelik yanlış alarmları yok eder).
        """
        now = time.monotonic()
        max_age = 1.2

        def coin_box(c: DetectedCoin) -> Tuple[float, float, float, float]:
            return (c.cx - c.radius_px, c.cy - c.radius_px, c.cx + c.radius_px, c.cy + c.radius_px)

        def note_box(n: DetectedBanknote) -> Tuple[float, float, float, float]:
            pts = n.box_points
            return (float(np.min(pts[:, 0])), float(np.min(pts[:, 1])), float(np.max(pts[:, 0])), float(np.max(pts[:, 1])))

        prev_coins = [t for t in self._coin_hits if (now - t[3]) <= max_age]
        next_coins: List[Tuple[Tuple[float, float, float, float], str, int, float]] = []
        confirmed_coins: List[DetectedCoin] = []
        for c in coins:
            cb = coin_box(c)
            best_hits = 1
            for pb, _, phits, _ in prev_coins:
                if _box_iou(cb, pb) >= 0.35:
                    best_hits = max(best_hits, phits + 1)
            next_coins.append((cb, c.code, min(best_hits, 20), now))
            if best_hits >= self.confirm_frames or c.confidence >= 0.88:
                confirmed_coins.append(c)
        self._coin_hits = next_coins

        prev_notes = [t for t in self._note_hits if (now - t[3]) <= max_age]
        next_notes: List[Tuple[Tuple[float, float, float, float], str, int, float]] = []
        confirmed_notes: List[DetectedBanknote] = []
        for n in banknotes:
            nb = note_box(n)
            best_hits = 1
            for pb, _, phits, _ in prev_notes:
                if _box_iou(nb, pb) >= 0.35:
                    best_hits = max(best_hits, phits + 1)
            next_notes.append((nb, n.code, min(best_hits, 20), now))
            if best_hits >= self.confirm_frames or n.confidence >= 0.85:
                confirmed_notes.append(n)
        self._note_hits = next_notes

        return confirmed_coins, confirmed_notes

    def _smooth_banknotes_temporal(
        self,
        frame_bgr: np.ndarray,
        current_notes: List[DetectedBanknote],
    ) -> List[DetectedBanknote]:
        """Kamera sabitken 1-2 karelik anlık banknot titremelerini (yanıp sönmeyi) engeller."""
        now = time.monotonic()
        small_g = cv2.cvtColor(cv2.resize(frame_bgr, (160, 120), interpolation=cv2.INTER_AREA), cv2.COLOR_BGR2GRAY)
        motion = 0.0
        if self._prev_gray_small is not None and self._prev_gray_small.shape == small_g.shape:
            motion = float(np.mean(cv2.absdiff(small_g, self._prev_gray_small)))
        self._prev_gray_small = small_g

        # El/para hareket ediyorsa hafızayı hemen temizle (kaldırılan para anında silinsin!)
        if motion > 5.0:
            self._held_notes = [(n, now, 0) for n in current_notes]
            return current_notes

        def note_box(n: DetectedBanknote) -> Tuple[float, float, float, float]:
            pts = n.box_points
            return (float(np.min(pts[:, 0])), float(np.min(pts[:, 1])), float(np.max(pts[:, 0])), float(np.max(pts[:, 1])))

        out_notes = list(current_notes)
        cur_boxes = [note_box(n) for n in current_notes]
        next_held: List[Tuple[DetectedBanknote, float, int]] = [(n, now, 0) for n in current_notes]

        for prev_n, last_ts, missed in self._held_notes:
            pbox = note_box(prev_n)
            if any(_box_iou(pbox, cb) > 0.35 for cb in cur_boxes):
                continue
            if missed < 2 and (now - last_ts) <= 0.55:
                out_notes.append(prev_n)
                next_held.append((prev_n, last_ts, missed + 1))

        self._held_notes = next_held
        return out_notes
