"""ChaloDisplay Windows Host App (GUI + Headless CLI)."""

from __future__ import annotations

import argparse
import subprocess
import sys
import time
import tkinter as tk
from pathlib import Path
from tkinter import messagebox, ttk

from server import DisplayHostServer, HostStats, get_local_ipv4_addresses
from win32_native import detect_virtual_driver_status, switch_windows_extend_mode

HERE = Path(__file__).resolve().parent


def run_powershell_script(script_name: str) -> None:
    script_path = HERE / script_name
    if not script_path.exists():
        messagebox.showerror("Missing Script", f"Could not find {script_path}")
        return
    subprocess.Popen(
        [
            "powershell.exe",
            "-NoProfile",
            "-ExecutionPolicy",
            "Bypass",
            "-File",
            str(script_path),
        ]
    )


class ChaloHostWindow:
    """Modern dark-themed desktop control panel for ChaloDisplay."""

    QUALITY_PRESETS = {
        "Smooth 60fps • 8 Mbps (Recommended)": (60, 8_000_000),
        "Ultra Crisp Text • 14 Mbps • 60fps": (60, 14_000_000),
        "Extreme 5GHz • 20 Mbps • 60fps": (60, 20_000_000),
        "Battery Saver • 30fps • 4 Mbps": (30, 4_000_000),
    }

    RES_PRESETS = {
        "Auto (up to 1920x1080)": (1920, 1080),
        "HD Smooth (1280x720)": (1280, 720),
        "Phone Wide (2400x1080)": (2400, 1080),
    }

    def __init__(self, root: tk.Tk) -> None:
        self.root = root
        self.root.title("DuetSpace — Wireless Extended Monitor Host")
        self.root.geometry("760x660")
        self.root.minsize(700, 600)
        self.root.configure(bg="#0B0F17")

        icon_path = HERE / "duetspace_icon.png"
        if icon_path.exists():
            try:
                self._window_icon = tk.PhotoImage(file=str(icon_path))
                self.root.iconphoto(True, self._window_icon)
            except Exception:
                pass

        self.server = DisplayHostServer(
            on_status_change=self._on_status_threadsafe,
            on_log=self._on_log_threadsafe,
        )

        self._build_styles()
        self._build_ui()
        self._refresh_monitors_ui()
        self.server.start()
        self._schedule_monitor_watch()
        self.root.protocol("WM_DELETE_WINDOW", self._on_close)

    def _build_styles(self) -> None:
        style = ttk.Style()
        style.theme_use("clam")
        style.configure("TCombobox", fieldbackground="#182235", background="#1E293B", foreground="#F8FAFC")

    def _build_ui(self) -> None:
        bg = "#0B0F17"
        card = "#131A26"
        border = "#22304A"
        fg = "#F8FAFC"
        muted = "#94A3B8"
        accent = "#38BDF8"

        container = tk.Frame(self.root, bg=bg, padx=20, pady=16)
        container.pack(fill=tk.BOTH, expand=True)

        # Header
        hdr = tk.Frame(container, bg=bg)
        hdr.pack(fill=tk.X, pady=(0, 12))
        tk.Label(
            hdr,
            text="ChaloDisplay Host",
            font=("Segoe UI", 20, "bold"),
            fg=fg,
            bg=bg,
        ).pack(side=tk.LEFT)

        self.toggle_btn = tk.Button(
            hdr,
            text="Stop Server",
            command=self._toggle_server,
            font=("Segoe UI", 10, "bold"),
            bg="#EF4444",
            fg="#FFFFFF",
            activebackground="#DC2626",
            relief=tk.FLAT,
            padx=16,
            pady=6,
            cursor="hand2",
        )
        self.toggle_btn.pack(side=tk.RIGHT)

        # Connection Card
        conn_card = tk.Frame(container, bg=card, highlightbackground=border, highlightthickness=1, padx=16, pady=14)
        conn_card.pack(fill=tk.X, pady=(0, 12))

        ips = get_local_ipv4_addresses()
        self.ip_label = tk.Label(
            conn_card,
            text=f"Same WiFi Address:   {ips[0]} : 47891",
            font=("Consolas", 14, "bold"),
            fg=accent,
            bg=card,
        )
        self.ip_label.pack(anchor=tk.W)

        self.sub_ip_label = tk.Label(
            conn_card,
            text=f"All IPs: {', '.join(ips)}  •  Auto-Discovery UDP 47890 active  •  Encoder: {self.server.encoder_name or 'Missing FFmpeg'}",
            font=("Segoe UI", 9),
            fg=muted,
            bg=card,
        )
        self.sub_ip_label.pack(anchor=tk.W, pady=(4, 8))

        self.client_label = tk.Label(
            conn_card,
            text="Phone Status: Waiting for phone on same WiFi...",
            font=("Segoe UI", 10, "bold"),
            fg="#FBBF24",
            bg=card,
        )
        self.client_label.pack(anchor=tk.W)

        # Extended Display Card
        ext_card = tk.Frame(container, bg=card, highlightbackground=border, highlightthickness=1, padx=16, pady=14)
        ext_card.pack(fill=tk.X, pady=(0, 12))

        top_ext = tk.Frame(ext_card, bg=card)
        top_ext.pack(fill=tk.X)

        self.ext_banner = tk.Label(
            top_ext,
            text="Checking displays...",
            font=("Segoe UI", 11, "bold"),
            fg=fg,
            bg=card,
        )
        self.ext_banner.pack(side=tk.LEFT)

        tk.Button(
            top_ext,
            text="Refresh Monitors",
            command=self._refresh_monitors_ui,
            font=("Segoe UI", 9),
            bg="#1E293B",
            fg=fg,
            relief=tk.FLAT,
            padx=10,
            pady=4,
            cursor="hand2",
        ).pack(side=tk.RIGHT)

        self.ext_hint = tk.Label(
            ext_card,
            text="",
            font=("Segoe UI", 9),
            fg=muted,
            bg=card,
            justify=tk.LEFT,
            wraplength=680,
        )
        self.ext_hint.pack(anchor=tk.W, pady=(6, 10))

        btn_row = tk.Frame(ext_card, bg=card)
        btn_row.pack(fill=tk.X)

        tk.Button(
            btn_row,
            text="1. Install Virtual Monitor (True Extend)",
            command=lambda: run_powershell_script("setup_virtual_display.ps1"),
            font=("Segoe UI", 9, "bold"),
            bg="#2563EB",
            fg="#FFFFFF",
            relief=tk.FLAT,
            padx=12,
            pady=7,
            cursor="hand2",
        ).pack(side=tk.LEFT, padx=(0, 8))

        tk.Button(
            btn_row,
            text="2. Switch Windows to Extend (Win+P)",
            command=self._activate_extend_mode,
            font=("Segoe UI", 9, "bold"),
            bg="#0EA5E9",
            fg="#FFFFFF",
            relief=tk.FLAT,
            padx=12,
            pady=7,
            cursor="hand2",
        ).pack(side=tk.LEFT, padx=(0, 8))

        tk.Button(
            btn_row,
            text="Allow WiFi Firewall",
            command=lambda: run_powershell_script("firewall_setup.ps1"),
            font=("Segoe UI", 9),
            bg="#1E293B",
            fg=fg,
            relief=tk.FLAT,
            padx=12,
            pady=7,
            cursor="hand2",
        ).pack(side=tk.LEFT)

        # Stream Controls Card
        ctrl_card = tk.Frame(container, bg=card, highlightbackground=border, highlightthickness=1, padx=16, pady=14)
        ctrl_card.pack(fill=tk.X, pady=(0, 12))

        grid = tk.Frame(ctrl_card, bg=card)
        grid.pack(fill=tk.X)

        tk.Label(grid, text="Display to Share:", font=("Segoe UI", 10), fg=fg, bg=card).grid(
            row=0, column=0, sticky=tk.W, pady=5, padx=(0, 12)
        )
        self.monitor_var = tk.StringVar()
        self.monitor_combo = ttk.Combobox(grid, textvariable=self.monitor_var, state="readonly", width=48)
        self.monitor_combo.grid(row=0, column=1, sticky=tk.EW, pady=5)
        self.monitor_combo.bind("<<ComboboxSelected>>", self._on_config_changed)

        tk.Label(grid, text="Quality & Speed:", font=("Segoe UI", 10), fg=fg, bg=card).grid(
            row=1, column=0, sticky=tk.W, pady=5, padx=(0, 12)
        )
        self.quality_var = tk.StringVar(value="Smooth 60fps • 8 Mbps (Recommended)")
        self.quality_combo = ttk.Combobox(
            grid,
            textvariable=self.quality_var,
            values=list(self.QUALITY_PRESETS.keys()),
            state="readonly",
            width=48,
        )
        self.quality_combo.grid(row=1, column=1, sticky=tk.EW, pady=5)
        self.quality_combo.bind("<<ComboboxSelected>>", self._on_config_changed)

        tk.Label(grid, text="Max Stream Size:", font=("Segoe UI", 10), fg=fg, bg=card).grid(
            row=2, column=0, sticky=tk.W, pady=5, padx=(0, 12)
        )
        self.res_var = tk.StringVar(value="Auto (up to 1920x1080)")
        self.res_combo = ttk.Combobox(
            grid,
            textvariable=self.res_var,
            values=list(self.RES_PRESETS.keys()),
            state="readonly",
            width=48,
        )
        self.res_combo.grid(row=2, column=1, sticky=tk.EW, pady=5)
        self.res_combo.bind("<<ComboboxSelected>>", self._on_config_changed)

        grid.columnconfigure(1, weight=1)

        # Log Box
        log_frame = tk.Frame(container, bg=card, highlightbackground=border, highlightthickness=1, padx=10, pady=8)
        log_frame.pack(fill=tk.BOTH, expand=True)
        tk.Label(log_frame, text="Activity Log", font=("Segoe UI", 9, "bold"), fg=muted, bg=card).pack(anchor=tk.W)
        self.log_text = tk.Text(
            log_frame,
            height=7,
            bg="#080B11",
            fg="#CBD5E1",
            font=("Consolas", 9),
            relief=tk.FLAT,
            state=tk.DISABLED,
        )
        self.log_text.pack(fill=tk.BOTH, expand=True, pady=(4, 0))

    def _activate_extend_mode(self) -> None:
        switch_windows_extend_mode()
        self.root.after(1500, self._refresh_monitors_ui)

    def _schedule_monitor_watch(self) -> None:
        """Auto-detect when a virtual/external monitor becomes active without manual refresh."""
        try:
            prev_count = len(self.server._monitors)
            fresh = self.server.refresh_monitors(auto_pick_extended=False)
            if len(fresh) != prev_count:
                self._refresh_monitors_ui()
                active = self.server.get_active_monitor()
                if active and self.server.get_stats().client_connected:
                    self.server.set_stream_config(monitor_id=active.id)
        except Exception:
            pass
        if self.root.winfo_exists():
            self.root.after(3000, self._schedule_monitor_watch)

    def _refresh_monitors_ui(self) -> None:
        monitors = self.server.refresh_monitors(auto_pick_extended=True)
        drv = detect_virtual_driver_status()
        labels = [m.label for m in monitors]
        self.monitor_combo["values"] = labels
        active = self.server.get_active_monitor()
        if active and active.label in labels:
            self.monitor_var.set(active.label)
        elif labels:
            self.monitor_var.set(labels[0])

        if len(monitors) > 1:
            self.ext_banner.config(text="Extended Display Ready (2+ Monitors Active)", fg="#34D399")
            self.ext_hint.config(
                text=f"Great! Windows sees {len(monitors)} monitors. Drag any window onto Display {active.id + 1 if active else 2} to show it independently on your phone."
            )
        elif drv.get("driverPresent"):
            self.ext_banner.config(text="Virtual Monitor Installed (Currently Inactive)", fg="#FBBF24")
            self.ext_hint.config(
                text="Virtual Display Driver is installed! Click 'Switch Windows to Extend (Win+P)' above so Windows activates Monitor 2."
            )
        else:
            self.ext_banner.config(text="Single Monitor Mode (Mirror Fallback Active)", fg="#FBBF24")
            self.ext_hint.config(
                text="Right now Windows has only 1 monitor. You can already test streaming your laptop screen! For TRUE dual-screen Extend mode, click '1. Install Virtual Monitor (True Extend)'."
            )

    def _on_config_changed(self, _event=None) -> None:
        monitors = self.server.refresh_monitors(auto_pick_extended=False)
        selected_label = self.monitor_var.get()
        mon_id = 0
        for m in monitors:
            if m.label == selected_label:
                mon_id = m.id
                break
        fps, bitrate = self.QUALITY_PRESETS.get(self.quality_var.get(), (60, 8_000_000))
        max_w, max_h = self.RES_PRESETS.get(self.res_var.get(), (1920, 1080))
        self.server.set_stream_config(
            monitor_id=mon_id,
            fps=fps,
            bitrate_bps=bitrate,
            max_width=max_w,
            max_height=max_h,
        )

    def _toggle_server(self) -> None:
        if self.server.get_stats().running:
            self.server.stop()
        else:
            self.server.start()

    def _on_status_threadsafe(self, stats: HostStats) -> None:
        self.root.after(0, lambda: self._update_status_ui(stats))

    def _on_log_threadsafe(self, msg: str) -> None:
        self.root.after(0, lambda: self._append_log(msg))

    def _update_status_ui(self, stats: HostStats) -> None:
        if stats.running:
            self.toggle_btn.config(text="Stop Server", bg="#EF4444")
        else:
            self.toggle_btn.config(text="Start Server", bg="#10B981")

        if stats.client_connected:
            mbps = stats.kbps / 1000.0
            self.client_label.config(
                text=f"Connected: {stats.client_name} ({stats.client_ip})  •  {stats.stream_width}x{stats.stream_height}  •  {stats.fps:.0f} FPS  •  {mbps:.1f} Mbps",
                fg="#34D399",
            )
        elif stats.running:
            self.client_label.config(
                text="Phone Status: Waiting for phone on same WiFi... (Open ChaloDisplay app on phone)",
                fg="#FBBF24",
            )
        else:
            self.client_label.config(text="Phone Status: Server Stopped", fg="#94A3B8")

    def _append_log(self, msg: str) -> None:
        ts = time.strftime("%H:%M:%S")
        self.log_text.config(state=tk.NORMAL)
        self.log_text.insert(tk.END, f"[{ts}] {msg}\n")
        self.log_text.see(tk.END)
        self.log_text.config(state=tk.DISABLED)

    def _on_close(self) -> None:
        self.server.stop()
        self.root.destroy()


def run_headless() -> None:
    srv = DisplayHostServer(on_log=lambda m: print(f"[ChaloHost] {m}", flush=True))
    if not srv.start():
        sys.exit(1)
    ips = get_local_ipv4_addresses()
    print(f"ChaloDisplay headless running on {ips[0]}:47891 (Ctrl+C to stop)", flush=True)
    try:
        while True:
            time.sleep(1.0)
    except KeyboardInterrupt:
        srv.stop()


def main() -> None:
    parser = argparse.ArgumentParser(description="ChaloDisplay Windows Host")
    parser.add_argument("--headless", action="store_true", help="Run without GUI window")
    args = parser.parse_args()

    if args.headless:
        run_headless()
        return

    root = tk.Tk()
    ChaloHostWindow(root)
    root.mainloop()


if __name__ == "__main__":
    main()
