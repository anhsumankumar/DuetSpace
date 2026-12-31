"""FFmpeg low-latency H.264 capture + zero-lookahead FLV-to-Annex-B frame demuxer."""

from __future__ import annotations

import shutil
import subprocess
import threading
import time
from dataclasses import dataclass
from typing import BinaryIO, Callable

from win32_native import MonitorInfo

ANNEXB_START = b"\x00\x00\x00\x01"


@dataclass
class EncodedFrame:
    data: bytes
    is_keyframe: bool
    timestamp_us: int


def find_ffmpeg() -> str | None:
    return shutil.which("ffmpeg")


def _test_encoder(ffmpeg_bin: str, enc: str, extra_args: list[str]) -> bool:
    cmd = [
        ffmpeg_bin,
        "-hide_banner",
        "-loglevel",
        "error",
        "-f",
        "lavfi",
        "-i",
        "testsrc=size=320x240:rate=30",
        "-frames:v",
        "2",
        "-c:v",
        enc,
        *extra_args,
        "-f",
        "null",
        "-",
    ]
    try:
        res = subprocess.run(cmd, capture_output=True, timeout=6)
        return res.returncode == 0
    except Exception:
        return False


def detect_best_h264_encoder(ffmpeg_bin: str) -> str:
    """Probe hardware H.264 encoders in preference order and fall back to libx264."""
    candidates: list[tuple[str, list[str]]] = [
        ("h264_nvenc", ["-pix_fmt", "yuv420p", "-profile:v", "main", "-preset", "p1", "-tune", "ull"]),
        ("h264_qsv", ["-pix_fmt", "nv12", "-preset", "veryfast"]),
        ("h264_amf", ["-pix_fmt", "yuv420p", "-usage", "ultralowlatency"]),
        ("h264_mf", ["-pix_fmt", "nv12"]),
        ("libx264", ["-pix_fmt", "yuv420p", "-preset", "ultrafast", "-tune", "zerolatency"]),
    ]
    for enc, args in candidates:
        if _test_encoder(ffmpeg_bin, enc, args):
            return enc
    return "libx264"


def parse_avc_decoder_config(payload: bytes) -> bytes:
    """Convert AVCDecoderConfigurationRecord (FLV avcType==0) into Annex-B SPS+PPS bytes."""
    if len(payload) < 7:
        return b""
    # payload[0..4] is FLV VideoTagHeader (codec/avcType/cts); payload[5:] is AVCDecoderConfigurationRecord
    rec = payload[5:]
    if len(rec) < 7:
        return b""
    pos = 5
    num_sps = rec[pos] & 0x1F
    pos += 1
    out = bytearray()
    for _ in range(num_sps):
        if pos + 2 > len(rec):
            break
        sps_len = int.from_bytes(rec[pos : pos + 2], "big")
        pos += 2
        if pos + sps_len > len(rec):
            break
        out.extend(ANNEXB_START)
        out.extend(rec[pos : pos + sps_len])
        pos += sps_len

    if pos < len(rec):
        num_pps = rec[pos]
        pos += 1
        for _ in range(num_pps):
            if pos + 2 > len(rec):
                break
            pps_len = int.from_bytes(rec[pos : pos + 2], "big")
            pos += 2
            if pos + pps_len > len(rec):
                break
            out.extend(ANNEXB_START)
            out.extend(rec[pos : pos + pps_len])
            pos += pps_len
    return bytes(out)


def avcc_payload_to_annexb(payload: bytes) -> bytes:
    """Convert FLV video tag payload (avcType==1, length-prefixed NALs) into Annex-B."""
    if len(payload) <= 5:
        return b""
    pos = 5
    n = len(payload)
    out = bytearray()
    while pos + 4 <= n:
        nal_len = int.from_bytes(payload[pos : pos + 4], "big")
        pos += 4
        if nal_len <= 0 or pos + nal_len > n:
            break
        out.extend(ANNEXB_START)
        out.extend(payload[pos : pos + nal_len])
        pos += nal_len
    return bytes(out)


def read_exact(stream: BinaryIO, n: int) -> bytes | None:
    """Read exactly n bytes from stream, returning None on EOF."""
    buf = bytearray()
    while len(buf) < n:
        chunk = stream.read(n - len(buf))
        if not chunk:
            return None
        buf.extend(chunk)
    return bytes(buf)


def iter_flv_frames(stream: BinaryIO):
    """Yield ('config', bytes, ts_us) and ('frame', EncodedFrame) from an FLV stream."""
    header = read_exact(stream, 13)
    if not header or not header.startswith(b"FLV"):
        return

    while True:
        tag_hdr = read_exact(stream, 11)
        if not tag_hdr:
            return
        tag_type = tag_hdr[0]
        data_size = int.from_bytes(tag_hdr[1:4], "big")
        ts_ms = int.from_bytes(tag_hdr[4:7], "big") | (tag_hdr[7] << 24)

        payload = read_exact(stream, data_size) if data_size > 0 else b""
        if payload is None:
            return
        prev_size = read_exact(stream, 4)
        if prev_size is None:
            return

        if tag_type != 9 or len(payload) < 5:
            continue

        frame_type = (payload[0] >> 4) & 0x0F
        codec_id = payload[0] & 0x0F
        avc_type = payload[1]
        if codec_id != 7:
            continue

        ts_us = ts_ms * 1000
        if avc_type == 0:
            cfg = parse_avc_decoder_config(payload)
            if cfg:
                yield ("config", cfg, ts_us)
        elif avc_type == 1:
            annexb = avcc_payload_to_annexb(payload)
            if annexb:
                yield (
                    "frame",
                    EncodedFrame(
                        data=annexb,
                        is_keyframe=(frame_type == 1),
                        timestamp_us=ts_us,
                    ),
                    ts_us,
                )


def _even(v: int) -> int:
    return max(2, v - (v % 2))


def compute_stream_dimensions(
    mon_w: int, mon_h: int, max_width: int = 1920, max_height: int = 1080
) -> tuple[int, int]:
    """Scale monitor dimensions proportionally to fit max bounds with even dimensions."""
    if mon_w <= max_width and mon_h <= max_height:
        return _even(mon_w), _even(mon_h)
    scale = min(max_width / max(1, mon_w), max_height / max(1, mon_h))
    return _even(int(round(mon_w * scale))), _even(int(round(mon_h * scale)))


def build_ffmpeg_command(
    ffmpeg_bin: str,
    monitor: MonitorInfo,
    encoder: str,
    fps: int = 60,
    bitrate_bps: int = 8_000_000,
    out_width: int | None = None,
    out_height: int | None = None,
    use_ddagrab: bool = False,
) -> list[str]:
    """Build low-latency FFmpeg command capturing a specific monitor into FLV stdout."""
    target_w, target_h = (
        (_even(out_width), _even(out_height))
        if (out_width and out_height)
        else compute_stream_dimensions(monitor.width, monitor.height)
    )
    bitrate_k = f"{max(1000, bitrate_bps // 1000)}k"
    buf_k = f"{max(500, (bitrate_bps // 1000) // 2)}k"
    gop = str(max(30, fps))

    cmd = [ffmpeg_bin, "-hide_banner", "-loglevel", "warning"]

    if use_ddagrab:
        cmd.extend([
            "-f", "lavfi",
            "-i", f"ddagrab=output_idx={monitor.id}:framerate={fps}:draw_mouse=1",
            "-vf", f"hwdownload,format=bgra,scale={target_w}:{target_h}:flags=bilinear,format=yuv420p",
        ])
    else:
        cmd.extend([
            "-f", "gdigrab",
            "-framerate", str(fps),
            "-draw_mouse", "1",
            "-offset_x", str(monitor.x),
            "-offset_y", str(monitor.y),
            "-video_size", f"{_even(monitor.width)}x{_even(monitor.height)}",
            "-i", "desktop",
        ])
        if target_w != _even(monitor.width) or target_h != _even(monitor.height):
            cmd.extend(["-vf", f"scale={target_w}:{target_h}:flags=bilinear,format=yuv420p"])
        else:
            cmd.extend(["-vf", "format=yuv420p"])

    cmd.extend(["-c:v", encoder, "-g", gop, "-bf", "0"])

    if encoder == "h264_nvenc":
        cmd.extend([
            "-pix_fmt", "yuv420p",
            "-profile:v", "main",
            "-preset", "p1",
            "-tune", "ull",
            "-rc", "cbr",
            "-b:v", bitrate_k,
            "-maxrate", bitrate_k,
            "-bufsize", buf_k,
            "-zerolatency", "1",
            "-forced-idr", "1",
        ])
    elif encoder == "h264_qsv":
        cmd.extend([
            "-preset", "veryfast",
            "-b:v", bitrate_k,
            "-maxrate", bitrate_k,
            "-bufsize", buf_k,
            "-low_power", "1",
        ])
    elif encoder == "h264_amf":
        cmd.extend([
            "-usage", "ultralowlatency",
            "-rc", "cbr",
            "-b:v", bitrate_k,
        ])
    elif encoder == "h264_mf":
        cmd.extend([
            "-rate_control", "cbr",
            "-b:v", bitrate_k,
            "-scenario", "display_remoting",
        ])
    else:
        # libx264 fallback
        cmd.extend([
            "-pix_fmt", "yuv420p",
            "-profile:v", "baseline",
            "-preset", "ultrafast",
            "-tune", "zerolatency",
            "-b:v", bitrate_k,
            "-maxrate", bitrate_k,
            "-bufsize", buf_k,
            "-x264-params", "sliced-threads=0:scenecut=0",
        ])

    cmd.extend(["-an", "-flush_packets", "1", "-f", "flv", "pipe:1"])
    return cmd


class ScreenEncoderSession:
    """Manages an active FFmpeg capture + encoding subprocess and emits frames."""

    def __init__(
        self,
        ffmpeg_bin: str,
        monitor: MonitorInfo,
        encoder: str,
        fps: int,
        bitrate_bps: int,
        out_width: int | None,
        out_height: int | None,
        on_config: Callable[[bytes], None],
        on_frame: Callable[[EncodedFrame], None],
        on_error: Callable[[str], None],
    ) -> None:
        self.ffmpeg_bin = ffmpeg_bin
        self.monitor = monitor
        self.encoder = encoder
        self.fps = fps
        self.bitrate_bps = bitrate_bps
        self.out_width = out_width
        self.out_height = out_height
        self.on_config = on_config
        self.on_frame = on_frame
        self.on_error = on_error

        self._stop_event = threading.Event()
        self._proc: subprocess.Popen[bytes] | None = None
        self._thread: threading.Thread | None = None
        self.codec_config: bytes = b""
        self.last_capture_mode: str = "gdigrab"

    def start(self) -> None:
        self._stop_event.clear()
        self._thread = threading.Thread(target=self._run, name="FFmpegEncoder", daemon=True)
        self._thread.start()

    def stop(self) -> None:
        self._stop_event.set()
        proc = self._proc
        if proc and proc.poll() is None:
            try:
                proc.terminate()
                proc.wait(timeout=1.5)
            except Exception:
                try:
                    proc.kill()
                except Exception:
                    pass
        self._proc = None

    def _run(self) -> None:
        # Try gdigrab directly if multi-monitor/virtual or try ddagrab only when idx==0?
        # Wait: ddagrab output_idx does NOT always align with EnumDisplayMonitors order on Optimus laptops.
        # gdigrab uses exact virtual desktop (offset_x, offset_y, width, height), so it ALWAYS matches!
        modes = [False]
        for use_dda in modes:
            if self._stop_event.is_set():
                return
            self.last_capture_mode = "ddagrab" if use_dda else "gdigrab"
            cmd = build_ffmpeg_command(
                ffmpeg_bin=self.ffmpeg_bin,
                monitor=self.monitor,
                encoder=self.encoder,
                fps=self.fps,
                bitrate_bps=self.bitrate_bps,
                out_width=self.out_width,
                out_height=self.out_height,
                use_ddagrab=use_dda,
            )
            try:
                creationflags = getattr(subprocess, "CREATE_NO_WINDOW", 0)
                self._proc = subprocess.Popen(
                    cmd,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                    bufsize=0,
                    creationflags=creationflags,
                )
            except Exception as exc:
                self.on_error(f"Failed to start FFmpeg: {exc}")
                return

            assert self._proc.stdout is not None
            got_frame = False
            for kind, payload, _ts in iter_flv_frames(self._proc.stdout):
                if self._stop_event.is_set():
                    break
                if kind == "config":
                    assert isinstance(payload, bytes)
                    self.codec_config = payload
                    self.on_config(payload)
                elif kind == "frame":
                    got_frame = True
                    assert isinstance(payload, EncodedFrame)
                    self.on_frame(payload)

            stderr_text = ""
            if self._proc and self._proc.stderr:
                try:
                    stderr_text = self._proc.stderr.read().decode("utf-8", errors="ignore").strip()
                except Exception:
                    pass

            if not self._stop_event.is_set() and not got_frame:
                self.on_error(f"Capture exited ({self.last_capture_mode}): {stderr_text[-300:]}")
            if self._stop_event.is_set() or got_frame:
                return
            time.sleep(0.1)
