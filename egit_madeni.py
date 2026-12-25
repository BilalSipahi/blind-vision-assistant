"""
Madeni para YOLOv8n modelini internetten indirilen etiketli gerçek fotoğraflarla eğitir (CPU).

Veri: github.com/ynsgkturk/CoinDetectionProject (data/train: 1247 foto, data/val: 300 foto)
    python egit_madeni.py --veri <repo>/data --cikti <çalışma klasörü> --epoch 15
val fotoğrafları eğitimde KULLANILMAZ; yalnızca degerlendir.py ile ölçüm içindir.
"""

import argparse
import os
import random
from pathlib import Path

os.environ.setdefault("TORCH_FORCE_NO_WEIGHTS_ONLY_LOAD", "1")

import cv2
import numpy as np

if not hasattr(np, "trapz"):  # numpy 2.4 + eski ultralytics
    np.trapz = np.trapezoid

MODEL_DIR = Path(__file__).resolve().parent / "models"
ADLAR = ["5kr", "10kr", "25kr", "50kr", "1TL"]


def _imza(p: Path) -> np.ndarray:
    g = cv2.imdecode(np.fromfile(str(p), np.uint8), cv2.IMREAD_GRAYSCALE)
    return cv2.resize(g, (32, 32), interpolation=cv2.INTER_AREA).astype(np.float32)


def _birim(v: np.ndarray) -> np.ndarray:
    v = v.reshape(len(v), -1)
    v = v - v.mean(1, keepdims=True)
    return v / (np.linalg.norm(v, axis=1, keepdims=True) + 1e-6)


def teste_benzeyenler(egitim: list, test: list, esik: float = 0.85) -> set:
    """Test fotoğraflarının (döndürülmüş/aynalanmış dahil) neredeyse kopyası olan eğitim fotoğrafları.

    Veri setindeki val fotoğraflarının yarısının kopyası train içinde; ayıklanmazsa doğruluk şişer.
    """
    A, T = np.stack([_imza(p) for p in egitim]), _birim(np.stack([_imza(p) for p in test]))
    en = np.zeros(len(egitim))
    for ayna in (False, True):
        for k in range(4):
            v = np.rot90(A[:, :, ::-1] if ayna else A, k, axes=(1, 2))
            en = np.maximum(en, (_birim(v) @ T.T).max(1))
    return {p for p, e in zip(egitim, en) if e > esik}


def hazirla(veri: Path, cikti: Path, negatif: Path | None) -> Path:
    """Fotoğrafları küçültür, eğitimdekileri 90° katlarıyla döndürür, geliştirme payı ayırır."""
    rnd = random.Random(0)
    fotolar = sorted((veri / "train/images").glob("*.jpg"))
    kopya = teste_benzeyenler(fotolar, sorted((veri / "val/images").glob("*.jpg")))
    fotolar = [p for p in fotolar if p not in kopya]
    print(f"Teste benzediği için eğitimden çıkarılan: {len(kopya)}, kalan: {len(fotolar)}", flush=True)
    # Ardışık çekimler benzer olduğundan geliştirme payı blok halinde ayrılır
    gelistirme = {p for i, p in enumerate(fotolar) if (i // 20) % 15 == 7}
    for b in ("train", "dev"):
        (cikti / b / "images").mkdir(parents=True, exist_ok=True)
        (cikti / b / "labels").mkdir(parents=True, exist_ok=True)
    isler = [(p, "dev" if p in gelistirme else "train", veri / "train/labels" / (p.stem + ".txt")) for p in fotolar]
    if negatif:  # banknot üstündeki yuvarlak desenler madeni para sanılmasın
        isler += [(p, "train", None) for p in sorted(negatif.glob("*/*.jpg"))[::8]]
    for p, bolum, et in isler:
        im = cv2.imdecode(np.fromfile(str(p), np.uint8), cv2.IMREAD_COLOR)
        s = 640 / max(im.shape[:2])
        im = cv2.resize(im, None, fx=s, fy=s, interpolation=cv2.INTER_AREA)
        k = rnd.randrange(4) if bolum == "train" else 0
        satirlar = []
        if et is not None and et.exists():
            for l in et.read_text().splitlines():
                if not l.strip():
                    continue
                c, x, y, w, h = l.split()[:5]
                x, y, w, h = map(float, (x, y, w, h))
                for _ in range(k):  # np.rot90: saat yönünün tersine
                    x, y, w, h = y, 1 - x, h, w
                satirlar.append(f"{int(c)} {x:.6f} {y:.6f} {w:.6f} {h:.6f}")
        ad = p.stem.replace(" ", "_")
        cv2.imencode(".jpg", np.ascontiguousarray(np.rot90(im, k)))[1].tofile(str(cikti / bolum / "images" / f"{ad}.jpg"))
        (cikti / bolum / "labels" / f"{ad}.txt").write_text("\n".join(satirlar))
    y = cikti / "data.yaml"
    y.write_text(f"path: {cikti.as_posix()}\ntrain: train/images\nval: dev/images\nnames: {ADLAR}\n", encoding="utf-8")
    return y


def disa_aktar(pt: Path, boyut: int) -> None:
    """Eğitilen .pt modelini uygulamanın kullandığı ONNX dosyasına çevirir."""
    import json

    import onnxruntime as ort
    from ultralytics import YOLO

    veri = Path(YOLO(str(pt)).export(format="onnx", imgsz=boyut, opset=18, dynamic=False)).read_bytes()
    ort.InferenceSession(veri, providers=["CPUExecutionProvider"])  # bozuksa kopyalamadan hata ver
    (MODEL_DIR / "tr_coins_yolov8n_gercek.onnx").write_bytes(veri)
    (MODEL_DIR / "tr_coins_gercek_names.json").write_text(json.dumps(dict(enumerate(ADLAR))), encoding="utf-8")


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description="Dışa aktarma: python egit_madeni.py --aktar best.pt")
    ap.add_argument("--aktar", type=Path)
    ap.add_argument("--veri", type=Path)
    ap.add_argument("--cikti", type=Path)
    ap.add_argument("--negatif", type=Path)
    ap.add_argument("--epoch", type=int, default=15)
    ap.add_argument("--boyut", type=int, default=448)
    ap.add_argument("--oran", type=float, default=1.0)
    ap.add_argument("--temel", default="yolov8n.pt")
    ap.add_argument("--ad", default="madeni")
    ap.add_argument("--devam", action="store_true", help="Yarıda kalan eğitimi son kayıttan sürdür")
    a = ap.parse_args()
    if a.aktar:
        disa_aktar(a.aktar, a.boyut)
        raise SystemExit(0)
    if not a.cikti or not (a.veri or a.devam):
        ap.error("--veri ve --cikti gerekli")
    a.cikti = a.cikti.resolve()
    a.cikti.mkdir(parents=True, exist_ok=True)
    yml = a.cikti / "data.yaml"
    if not yml.exists():
        yml = hazirla(a.veri, a.cikti, a.negatif)
    import torch
    from ultralytics import YOLO

    torch.set_num_threads(8)
    os.chdir(a.cikti)
    if a.devam:
        YOLO(str(a.cikti / "runs" / a.ad / "weights" / "last.pt")).train(resume=True)
        raise SystemExit(0)
    YOLO(a.temel).train(
        data=str(yml), epochs=a.epoch, imgsz=a.boyut, batch=16, device="cpu", workers=2, fraction=a.oran,
        project=str(a.cikti / "runs"), name=a.ad, exist_ok=True, close_mosaic=4, fliplr=0.0,
        hsv_h=0.02, hsv_s=0.6, hsv_v=0.4, scale=0.5, perspective=0.0003, plots=False, seed=0, amp=False,
    )
