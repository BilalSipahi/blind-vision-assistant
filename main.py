"""
Gerçek Zamanlı Türk Lirası Madeni Para & Banknot Sayacı ve Otomatik Excel Kaydedici.

Desteklenen tüm güncel TL kupürleri:
- Madeni paralar: 5 kr, 10 kr, 25 kr, 50 kr, 1 TL, 5 TL
- Banknotlar:     5 TL (kağıt), 10 TL, 20 TL, 50 TL, 100 TL, 200 TL

Kullanım örnekleri:
  # Android IP Webcam uygulaması (aynı Wi-Fi üzerinden doğrudan URL)
  python main.py --source http://192.168.1.35:8080/video

  # Telefon kamerası (DroidCam / Iriun Webcam -> sanal kamera indeksi)
  python main.py --source 1

  # A4 kağıt olmadan sabit kamera (1 TL referans kalibrasyonu — çoklu banknot için geniş masa!)
  python main.py --source http://192.168.1.35:8080/video --mode reference
"""

from __future__ import annotations

import argparse
import sys
import time
from typing import Optional

import cv2

from calibration import CalibrationResult, Calibrator
from camera import FrameStream, parse_camera_source
from classifier import MoneyClassifier
from config import (
    DEFAULT_CALIBRATION_FILE,
    DEFAULT_EXCEL_FILE,
    DEFAULT_MOTION_THRESHOLD,
    DEFAULT_STABLE_SECONDS,
)
from detector import MoneyDetector
from excel_logger import ExcelMoneyLogger
from stabilizer import AutoLogStabilizer
from ui import render_dashboard, render_debug_grid
from yolo_detector import YoloMoneyDetector


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Gercek zamanli TL madeni para ve banknot algilama, toplama ve otomatik Excel kayit programi."
    )
    parser.add_argument(
        "--source",
        default="0",
        help="Kamera indeksi (0, 1, ...) veya telefon IP Webcam URL'si (http://IP:8080/video) ya da video/foto yolu.",
    )
    parser.add_argument(
        "--mode",
        choices=["yolo", "a4", "reference"],
        default="yolo",
        help="Algilama modu: 'yolo' (onerilen Yapay Zeka - A4 gerekmez), 'a4' veya 'reference'.",
    )
    parser.add_argument(
        "--px-per-mm",
        type=float,
        default=None,
        help="Sabit kamera icin manuel piksel/mm orani (verilirse otomatik reference moduna gecer).",
    )
    parser.add_argument(
        "--excel",
        default=DEFAULT_EXCEL_FILE,
        help=f"Cikti Excel dosya yolu (varsayilan: {DEFAULT_EXCEL_FILE}).",
    )
    parser.add_argument(
        "--stable-seconds",
        type=float,
        default=DEFAULT_STABLE_SECONDS,
        help=f"Otomatik kayit icin paralarin hareketsiz kalmasi gereken sure (sn, varsayilan: {DEFAULT_STABLE_SECONDS}).",
    )
    parser.add_argument(
        "--motion-threshold",
        type=float,
        default=DEFAULT_MOTION_THRESHOLD,
        help=f"Hareket algilama esigi (varsayilan: {DEFAULT_MOTION_THRESHOLD}).",
    )
    parser.add_argument(
        "--rotate",
        type=int,
        choices=[0, 90, 180, 270],
        default=0,
        help="Telefon kamerasi yonune gore kareyi dondurme acisi (0, 90, 180, 270).",
    )
    parser.add_argument(
        "--log-zero",
        action="store_true",
        help="Duzlem tamamen bosaldiginda (0.00 TL) da Excel'e satir ekle.",
    )
    parser.add_argument(
        "--debug",
        action="store_true",
        help="Baslangicta 2x2 goruntu isleme debug penceresini ac.",
    )
    return parser


def main(argv: Optional[list[str]] = None) -> int:
    args = build_arg_parser().parse_args(argv)
    source = parse_camera_source(args.source)

    stream = FrameStream(source=source, width=1280, height=720, rotate_deg=args.rotate)
    ok, msg = stream.open()
    print(f"[Kamera] {msg}")
    if not ok:
        print("Ipucu: Telefonunuzda 'IP Webcam' (Android) veya 'DroidCam / Iriun Webcam' acip")
        print("       '--source http://TELEFON_IP:8080/video' veya '--source 1' ile deneyin.")
        return 1

    yolo = YoloMoneyDetector(confirm_frames=1 if stream.is_image else 2)
    req_mode = args.mode.upper()
    if args.px_per_mm is not None and args.px_per_mm > 0:
        active_mode = "REFERENCE"
    elif req_mode == "YOLO" and yolo.is_ready:
        active_mode = "YOLO"
    else:
        active_mode = req_mode if req_mode in ("A4", "REFERENCE") else "A4"

    calibrator = Calibrator(
        mode=active_mode if active_mode in ("A4", "REFERENCE") else "A4",
        px_per_mm_override=args.px_per_mm,
        calibration_file=DEFAULT_CALIBRATION_FILE,
    )
    detector = MoneyDetector()
    classifier = MoneyClassifier()
    stabilizer = AutoLogStabilizer(
        stable_seconds=args.stable_seconds,
        motion_threshold=args.motion_threshold,
        log_zero=args.log_zero,
    )
    logger = ExcelMoneyLogger(excel_path=args.excel)

    print(f"[Sistem] Excel dosyasi: {logger.excel_path.resolve()}")
    print(f"[Sistem] Baslangic modu: {active_mode} | YOLO: {yolo.status_summary}")
    print("[Tus Takimi] M: Mod Degistir (YOLO/A4/Ref) | C: 1 TL Kalibre Et | D: Debug | R: Sifirla | Q: Cikis")

    show_debug = bool(args.debug)
    main_win = "TL Para & Banknot Sayaci (Otomatik Excel)"
    debug_win = "Goruntu Isleme Debug Katmanlari"
    cv2.namedWindow(main_win, cv2.WINDOW_NORMAL)

    flash_text = ""
    flash_until = 0.0
    flash_color = (70, 220, 110)
    last_flush_try = 0.0

    fps = 0.0
    prev_t = time.monotonic()

    try:
        while True:
            ok, raw_frame = stream.read()
            if not ok or raw_frame is None:
                time.sleep(0.02)
                continue

            now = time.monotonic()
            dt = max(1e-4, now - prev_t)
            prev_t = now
            fps = 0.85 * fps + 0.15 * (1.0 / dt) if fps > 0 else (1.0 / dt)

            # 1 & 2. Algılama (YOLO Yapay Zeka veya Klasik A4/Referans)
            if active_mode == "YOLO" and yolo.is_ready:
                coins, banknotes = yolo.detect(raw_frame)
                calib = CalibrationResult(
                    mode="YOLO",
                    calibrated=True,
                    px_per_mm=0.0,
                    work_frame=raw_frame,
                    quad_points=None,
                    status_text=yolo.status_summary,
                )
                det_out = detector.detect(raw_frame, px_per_mm=0.0)
            else:
                calib = calibrator.process(raw_frame)
                if calib.calibrated:
                    det_out = detector.detect(
                        calib.work_frame,
                        px_per_mm=calib.px_per_mm,
                        roi_margin_px=calib.roi_margin_px,
                        is_light_background=calib.is_light_background,
                    )
                    coins, banknotes = classifier.classify_all(
                        calib.work_frame, det_out.coins, det_out.banknotes
                    )
                else:
                    det_out = detector.detect(calib.work_frame, px_per_mm=0.0)
                    coins, banknotes = [], []

            counts, total_tl = classifier.summarize(coins, banknotes)

            # 3. Hareket + kararlılık analizi -> otomatik Excel kaydı
            stab = stabilizer.update(
                work_frame=calib.work_frame,
                calibrated=calib.calibrated,
                counts=counts,
                total_tl=total_tl,
                now=now,
            )

            if stab.should_log:
                written = logger.log(counts=counts, total_tl=total_tl)
                summary_str = ", ".join(f"{c}:{n}" for c, n in counts.items() if n > 0) or "Bos"
                if written:
                    print(f"[EXCEL KAYDEDILDI] {total_tl:.2f} TL ({summary_str}) -> {logger.excel_path.name}")
                    flash_text = f"EXCEL'E KAYDEDILDI: {total_tl:.2f} TL"
                    flash_color = (75, 235, 125)
                else:
                    print(f"[EXCEL KUYRUKTA] {total_tl:.2f} TL ({summary_str}) - {logger.last_error}")
                    flash_text = "EXCEL ACIK! KUYRUGA ALINDI"
                    flash_color = (60, 170, 255)
                flash_until = now + 2.2

            if logger.pending_count > 0 and (now - last_flush_try) > 1.5:
                last_flush_try = now
                if logger.try_flush():
                    print(f"[EXCEL] Kuyruktaki kayitlar {logger.excel_path.name} dosyasina aktarildi.")
                    flash_text = "KUYRUK EXCEL'E YAZILDI!"
                    flash_color = (75, 235, 125)
                    flash_until = now + 2.0

            # 4. Canlı arayüz çizimi
            active_flash = flash_text if now < flash_until else ""
            dashboard = render_dashboard(
                raw_frame=raw_frame,
                calib=calib,
                coins=coins,
                banknotes=banknotes,
                counts=counts,
                total_tl=total_tl,
                stab=stab,
                logger=logger,
                fps=fps,
                flash_banner=active_flash,
                flash_color=flash_color,
            )
            cv2.imshow(main_win, dashboard)

            if show_debug:
                debug_view = render_debug_grid(calib.work_frame, det_out, coins, banknotes)
                cv2.imshow(debug_win, debug_view)

            # 5. Klavye etkileşimi
            key = cv2.waitKey(1) & 0xFF
            if key in (ord("q"), ord("Q"), 27):
                break
            elif key in (ord("m"), ord("M")):
                order = ["YOLO", "A4", "REFERENCE"] if yolo.is_ready else ["A4", "REFERENCE"]
                active_mode = order[(order.index(active_mode) + 1) % len(order)]
                if active_mode in ("A4", "REFERENCE"):
                    calibrator.mode = active_mode
                yolo.reset_temporal()
                stabilizer.reset_session()
                flash_text = f"MOD DEGISTIRILDI: {active_mode}"
                flash_color = (90, 200, 255)
                flash_until = now + 1.8
                print(f"[Mod] Yeni algilama modu: {active_mode}")
            elif key in (ord("c"), ord("C")):
                if active_mode == "YOLO":
                    flash_text = "YOLO MODUNDA KALIBRASYON GEREKMEZ"
                    flash_color = (90, 200, 255)
                    flash_until = now + 1.8
                    continue
                if calibrator.mode != "REFERENCE":
                    calibrator.mode = "REFERENCE"
                    active_mode = "REFERENCE"
                ref_res = detector.detect_reference_coin_diameter_px(raw_frame, roi_margin_px=12)
                if ref_res is not None:
                    _, _, diam_px = ref_res
                    px_mm = calibrator.calibrate_with_1tl_diameter_px(diam_px, raw_frame.shape)
                    stabilizer.reset_session()
                    flash_text = f"1 TL KALIBRE EDILDI ({px_mm:.2f} px/mm)"
                    flash_color = (75, 235, 125)
                    flash_until = now + 2.2
                    print(f"[Kalibrasyon] 1 TL algilandi ({diam_px:.1f} px) -> {px_mm:.3f} px/mm kaydedildi.")
                else:
                    flash_text = "1 TL BULUNAMADI! Duzleme tek 1 TL koyun"
                    flash_color = (70, 90, 255)
                    flash_until = now + 2.2
                    print("[Kalibrasyon] Hata: Duzlemde net bir 1 TL tespit edilemedi.")
            elif key in (ord("d"), ord("D")):
                show_debug = not show_debug
                if not show_debug:
                    try:
                        cv2.destroyWindow(debug_win)
                    except cv2.error:
                        pass
            elif key in (ord("r"), ord("R")):
                yolo.reset_temporal()
                stabilizer.reset_session()
                flash_text = "OTURUM SIFIRLANDI"
                flash_color = (90, 200, 255)
                flash_until = now + 1.5
                print("[Sistem] Oturum hafizasi sifirlandi.")

    finally:
        logger.try_flush()
        stream.close()
        cv2.destroyAllWindows()

    return 0


if __name__ == "__main__":
    sys.exit(main())
