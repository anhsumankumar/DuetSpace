"""Win32 monitor enumeration, virtual display detection, resolution control, and SendInput injection."""

from __future__ import annotations

import ctypes
import subprocess
import time
from ctypes import wintypes
from dataclasses import asdict, dataclass
from typing import Any

from protocol import normalize_virtualdesk_coords

# Enable Per-Monitor DPI awareness so all monitor bounds & cursor coordinates match physical pixels.
def enable_dpi_awareness() -> None:
    try:
        # PROCESS_PER_MONITOR_DPI_AWARE = 2
        ctypes.windll.shcore.SetProcessDpiAwareness(2)
    except Exception:
        try:
            ctypes.windll.user32.SetProcessDPIAware()
        except Exception:
            pass


enable_dpi_awareness()

user32 = ctypes.windll.user32

# Constants
SM_XVIRTUALSCREEN = 76
SM_YVIRTUALSCREEN = 77
SM_CXVIRTUALSCREEN = 78
SM_CYVIRTUALSCREEN = 79

MONITORINFOF_PRIMARY = 0x00000001
DISPLAY_DEVICE_ATTACHED_TO_DESKTOP = 0x00000001
DISPLAY_DEVICE_PRIMARY_DEVICE = 0x00000004

ENUM_CURRENT_SETTINGS = -1
CDS_UPDATEREGISTRY = 0x00000001
CDS_TEST = 0x00000002
DISP_CHANGE_SUCCESSFUL = 0

DM_PELSWIDTH = 0x00080000
DM_PELSHEIGHT = 0x00100000
DM_DISPLAYFREQUENCY = 0x00400000

INPUT_MOUSE = 0
INPUT_KEYBOARD = 1

MOUSEEVENTF_MOVE = 0x0001
MOUSEEVENTF_LEFTDOWN = 0x0002
MOUSEEVENTF_LEFTUP = 0x0004
MOUSEEVENTF_RIGHTDOWN = 0x0008
MOUSEEVENTF_RIGHTUP = 0x0010
MOUSEEVENTF_MIDDLEDOWN = 0x0020
MOUSEEVENTF_MIDDLEUP = 0x0040
MOUSEEVENTF_WHEEL = 0x0800
MOUSEEVENTF_HWHEEL = 0x1000
MOUSEEVENTF_VIRTUALDESK = 0x4000
MOUSEEVENTF_ABSOLUTE = 0x8000

KEYEVENTF_EXTENDEDKEY = 0x0001
KEYEVENTF_KEYUP = 0x0002
KEYEVENTF_UNICODE = 0x0004

VIRTUAL_HINTS = (
    "virtual",
    "vdd",
    "idd",
    "indirect",
    "mtt",
    "parsec",
    "spacedesk",
    "usbmmidd",
    "amyuni",
    "dummy",
)

EXTENDED_VKS = {
    0x21, 0x22, 0x23, 0x24,  # PgUp, PgDn, End, Home
    0x25, 0x26, 0x27, 0x28,  # Arrow keys
    0x2D, 0x2E,              # Ins, Del
    0x5B, 0x5C,              # Left/Right Win
    0x6F,                    # Numpad /
    0xA3, 0xA5,              # Right Ctrl, Right Alt
    0xAD, 0xAE, 0xAF, 0xB3,  # Mute, Vol-, Vol+, Play/Pause
}


class RECT(ctypes.Structure):
    _fields_ = [
        ("left", wintypes.LONG),
        ("top", wintypes.LONG),
        ("right", wintypes.LONG),
        ("bottom", wintypes.LONG),
    ]


class MONITORINFOEXW(ctypes.Structure):
    _fields_ = [
        ("cbSize", wintypes.DWORD),
        ("rcMonitor", RECT),
        ("rcWork", RECT),
        ("dwFlags", wintypes.DWORD),
        ("szDevice", wintypes.WCHAR * 32),
    ]


class DISPLAY_DEVICEW(ctypes.Structure):
    _fields_ = [
        ("cb", wintypes.DWORD),
        ("DeviceName", wintypes.WCHAR * 32),
        ("DeviceString", wintypes.WCHAR * 128),
        ("StateFlags", wintypes.DWORD),
        ("DeviceID", wintypes.WCHAR * 128),
        ("DeviceKey", wintypes.WCHAR * 128),
    ]


class DEVMODEW(ctypes.Structure):
    _fields_ = [
        ("dmDeviceName", wintypes.WCHAR * 32),
        ("dmSpecVersion", wintypes.WORD),
        ("dmDriverVersion", wintypes.WORD),
        ("dmSize", wintypes.WORD),
        ("dmDriverExtra", wintypes.WORD),
        ("dmFields", wintypes.DWORD),
        ("dmPositionX", wintypes.LONG),
        ("dmPositionY", wintypes.LONG),
        ("dmDisplayOrientation", wintypes.DWORD),
        ("dmDisplayFixedOutput", wintypes.DWORD),
        ("dmColor", ctypes.c_short),
        ("dmDuplex", ctypes.c_short),
        ("dmYResolution", ctypes.c_short),
        ("dmTTOption", ctypes.c_short),
        ("dmCollate", ctypes.c_short),
        ("dmFormName", wintypes.WCHAR * 32),
        ("dmLogPixels", wintypes.WORD),
        ("dmBitsPerPel", wintypes.DWORD),
        ("dmPelsWidth", wintypes.DWORD),
        ("dmPelsHeight", wintypes.DWORD),
        ("dmDisplayFlags", wintypes.DWORD),
        ("dmDisplayFrequency", wintypes.DWORD),
        ("dmICMMethod", wintypes.DWORD),
        ("dmICMIntent", wintypes.DWORD),
        ("dmMediaType", wintypes.DWORD),
        ("dmDitherType", wintypes.DWORD),
        ("dmReserved1", wintypes.DWORD),
        ("dmReserved2", wintypes.DWORD),
        ("dmPanningWidth", wintypes.DWORD),
        ("dmPanningHeight", wintypes.DWORD),
    ]


ULONG_PTR = ctypes.c_size_t


class MOUSEINPUT(ctypes.Structure):
    _fields_ = [
        ("dx", wintypes.LONG),
        ("dy", wintypes.LONG),
        ("mouseData", wintypes.DWORD),
        ("dwFlags", wintypes.DWORD),
        ("time", wintypes.DWORD),
        ("dwExtraInfo", ULONG_PTR),
    ]


class KEYBDINPUT(ctypes.Structure):
    _fields_ = [
        ("wVk", wintypes.WORD),
        ("wScan", wintypes.WORD),
        ("dwFlags", wintypes.DWORD),
        ("time", wintypes.DWORD),
        ("dwExtraInfo", ULONG_PTR),
    ]


class HARDWAREINPUT(ctypes.Structure):
    _fields_ = [
        ("uMsg", wintypes.DWORD),
        ("wParamL", wintypes.WORD),
        ("wParamH", wintypes.WORD),
    ]


class _INPUT_UNION(ctypes.Union):
    _fields_ = [
        ("mi", MOUSEINPUT),
        ("ki", KEYBDINPUT),
        ("hi", HARDWAREINPUT),
    ]


class INPUT(ctypes.Structure):
    _fields_ = [
        ("type", wintypes.DWORD),
        ("union", _INPUT_UNION),
    ]


MONITORENUMPROC = ctypes.WINFUNCTYPE(
    wintypes.BOOL,
    wintypes.HMONITOR,
    wintypes.HDC,
    ctypes.POINTER(RECT),
    wintypes.LPARAM,
)


@dataclass
class MonitorInfo:
    id: int
    device_name: str
    adapter_name: str
    monitor_name: str
    x: int
    y: int
    width: int
    height: int
    refresh_hz: int
    primary: bool
    is_virtual: bool

    @property
    def label(self) -> str:
        tag = "Main" if self.primary else ("Virtual" if self.is_virtual else "Extended")
        return f"Display {self.id + 1} ({tag}) - {self.width}x{self.height}@{self.refresh_hz}Hz"

    def to_wire_dict(self) -> dict[str, Any]:
        return {
            "id": self.id,
            "deviceName": self.device_name,
            "name": self.label,
            "adapter": self.adapter_name,
            "x": self.x,
            "y": self.y,
            "width": self.width,
            "height": self.height,
            "refreshHz": self.refresh_hz,
            "primary": self.primary,
            "isVirtual": self.is_virtual,
        }


def _enumerate_adapter_map() -> dict[str, tuple[str, str]]:
    """Map \\\\.\\DISPLAYx -> (adapter_string, monitor_string)."""
    mapping: dict[str, tuple[str, str]] = {}
    i = 0
    while True:
        dev = DISPLAY_DEVICEW()
        dev.cb = ctypes.sizeof(DISPLAY_DEVICEW)
        if not user32.EnumDisplayDevicesW(None, i, ctypes.byref(dev), 0):
            break
        if dev.StateFlags & DISPLAY_DEVICE_ATTACHED_TO_DESKTOP:
            mon_dev = DISPLAY_DEVICEW()
            mon_dev.cb = ctypes.sizeof(DISPLAY_DEVICEW)
            mon_name = "Display"
            if user32.EnumDisplayDevicesW(dev.DeviceName, 0, ctypes.byref(mon_dev), 0):
                mon_name = mon_dev.DeviceString or "Display"
            mapping[dev.DeviceName] = (dev.DeviceString, mon_name)
        i += 1
    return mapping


def _get_current_refresh_hz(device_name: str) -> int:
    dm = DEVMODEW()
    dm.dmSize = ctypes.sizeof(DEVMODEW)
    if user32.EnumDisplaySettingsW(device_name, ENUM_CURRENT_SETTINGS, ctypes.byref(dm)):
        return int(dm.dmDisplayFrequency or 60)
    return 60


def list_monitors() -> list[MonitorInfo]:
    """Return all currently active Windows monitors with exact physical pixel bounds."""
    adapter_map = _enumerate_adapter_map()
    monitors: list[MonitorInfo] = []

    def _cb(hmon: int, _hdc: int, _lprect: Any, _lparam: int) -> bool:
        info = MONITORINFOEXW()
        info.cbSize = ctypes.sizeof(MONITORINFOEXW)
        if user32.GetMonitorInfoW(hmon, ctypes.byref(info)):
            r = info.rcMonitor
            dev_name = info.szDevice
            adapter_str, mon_str = adapter_map.get(dev_name, ("Display Adapter", "Monitor"))
            combined = f"{adapter_str} {mon_str}".lower()
            is_primary = bool(info.dwFlags & MONITORINFOF_PRIMARY)
            is_virtual = any(h in combined for h in VIRTUAL_HINTS)
            monitors.append(
                MonitorInfo(
                    id=len(monitors),
                    device_name=dev_name,
                    adapter_name=adapter_str,
                    monitor_name=mon_str,
                    x=int(r.left),
                    y=int(r.top),
                    width=int(r.right - r.left),
                    height=int(r.bottom - r.top),
                    refresh_hz=_get_current_refresh_hz(dev_name),
                    primary=is_primary,
                    is_virtual=is_virtual,
                )
            )
        return True

    cb = MONITORENUMPROC(_cb)
    user32.EnumDisplayMonitors(None, None, cb, 0)

    # Sort cleanly: Primary first or preserve order, assign sequential id 0..N-1
    monitors.sort(key=lambda m: (0 if m.primary else 1, m.x, m.y))
    for idx, m in enumerate(monitors):
        m.id = idx
    return monitors


def detect_virtual_driver_status() -> dict[str, Any]:
    """Check whether any Virtual Display Driver adapter exists (active or disconnected)."""
    active_monitors = list_monitors()
    virtual_adapters: list[str] = []
    i = 0
    while True:
        dev = DISPLAY_DEVICEW()
        dev.cb = ctypes.sizeof(DISPLAY_DEVICEW)
        if not user32.EnumDisplayDevicesW(None, i, ctypes.byref(dev), 0):
            break
        desc = f"{dev.DeviceString} {dev.DeviceID}".lower()
        if any(h in desc for h in VIRTUAL_HINTS):
            virtual_adapters.append(dev.DeviceString)
        i += 1

    return {
        "driverPresent": len(virtual_adapters) > 0,
        "virtualAdapters": virtual_adapters,
        "activeMonitorCount": len(active_monitors),
        "hasExtendedMonitor": len(active_monitors) > 1,
    }


def switch_windows_extend_mode() -> bool:
    """Invoke Windows DisplaySwitch.exe /extend to activate secondary monitors."""
    try:
        subprocess.Popen(["displayswitch.exe", "/extend"])
        return True
    except Exception:
        return False


def set_monitor_resolution(device_name: str, width: int, height: int, refresh_hz: int = 60) -> tuple[bool, str]:
    """Change resolution on a specific Windows display adapter if supported."""
    dm = DEVMODEW()
    dm.dmSize = ctypes.sizeof(DEVMODEW)
    if not user32.EnumDisplaySettingsW(device_name, ENUM_CURRENT_SETTINGS, ctypes.byref(dm)):
        return False, f"Cannot read display settings for {device_name}"

    dm.dmPelsWidth = int(width)
    dm.dmPelsHeight = int(height)
    dm.dmDisplayFrequency = int(refresh_hz)
    dm.dmFields = DM_PELSWIDTH | DM_PELSHEIGHT | DM_DISPLAYFREQUENCY

    res = user32.ChangeDisplaySettingsExW(device_name, ctypes.byref(dm), None, CDS_TEST, None)
    if res != DISP_CHANGE_SUCCESSFUL:
        # Retry without forcing refresh rate
        dm.dmFields = DM_PELSWIDTH | DM_PELSHEIGHT
        res = user32.ChangeDisplaySettingsExW(device_name, ctypes.byref(dm), None, CDS_TEST, None)
        if res != DISP_CHANGE_SUCCESSFUL:
            return False, f"Resolution {width}x{height} not supported by {device_name} (code={res})"

    apply_res = user32.ChangeDisplaySettingsExW(
        device_name, ctypes.byref(dm), None, CDS_UPDATEREGISTRY, None
    )
    if apply_res == DISP_CHANGE_SUCCESSFUL:
        return True, f"Set {device_name} to {width}x{height}"
    return False, f"Failed to apply resolution (code={apply_res})"


class InputInjector:
    """Injects multi-monitor absolute touch/mouse, relative trackpad, scroll, and keyboard events."""

    def _send_mouse(self, dx: int, dy: int, flags: int, mouse_data: int = 0) -> None:
        inp = INPUT()
        inp.type = INPUT_MOUSE
        inp.union.mi = MOUSEINPUT(
            dx=dx,
            dy=dy,
            mouseData=ctypes.c_ulong(mouse_data & 0xFFFFFFFF).value,
            dwFlags=flags,
            time=0,
            dwExtraInfo=0,
        )
        user32.SendInput(1, ctypes.byref(inp), ctypes.sizeof(INPUT))

    def _virtual_bounds(self) -> tuple[int, int, int, int]:
        return (
            int(user32.GetSystemMetrics(SM_XVIRTUALSCREEN)),
            int(user32.GetSystemMetrics(SM_YVIRTUALSCREEN)),
            int(user32.GetSystemMetrics(SM_CXVIRTUALSCREEN)),
            int(user32.GetSystemMetrics(SM_CYVIRTUALSCREEN)),
        )

    def mouse_abs(self, monitor: MonitorInfo, nx: float, ny: float, action: str) -> None:
        vx, vy, vw, vh = self._virtual_bounds()
        abs_x, abs_y = normalize_virtualdesk_coords(
            nx, ny, monitor.x, monitor.y, monitor.width, monitor.height, vx, vy, vw, vh
        )
        base_flags = MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK

        if action == "move":
            self._send_mouse(abs_x, abs_y, base_flags)
        elif action == "down":
            self._send_mouse(abs_x, abs_y, base_flags | MOUSEEVENTF_LEFTDOWN)
        elif action == "up":
            self._send_mouse(abs_x, abs_y, base_flags | MOUSEEVENTF_LEFTUP)
        elif action == "click":
            self._send_mouse(abs_x, abs_y, base_flags | MOUSEEVENTF_LEFTDOWN)
            self._send_mouse(abs_x, abs_y, base_flags | MOUSEEVENTF_LEFTUP)
        elif action == "double_click":
            for _ in range(2):
                self._send_mouse(abs_x, abs_y, base_flags | MOUSEEVENTF_LEFTDOWN)
                self._send_mouse(abs_x, abs_y, base_flags | MOUSEEVENTF_LEFTUP)
                time.sleep(0.02)
        elif action == "right_click":
            self._send_mouse(abs_x, abs_y, base_flags | MOUSEEVENTF_RIGHTDOWN)
            self._send_mouse(abs_x, abs_y, base_flags | MOUSEEVENTF_RIGHTUP)
        elif action == "right_down":
            self._send_mouse(abs_x, abs_y, base_flags | MOUSEEVENTF_RIGHTDOWN)
        elif action == "right_up":
            self._send_mouse(abs_x, abs_y, base_flags | MOUSEEVENTF_RIGHTUP)
        elif action == "middle_click":
            self._send_mouse(abs_x, abs_y, base_flags | MOUSEEVENTF_MIDDLEDOWN)
            self._send_mouse(abs_x, abs_y, base_flags | MOUSEEVENTF_MIDDLEUP)

    def mouse_rel(self, dx: int, dy: int, action: str) -> None:
        if action == "move":
            if dx != 0 or dy != 0:
                self._send_mouse(dx, dy, MOUSEEVENTF_MOVE)
        elif action == "left_down":
            self._send_mouse(dx, dy, MOUSEEVENTF_MOVE | MOUSEEVENTF_LEFTDOWN)
        elif action == "left_up":
            self._send_mouse(dx, dy, MOUSEEVENTF_MOVE | MOUSEEVENTF_LEFTUP)
        elif action == "click":
            self._send_mouse(0, 0, MOUSEEVENTF_LEFTDOWN)
            self._send_mouse(0, 0, MOUSEEVENTF_LEFTUP)
        elif action == "double_click":
            for _ in range(2):
                self._send_mouse(0, 0, MOUSEEVENTF_LEFTDOWN)
                self._send_mouse(0, 0, MOUSEEVENTF_LEFTUP)
                time.sleep(0.02)
        elif action == "right_click":
            self._send_mouse(0, 0, MOUSEEVENTF_RIGHTDOWN)
            self._send_mouse(0, 0, MOUSEEVENTF_RIGHTUP)
        elif action == "middle_click":
            self._send_mouse(0, 0, MOUSEEVENTF_MIDDLEDOWN)
            self._send_mouse(0, 0, MOUSEEVENTF_MIDDLEUP)

    def scroll(self, dy: int, dx: int = 0, monitor: MonitorInfo | None = None, nx: float | None = None, ny: float | None = None) -> None:
        if monitor is not None and nx is not None and ny is not None:
            self.mouse_abs(monitor, nx, ny, "move")
        if dy != 0:
            self._send_mouse(0, 0, MOUSEEVENTF_WHEEL, int(dy))
        if dx != 0:
            self._send_mouse(0, 0, MOUSEEVENTF_HWHEEL, int(dx))

    def send_text(self, text: str) -> None:
        """Type arbitrary Unicode string cleanly via KEYEVENTF_UNICODE."""
        inputs: list[INPUT] = []
        for ch in text:
            code = ord(ch)
            for flags in (KEYEVENTF_UNICODE, KEYEVENTF_UNICODE | KEYEVENTF_KEYUP):
                inp = INPUT()
                inp.type = INPUT_KEYBOARD
                inp.union.ki = KEYBDINPUT(wVk=0, wScan=code, dwFlags=flags, time=0, dwExtraInfo=0)
                inputs.append(inp)
        if inputs:
            arr = (INPUT * len(inputs))(*inputs)
            user32.SendInput(len(inputs), arr, ctypes.sizeof(INPUT))

    def send_vkey(self, vk: int, down: bool | None = None) -> None:
        """Press, release, or tap a Windows Virtual Key code."""
        ext = KEYEVENTF_EXTENDEDKEY if vk in EXTENDED_VKS else 0
        actions = [ext] if down is True else ([ext | KEYEVENTF_KEYUP] if down is False else [ext, ext | KEYEVENTF_KEYUP])
        for flags in actions:
            inp = INPUT()
            inp.type = INPUT_KEYBOARD
            inp.union.ki = KEYBDINPUT(wVk=vk, wScan=0, dwFlags=flags, time=0, dwExtraInfo=0)
            user32.SendInput(1, ctypes.byref(inp), ctypes.sizeof(INPUT))

    def send_combo(self, vks: list[int]) -> None:
        """Tap a key chord like [VK_CONTROL, ord('C')] or [VK_MENU, VK_TAB]."""
        for vk in vks:
            self.send_vkey(vk, down=True)
        for vk in reversed(vks):
            self.send_vkey(vk, down=False)
