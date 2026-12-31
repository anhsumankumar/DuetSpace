"""WiFi UDP discovery + low-latency TCP H.264 stream & input server."""

from __future__ import annotations

import collections
import json
import os
import re
import socket
import subprocess
import threading
import time
from dataclasses import dataclass
from typing import Any, Callable

from encoder import (
    EncodedFrame,
    ScreenEncoderSession,
    compute_stream_dimensions,
    detect_best_h264_encoder,
    find_ffmpeg,
)
from protocol import (
    APP_NAME,
    CLIENT_LEN_STRUCT,
    DISCOVERY_PROBE,
    DISCOVERY_UDP_PORT,
    MSG_CODEC_CONFIG,
    MSG_VIDEO_FRAME,
    PROTOCOL_VERSION,
    STREAM_TCP_PORT,
    pack_server_json,
    pack_server_packet,
)
from win32_native import (
    InputInjector,
    MonitorInfo,
    detect_virtual_driver_status,
    list_monitors,
    set_monitor_resolution,
    switch_windows_extend_mode,
)


def get_local_ipv4_addresses() -> list[str]:
    """Return local LAN/WiFi IPv4 addresses sorted with primary route first."""
    ips: list[str] = []
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("8.8.8.8", 80))
        primary = s.getsockname()[0]
        s.close()
        if primary and not primary.startswith("127."):
            ips.append(primary)
    except Exception:
        pass

    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            ip = info[4][0]
            if ip and not ip.startswith(("127.", "169.254.")) and ip not in ips:
                ips.append(ip)
    except Exception:
        pass

    if not ips:
        try:
            out = subprocess.check_output(["ipconfig"], text=True, errors="ignore")
            for match in re.findall(r"IPv4 Address[^\d]*(\d+\.\d+\.\d+\.\d+)", out):
                if not match.startswith(("127.", "169.254.")) and match not in ips:
                    ips.append(match)
        except Exception:
            pass

    return ips or ["127.0.0.1"]


@dataclass
class HostStats:
    running: bool = False
    client_connected: bool = False
    client_name: str = ""
    client_ip: str = ""
    encoder: str = ""
    capture_mode: str = "gdigrab"
    stream_width: int = 1920
    stream_height: int = 1080
    fps: float = 0.0
    kbps: int = 0
    selected_monitor_id: int = 0
    monitor_count: int = 1
    has_extended_display: bool = False
    driver_present: bool = False
    last_error: str = ""


class ClientConnection:
    """Represents one connected phone client with bounded frame queue to avoid bufferbloat."""

    def __init__(self, sock: socket.socket, addr: tuple[str, int], host: DisplayHostServer) -> None:
        self.sock = sock
        self.ip = addr[0]
        self.port = addr[1]
        self.host = host
        self.device_name = addr[0]
        self.touch_enabled = True
        self.alive = True

        self._send_lock = threading.Lock()
        self._frame_cond = threading.Condition()
        self._frame_queue: collections.deque[tuple[int, bytes, int, bool]] = collections.deque()
        self._wait_for_keyframe = True
        self._sent_config = False

        self._sender_thread = threading.Thread(target=self._sender_loop, daemon=True)
        self._reader_thread = threading.Thread(target=self._reader_loop, daemon=True)

    def start(self) -> None:
        try:
            self.sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 262144)
        except Exception:
            pass
        self._sender_thread.start()
        self._reader_thread.start()

    def close(self) -> None:
        if not self.alive:
            return
        self.alive = False
        with self._frame_cond:
            self._frame_cond.notify_all()
        try:
            self.sock.shutdown(socket.SHUT_RDWR)
        except Exception:
            pass
        try:
            self.sock.close()
        except Exception:
            pass
        self.host.on_client_disconnected(self)

    def send_json(self, payload: dict[str, Any]) -> None:
        if not self.alive:
            return
        pkt = pack_server_json(payload, int(time.monotonic() * 1_000_000))
        self._write_raw(pkt)

    def queue_config(self, cfg_bytes: bytes) -> None:
        if not self.alive or not cfg_bytes:
            return
        pkt = pack_server_packet(MSG_CODEC_CONFIG, cfg_bytes, int(time.monotonic() * 1_000_000))
        self._write_raw(pkt)
        self._sent_config = True

    def queue_frame(self, frame: EncodedFrame) -> None:
        if not self.alive:
            return
        with self._frame_cond:
            if self._wait_for_keyframe and not frame.is_keyframe:
                return
            if frame.is_keyframe:
                self._wait_for_keyframe = False
            # Keep buffer strictly bounded (max 3 pending frames) so WiFi jitter never adds lag.
            if len(self._frame_queue) >= 3:
                if frame.is_keyframe:
                    self._frame_queue.clear()
                else:
                    self._frame_queue.clear()
                    self._wait_for_keyframe = True
                    return
            self._frame_queue.append((MSG_VIDEO_FRAME, frame.data, frame.timestamp_us, frame.is_keyframe))
            self._frame_cond.notify()

    def reset_keyframe_wait(self) -> None:
        with self._frame_cond:
            self._frame_queue.clear()
            self._wait_for_keyframe = True
            self._sent_config = False

    def _write_raw(self, data: bytes) -> bool:
        if not self.alive:
            return False
        with self._send_lock:
            try:
                self.sock.sendall(data)
                return True
            except Exception:
                self.close()
                return False

    def _sender_loop(self) -> None:
        while self.alive:
            item = None
            with self._frame_cond:
                while self.alive and not self._frame_queue:
                    self._frame_cond.wait(timeout=0.5)
                if not self.alive:
                    return
                if self._frame_queue:
                    item = self._frame_queue.popleft()
            if item is None:
                continue
            msg_type, payload, ts_us, _is_kf = item
            if not self._sent_config and self.host.current_codec_config:
                self.queue_config(self.host.current_codec_config)
            pkt = pack_server_packet(msg_type, payload, ts_us)
            if self._write_raw(pkt):
                self.host.record_tx_frame(len(pkt))

    def _recv_exact(self, n: int) -> bytes | None:
        buf = bytearray()
        while len(buf) < n and self.alive:
            try:
                chunk = self.sock.recv(n - len(buf))
            except Exception:
                return None
            if not chunk:
                return None
            buf.extend(chunk)
        return bytes(buf) if len(buf) == n else None

    def _reader_loop(self) -> None:
        while self.alive:
            hdr = self._recv_exact(4)
            if not hdr:
                break
            length = CLIENT_LEN_STRUCT.unpack(hdr)[0]
            if length <= 0 or length > 1_048_576:
                break
            body = self._recv_exact(length)
            if not body:
                break
            try:
                msg = json.loads(body.decode("utf-8"))
                self.host.handle_client_message(self, msg)
            except Exception:
                continue
        self.close()


class DisplayHostServer:
    """Orchestrates monitor detection, FFmpeg streaming, UDP discovery, and TCP input/video."""

    def __init__(
        self,
        tcp_port: int = STREAM_TCP_PORT,
        udp_port: int = DISCOVERY_UDP_PORT,
        on_status_change: Callable[[HostStats], None] | None = None,
        on_log: Callable[[str], None] | None = None,
    ) -> None:
        self.tcp_port = tcp_port
        self.udp_port = udp_port
        self.on_status_change = on_status_change
        self.on_log = on_log

        self.host_name = socket.gethostname() or "Windows-Laptop"
        self.injector = InputInjector()
        self.ffmpeg_bin = find_ffmpeg()
        self.encoder_name = detect_best_h264_encoder(self.ffmpeg_bin) if self.ffmpeg_bin else ""

        self.fps = 60
        self.bitrate_bps = 8_000_000
        self.max_width = 1920
        self.max_height = 1080

        self._lock = threading.RLock()
        self._running = False
        self._tcp_sock: socket.socket | None = None
        self._udp_sock: socket.socket | None = None
        self._encoder_session: ScreenEncoderSession | None = None
        self.current_codec_config: bytes = b""
        self._clients: list[ClientConnection] = []

        self._monitors: list[MonitorInfo] = []
        self._selected_monitor_id = 0
        self._driver_status: dict[str, Any] = {}

        # Metrics window
        self._tx_frames = 0
        self._tx_bytes = 0
        self._last_metric_t = time.monotonic()
        self._measured_fps = 0.0
        self._measured_kbps = 0
        self._last_error = ""

        self.refresh_monitors(auto_pick_extended=True)

    def _log(self, msg: str) -> None:
        if self.on_log:
            self.on_log(msg)

    def refresh_monitors(self, auto_pick_extended: bool = False) -> list[MonitorInfo]:
        with self._lock:
            self._monitors = list_monitors()
            self._driver_status = detect_virtual_driver_status()
            if self._monitors:
                if auto_pick_extended:
                    non_primary = [m for m in self._monitors if not m.primary]
                    if non_primary:
                        # Prefer virtual/extended monitor automatically!
                        virt = [m for m in non_primary if m.is_virtual]
                        self._selected_monitor_id = (virt[0] if virt else non_primary[0]).id
                    else:
                        self._selected_monitor_id = self._monitors[0].id
                elif self._selected_monitor_id >= len(self._monitors):
                    self._selected_monitor_id = 0
            return list(self._monitors)

    def get_active_monitor(self) -> MonitorInfo | None:
        with self._lock:
            if not self._monitors:
                self.refresh_monitors(auto_pick_extended=True)
            for m in self._monitors:
                if m.id == self._selected_monitor_id:
                    return m
            return self._monitors[0] if self._monitors else None

    def get_stats(self) -> HostStats:
        with self._lock:
            mon = self.get_active_monitor()
            out_w, out_h = (
                compute_stream_dimensions(mon.width, mon.height, self.max_width, self.max_height)
                if mon
                else (1920, 1080)
            )
            client = self._clients[-1] if self._clients else None
            return HostStats(
                running=self._running,
                client_connected=bool(self._clients),
                client_name=client.device_name if client else "",
                client_ip=client.ip if client else "",
                encoder=self.encoder_name or "not-found",
                capture_mode=self._encoder_session.last_capture_mode if self._encoder_session else "gdigrab",
                stream_width=out_w,
                stream_height=out_h,
                fps=self._measured_fps,
                kbps=self._measured_kbps,
                selected_monitor_id=self._selected_monitor_id,
                monitor_count=len(self._monitors),
                has_extended_display=len(self._monitors) > 1,
                driver_present=bool(self._driver_status.get("driverPresent")),
                last_error=self._last_error,
            )

    def _emit_status(self) -> None:
        if self.on_status_change:
            self.on_status_change(self.get_stats())

    def start(self) -> bool:
        with self._lock:
            if self._running:
                return True
            if not self.ffmpeg_bin:
                self._last_error = "ffmpeg.exe not found on PATH."
                self._log(self._last_error)
                self._emit_status()
                return False

            self._last_error = ""
            self.refresh_monitors(auto_pick_extended=False)

            try:
                tcp = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
                tcp.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                tcp.bind(("0.0.0.0", self.tcp_port))
                tcp.listen(4)
                self._tcp_sock = tcp
            except Exception as exc:
                self._last_error = f"TCP port {self.tcp_port} error: {exc}"
                self._log(self._last_error)
                self._emit_status()
                return False

            try:
                udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
                udp.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                udp.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
                udp.bind(("0.0.0.0", self.udp_port))
                self._udp_sock = udp
            except Exception as exc:
                self._log(f"UDP discovery warning on {self.udp_port}: {exc}")
                self._udp_sock = None

            self._running = True
            threading.Thread(target=self._accept_loop, daemon=True).start()
            if self._udp_sock:
                threading.Thread(target=self._udp_discovery_loop, daemon=True).start()
                threading.Thread(target=self._udp_broadcast_loop, daemon=True).start()
            threading.Thread(target=self._metrics_loop, daemon=True).start()

            ips = get_local_ipv4_addresses()
            self._log(f"Host started on {', '.join(ips)}:{self.tcp_port} (encoder={self.encoder_name})")
            self._emit_status()
            return True

    def stop(self) -> None:
        with self._lock:
            self._running = False
            self._stop_encoder()
            for c in list(self._clients):
                c.close()
            self._clients.clear()
            for s in (self._tcp_sock, self._udp_sock):
                if s:
                    try:
                        s.close()
                    except Exception:
                        pass
            self._tcp_sock = None
            self._udp_sock = None
            self._measured_fps = 0.0
            self._measured_kbps = 0
            self._log("Host stopped.")
            self._emit_status()

    def set_stream_config(
        self,
        monitor_id: int | None = None,
        fps: int | None = None,
        bitrate_bps: int | None = None,
        max_width: int | None = None,
        max_height: int | None = None,
    ) -> None:
        restart_needed = False
        with self._lock:
            if monitor_id is not None and 0 <= monitor_id < len(self._monitors):
                if monitor_id != self._selected_monitor_id:
                    self._selected_monitor_id = monitor_id
                    restart_needed = True
            if fps is not None and fps != self.fps:
                self.fps = max(15, min(60, int(fps)))
                restart_needed = True
            if bitrate_bps is not None and bitrate_bps != self.bitrate_bps:
                self.bitrate_bps = max(1_000_000, min(30_000_000, int(bitrate_bps)))
                restart_needed = True
            if max_width is not None and max_width != self.max_width:
                self.max_width = max(640, min(2560, int(max_width)))
                restart_needed = True
            if max_height is not None and max_height != self.max_height:
                self.max_height = max(360, min(1600, int(max_height)))
                restart_needed = True

            if restart_needed and self._clients:
                self._restart_encoder()
                self._broadcast_state()
            self._emit_status()

    def _build_discovery_payload(self) -> bytes:
        ips = get_local_ipv4_addresses()
        mon = self.get_active_monitor()
        out_w, out_h = (
            compute_stream_dimensions(mon.width, mon.height, self.max_width, self.max_height)
            if mon
            else (1920, 1080)
        )
        info = {
            "app": APP_NAME,
            "version": PROTOCOL_VERSION,
            "hostName": self.host_name,
            "ip": ips[0],
            "ips": ips,
            "port": self.tcp_port,
            "encoder": self.encoder_name,
            "streamWidth": out_w,
            "streamHeight": out_h,
            "selectedMonitorId": self._selected_monitor_id,
            "hasExtendedDisplay": len(self._monitors) > 1,
            "driverPresent": bool(self._driver_status.get("driverPresent")),
            "monitors": [m.to_wire_dict() for m in self._monitors],
        }
        return json.dumps(info, separators=(",", ":")).encode("utf-8")

    def _udp_discovery_loop(self) -> None:
        sock = self._udp_sock
        if not sock:
            return
        while self._running:
            try:
                data, addr = sock.recvfrom(2048)
                if data.startswith(DISCOVERY_PROBE):
                    self.refresh_monitors(auto_pick_extended=False)
                    sock.sendto(self._build_discovery_payload(), addr)
            except OSError:
                break
            except Exception:
                continue

    def _udp_broadcast_loop(self) -> None:
        sock = self._udp_sock
        if not sock:
            return
        while self._running:
            try:
                payload = self._build_discovery_payload()
                sock.sendto(payload, ("255.255.255.255", self.udp_port))
            except Exception:
                pass
            time.sleep(1.5)

    def _accept_loop(self) -> None:
        tcp = self._tcp_sock
        if not tcp:
            return
        while self._running:
            try:
                conn, addr = tcp.accept()
            except OSError:
                break
            except Exception:
                continue

            client = ClientConnection(conn, addr, self)
            with self._lock:
                self._clients.append(client)
            self._log(f"Phone connected from {addr[0]}")
            client.start()
            client.send_json(self._hello_ack_payload())
            with self._lock:
                self._restart_encoder()
            self._emit_status()

    def on_client_disconnected(self, client: ClientConnection) -> None:
        with self._lock:
            if client in self._clients:
                self._clients.remove(client)
                self._log(f"Phone disconnected: {client.device_name} ({client.ip})")
            if not self._clients:
                self._stop_encoder()
                self._measured_fps = 0.0
                self._measured_kbps = 0
        self._emit_status()

    def _hello_ack_payload(self) -> dict[str, Any]:
        mon = self.get_active_monitor()
        out_w, out_h = (
            compute_stream_dimensions(mon.width, mon.height, self.max_width, self.max_height)
            if mon
            else (1920, 1080)
        )
        return {
            "type": "hello_ack",
            "app": APP_NAME,
            "version": PROTOCOL_VERSION,
            "hostName": self.host_name,
            "encoder": self.encoder_name,
            "fps": self.fps,
            "bitrate": self.bitrate_bps,
            "streamWidth": out_w,
            "streamHeight": out_h,
            "selectedMonitorId": self._selected_monitor_id,
            "hasExtendedDisplay": len(self._monitors) > 1,
            "driverPresent": bool(self._driver_status.get("driverPresent")),
            "monitors": [m.to_wire_dict() for m in self._monitors],
        }

    def _broadcast_state(self) -> None:
        ack = self._hello_ack_payload()
        for c in list(self._clients):
            c.send_json(ack)

    def _stop_encoder(self) -> None:
        if self._encoder_session:
            self._encoder_session.stop()
            self._encoder_session = None
        self.current_codec_config = b""

    def _restart_encoder(self) -> None:
        self._stop_encoder()
        if not self._running or not self._clients or not self.ffmpeg_bin:
            return
        self.refresh_monitors(auto_pick_extended=False)
        mon = self.get_active_monitor()
        if not mon:
            self._last_error = "No active display monitor found."
            return
        out_w, out_h = compute_stream_dimensions(mon.width, mon.height, self.max_width, self.max_height)
        for c in self._clients:
            c.reset_keyframe_wait()

        session = ScreenEncoderSession(
            ffmpeg_bin=self.ffmpeg_bin,
            monitor=mon,
            encoder=self.encoder_name,
            fps=self.fps,
            bitrate_bps=self.bitrate_bps,
            out_width=out_w,
            out_height=out_h,
            on_config=self._on_codec_config,
            on_frame=self._on_encoded_frame,
            on_error=self._on_encoder_error,
        )
        self._encoder_session = session
        session.start()
        self._log(
            f"Streaming Display {mon.id + 1} ({mon.width}x{mon.height}) -> {out_w}x{out_h}@{self.fps}fps [{self.encoder_name}]"
        )

    def _on_codec_config(self, cfg: bytes) -> None:
        self.current_codec_config = cfg
        for c in list(self._clients):
            c.queue_config(cfg)

    def _on_encoded_frame(self, frame: EncodedFrame) -> None:
        for c in list(self._clients):
            c.queue_frame(frame)

    def _on_encoder_error(self, err: str) -> None:
        self._last_error = err
        self._log(err)
        self._emit_status()

    def record_tx_frame(self, num_bytes: int) -> None:
        self._tx_frames += 1
        self._tx_bytes += num_bytes

    def _metrics_loop(self) -> None:
        while self._running:
            time.sleep(1.0)
            now = time.monotonic()
            dt = max(0.1, now - self._last_metric_t)
            frames = self._tx_frames
            nbytes = self._tx_bytes
            self._tx_frames = 0
            self._tx_bytes = 0
            self._last_metric_t = now
            self._measured_fps = round(frames / dt, 1)
            self._measured_kbps = int((nbytes * 8) / dt / 1000)
            self._emit_status()

    def handle_client_message(self, client: ClientConnection, msg: dict[str, Any]) -> None:
        mtype = msg.get("type", "")
        if mtype == "hello":
            client.device_name = str(msg.get("device") or client.ip)
            req_mon = msg.get("monitorId")
            req_fps = msg.get("fps")
            req_br = msg.get("bitrate")
            req_w = msg.get("maxWidth")
            req_h = msg.get("maxHeight")
            self.set_stream_config(
                monitor_id=int(req_mon) if req_mon is not None else None,
                fps=int(req_fps) if req_fps is not None else None,
                bitrate_bps=int(req_br) if req_br is not None else None,
                max_width=int(req_w) if req_w is not None else None,
                max_height=int(req_h) if req_h is not None else None,
            )
            client.send_json(self._hello_ack_payload())
            self._emit_status()

        elif mtype == "config":
            self.set_stream_config(
                monitor_id=msg.get("monitorId"),
                fps=msg.get("fps"),
                bitrate_bps=msg.get("bitrate"),
                max_width=msg.get("maxWidth"),
                max_height=msg.get("maxHeight"),
            )

        elif mtype == "ping":
            client.send_json({"type": "pong", "ts": msg.get("ts", 0)})

        elif mtype == "refresh_monitors":
            self.refresh_monitors(auto_pick_extended=False)
            client.send_json(self._hello_ack_payload())
            self._emit_status()

        elif mtype == "extend_windows":
            switch_windows_extend_mode()
            time.sleep(1.2)
            self.refresh_monitors(auto_pick_extended=True)
            with self._lock:
                self._restart_encoder()
                self._broadcast_state()
            self._emit_status()

        elif mtype == "set_monitor_res":
            mon = self.get_active_monitor()
            if mon:
                w = int(msg.get("width", 1920))
                h = int(msg.get("height", 1080))
                ok, info = set_monitor_resolution(mon.device_name, w, h, 60)
                self._log(info)
                if ok:
                    self.refresh_monitors(auto_pick_extended=False)
                    with self._lock:
                        self._restart_encoder()
                        self._broadcast_state()
                client.send_json({"type": "notice", "ok": ok, "message": info})

        elif mtype == "mouse_abs" and client.touch_enabled:
            mon = self.get_active_monitor()
            if mon:
                self.injector.mouse_abs(
                    mon,
                    float(msg.get("nx", 0.5)),
                    float(msg.get("ny", 0.5)),
                    str(msg.get("action", "move")),
                )

        elif mtype == "mouse_rel" and client.touch_enabled:
            self.injector.mouse_rel(
                int(round(float(msg.get("dx", 0)))),
                int(round(float(msg.get("dy", 0)))),
                str(msg.get("action", "move")),
            )

        elif mtype == "scroll" and client.touch_enabled:
            mon = self.get_active_monitor()
            nx = msg.get("nx")
            ny = msg.get("ny")
            self.injector.scroll(
                dy=int(round(float(msg.get("dy", 0)))),
                dx=int(round(float(msg.get("dx", 0)))),
                monitor=mon if (mon and nx is not None and ny is not None) else None,
                nx=float(nx) if nx is not None else None,
                ny=float(ny) if ny is not None else None,
            )

        elif mtype == "key" and client.touch_enabled:
            text = str(msg.get("text", ""))
            if text:
                self.injector.send_text(text)

        elif mtype == "vkey" and client.touch_enabled:
            vk = int(msg.get("vk", 0))
            down = msg.get("down")
            if vk > 0:
                self.injector.send_vkey(vk, down=down)

        elif mtype == "combo" and client.touch_enabled:
            vks = [int(x) for x in msg.get("vks", []) if int(x) > 0]
            if vks:
                self.injector.send_combo(vks)
