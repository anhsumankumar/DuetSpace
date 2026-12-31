# DuetSpace (ChaloDisplay) — Wireless Extended Monitor (Laptop + Flutter Phone App)

Download the Android APK directly from the [GitHub Releases](https://github.com/anhsumankumar/DuetSpace/releases) page.

Use your Android phone as a smooth, low-latency **second extended monitor** for your Windows laptop over the **same WiFi** (or phone hotspot).

## Architecture
- **`phone_app/` (Flutter + Kotlin Native Hardware Decoder)**:
  - Auto-discovers your laptop on the same WiFi via UDP broadcast (`47890`) or connects via IP (`47891`).
  - Uses Android's hardware **`MediaCodec` (`video/avc`)** rendering directly onto Flutter's GPU `SurfaceProducer` texture (`< 20–35 ms` low-latency pipeline, 60 FPS).
  - Supports **Direct Touch** (tap = click, drag = drag, long-press / 2-finger tap = right-click, 2-finger drag = scroll), **Trackpad Mode**, **Zoom/View Mode**, and **Virtual Keyboard + Windows shortcuts**.
- **`windows_host/` (Python + Win32 + FFmpeg)**:
  - Captures any Windows monitor (automatically choosing Display 2 / Virtual Monitor when Extend mode is active) using FFmpeg with GPU hardware H.264 encoding (`h264_nvenc` / `h264_qsv` / `h264_amf` / `h264_mf` / `libx264`).
  - Maps touch & keyboard events accurately across extended multi-monitor virtual desktop coordinates via Win32 `SendInput`.
  - Includes 1-click scripts for **Virtual Display Driver** (`VirtualDrivers.Virtual-Display-Driver`) and **Windows Firewall** rules.

---

## Quick Start

### 1. Start the Laptop Host
Double-click:
- `Start_Laptop_Host.bat` (or run `python windows_host/host_app.py`)

### 2. Enable True Extended Display (2nd Monitor on Windows)
A phone app alone mirrors an existing display until Windows sees a second display adapter.
Inside **ChaloDisplay Host**:
1. Click **`1. Install Virtual Monitor (True Extend)`** (installs the open-source `VirtualDrivers.Virtual-Display-Driver` with Admin UAC permission).
2. Click **`2. Switch Windows to Extend (Win+P)`** (or press `Win + P` -> **Extend**).
3. Click **`Refresh Monitors`** — Display 2 will now be selected automatically!
4. Click **`Allow WiFi Firewall`** if your phone cannot discover the laptop on WiFi.

*(Even before adding a virtual monitor, you can still connect immediately in Mirror fallback mode to test 60 FPS streaming and touch controls.)*

### 3. Install & Open the Phone App
Install the built APK on your Android phone:
- `phone_app/build/app/outputs/flutter-apk/app-release.apk`

Connect your phone and laptop to the **same WiFi** (or laptop connected to your phone's hotspot), open **ChaloDisplay**, and tap your laptop name!
