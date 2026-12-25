"""
Android telefonu USB KABLOYLA bağlayıp uygulamayı telefonda açar.

    python telefon_usb.py

Telefonda bir kez: Ayarlar > Telefon hakkında > Yapım numarası'na 7 kez dokun,
sonra Geliştirici seçenekleri > USB hata ayıklama'yı aç, kabloyu tak ve izin ver.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
import threading
import time
from pathlib import Path

PORT = 8000


def adb_bul() -> str | None:
    aday = Path(os.environ.get("LOCALAPPDATA", "")) / "Android/Sdk/platform-tools/adb.exe"
    return shutil.which("adb") or (str(aday) if aday.exists() else None)


def main() -> int:
    adb = adb_bul()
    if adb is None:
        print("adb bulunamadı. Google 'Android SDK Platform-Tools' paketini kurun.")
        return 1

    def calistir(*a: str) -> subprocess.CompletedProcess:
        return subprocess.run([adb, *a], capture_output=True, text=True, encoding="utf-8", errors="replace")

    satirlar = [s.split() for s in calistir("devices").stdout.splitlines()[1:] if s.strip()]
    hazir = [s[0] for s in satirlar if s[1] == "device"]
    if not hazir:
        if any(s[1] == "unauthorized" for s in satirlar):
            print("Telefon bulundu ama izin verilmedi: telefon ekranındaki 'USB hata ayıklamaya izin ver'i onaylayın.")
        else:
            print("Telefon bulunamadı. Veri aktaran bir kablo takın ve USB hata ayıklamayı açın.")
        return 1
    tel = hazir[0]
    r = calistir("-s", tel, "reverse", f"tcp:{PORT}", f"tcp:{PORT}")
    if r.returncode:
        print("Port yönlendirilemedi:", r.stderr.strip())
        return 1

    def telefonda_ac() -> None:
        import socket

        for _ in range(120):
            time.sleep(0.5)
            with socket.socket() as s:
                if s.connect_ex(("127.0.0.1", PORT)) == 0:
                    calistir("-s", tel, "shell", "am", "start", "-a", "android.intent.action.VIEW", "-d", f"http://localhost:{PORT}")
                    print(f"Telefonda açıldı: http://localhost:{PORT}  (kapatmak için Ctrl+C)")
                    return

    import mobile_server

    threading.Thread(target=telefonda_ac, daemon=True).start()
    return mobile_server.main(["--no-ssl", "--host", "127.0.0.1", "--port", str(PORT), *sys.argv[1:]])


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    sys.exit(main())
