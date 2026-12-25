"""Windows 11, penceresi arkada kalan programları "verimlilik moduna" alıp 3-8 kat yavaşlatabiliyor.
Sayaç telefonla kullanılırken bilgisayar penceresi hep arkadadır; bu modül yalnız kendi sürecimizi muaf tutar."""

from __future__ import annotations

import ctypes
import sys


class _PowerThrottling(ctypes.Structure):
    _fields_ = [("Version", ctypes.c_ulong), ("ControlMask", ctypes.c_ulong), ("StateMask", ctypes.c_ulong)]


def tam_hiz() -> bool:
    """Bu sürecin güç kısıtlamasını kapatır. Windows dışında veya desteklenmiyorsa False döner."""
    if sys.platform != "win32":
        return False
    try:
        k32 = ctypes.WinDLL("kernel32", use_last_error=True)
        k32.GetCurrentProcess.restype = ctypes.c_void_p
        k32.SetProcessInformation.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_void_p, ctypes.c_ulong]
        state = _PowerThrottling(1, 0x1, 0)  # EXECUTION_SPEED denetimi bizde, kısıtlama kapalı
        # 4 = ProcessPowerThrottling
        return bool(k32.SetProcessInformation(k32.GetCurrentProcess(), 4, ctypes.byref(state), ctypes.sizeof(state)))
    except (OSError, AttributeError):
        return False
