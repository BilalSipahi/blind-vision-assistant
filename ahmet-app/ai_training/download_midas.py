"""
BlindVision — Intel ISL MiDaS v2.1 Small (256x256 TFLite) Tek Komutluk İndirici.

63 MB boyutundaki monoküler derinlik modelini GitHub deposunu şişirmeden
doğrudan Intel ISL resmi sürümünden `assets/models/midas_v21_small_256.tflite`
konumuna indirir.

Kullanım:
  python ai_training/download_midas.py
"""
import os
import sys
import urllib.request

MIDAS_URL = "https://github.com/isl-org/MiDaS/releases/download/v2_1/model_opt.tflite"


def main() -> None:
    script_dir = os.path.dirname(os.path.abspath(__file__))
    default_dest = os.path.normpath(
        os.path.join(script_dir, "..", "assets", "models", "midas_v21_small_256.tflite")
    )
    dest = sys.argv[1] if len(sys.argv) > 1 else default_dest
    os.makedirs(os.path.dirname(dest), exist_ok=True)

    if os.path.exists(dest) and os.path.getsize(dest) > 50 * 1024 * 1024:
        mb = os.path.getsize(dest) / (1024 * 1024)
        print(f"MiDaS modeli zaten mevcut ({mb:.2f} MB): {dest}")
        return

    print(f"İndiriliyor: {MIDAS_URL}")
    print(f"Hedef      : {dest}")

    def _progress(blocks: int, block_size: int, total_size: int) -> None:
        if total_size <= 0:
            return
        downloaded = min(blocks * block_size, total_size)
        pct = downloaded * 100.0 / total_size
        mb_now = downloaded / (1024 * 1024)
        mb_tot = total_size / (1024 * 1024)
        sys.stdout.write(f"\r  %{pct:5.1f}  ({mb_now:.1f} / {mb_tot:.1f} MB)")
        sys.stdout.flush()

    tmp_path = dest + ".part"
    try:
        urllib.request.urlretrieve(MIDAS_URL, tmp_path, reporthook=_progress)
        print()
        os.replace(tmp_path, dest)
        mb = os.path.getsize(dest) / (1024 * 1024)
        print(f"Tamamlandı! ({mb:.2f} MB) -> {dest}")
    except Exception as exc:
        if os.path.exists(tmp_path):
            os.remove(tmp_path)
        print(f"\nHATA: İndirme başarısız: {exc}", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
