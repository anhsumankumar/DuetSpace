"""Unit and pipeline tests for ChaloDisplay Windows host."""

from __future__ import annotations

import io
import json
import subprocess
import sys
import unittest
from pathlib import Path

HOST_DIR = Path(__file__).resolve().parents[1]
if str(HOST_DIR) not in sys.path:
    sys.path.insert(0, str(HOST_DIR))

from encoder import (
    ANNEXB_START,
    compute_stream_dimensions,
    find_ffmpeg,
    iter_flv_frames,
)
from protocol import (
    CLIENT_LEN_STRUCT,
    MSG_JSON,
    SERVER_HEADER_STRUCT,
    normalize_virtualdesk_coords,
    pack_client_json,
    pack_server_json,
)
from win32_native import detect_virtual_driver_status, list_monitors


class ProtocolAndMathTests(unittest.TestCase):
    def test_virtualdesk_primary_and_extended_bounds(self) -> None:
        # Virtual desktop spans [-1920, 0] (extended left) + [0, 0] (primary 1920x1080) -> total width 3840
        x0, y0 = normalize_virtualdesk_coords(0.0, 0.0, -1920, 0, 1920, 1080, -1920, 0, 3840, 1080)
        self.assertLess(x0, 50)
        self.assertLess(y0, 100)

        # Center of right-extended monitor [1920, 0, 1920, 1080] in [0, 0, 3840, 1080]
        cx, cy = normalize_virtualdesk_coords(0.5, 0.5, 1920, 0, 1920, 1080, 0, 0, 3840, 1080)
        # Expect around 75% of 65535 (~49151) and 50% of 65535 (~32768)
        self.assertTrue(48900 <= cx <= 49400, f"unexpected cx={cx}")
        self.assertTrue(32500 <= cy <= 33000, f"unexpected cy={cy}")

        # Clamping outside 0..1
        mx, my = normalize_virtualdesk_coords(1.5, -0.4, 0, 0, 1920, 1080, 0, 0, 1920, 1080)
        self.assertEqual(mx, 65535)
        self.assertEqual(my, 0)

    def test_packet_framing_roundtrip(self) -> None:
        srv_pkt = pack_server_json({"type": "pong", "ts": 12345}, timestamp_us=999)
        mtype, length, ts_us = SERVER_HEADER_STRUCT.unpack(srv_pkt[:13])
        self.assertEqual(mtype, MSG_JSON)
        self.assertEqual(ts_us, 999)
        self.assertEqual(json.loads(srv_pkt[13 : 13 + length].decode("utf-8")), {"type": "pong", "ts": 12345})

        cli_pkt = pack_client_json({"type": "ping", "ts": 77})
        clen = CLIENT_LEN_STRUCT.unpack(cli_pkt[:4])[0]
        self.assertEqual(json.loads(cli_pkt[4 : 4 + clen].decode("utf-8")), {"type": "ping", "ts": 77})

    def test_stream_dimension_scaling(self) -> None:
        self.assertEqual(compute_stream_dimensions(1920, 1080, 1920, 1080), (1920, 1080))
        w, h = compute_stream_dimensions(2560, 1600, 1920, 1080)
        self.assertEqual((w % 2, h % 2), (0, 0))
        self.assertLessEqual(w, 1920)
        self.assertLessEqual(h, 1080)


class Win32AndEncoderTests(unittest.TestCase):
    def test_monitor_enumeration_and_driver_status(self) -> None:
        mons = list_monitors()
        self.assertGreaterEqual(len(mons), 1)
        self.assertGreater(mons[0].width, 0)
        self.assertGreater(mons[0].height, 0)
        status = detect_virtual_driver_status()
        self.assertIn("hasExtendedMonitor", status)
        self.assertEqual(status["activeMonitorCount"], len(mons))

    def test_ffmpeg_flv_to_annexb_demuxer(self) -> None:
        ffmpeg_bin = find_ffmpeg()
        self.assertIsNotNone(ffmpeg_bin, "ffmpeg must be available on PATH")
        cmd = [
            ffmpeg_bin,
            "-hide_banner",
            "-loglevel",
            "error",
            "-f",
            "lavfi",
            "-i",
            "testsrc=size=640x360:rate=30",
            "-frames:v",
            "6",
            "-c:v",
            "libx264",
            "-pix_fmt",
            "yuv420p",
            "-preset",
            "ultrafast",
            "-tune",
            "zerolatency",
            "-bf",
            "0",
            "-g",
            "30",
            "-flush_packets",
            "1",
            "-f",
            "flv",
            "pipe:1",
        ]
        res = subprocess.run(cmd, capture_output=True, check=True)
        events = list(iter_flv_frames(io.BytesIO(res.stdout)))
        configs = [p for kind, p, _ in events if kind == "config"]
        frames = [p for kind, p, _ in events if kind == "frame"]

        self.assertGreaterEqual(len(configs), 1)
        self.assertTrue(configs[0].startswith(ANNEXB_START))
        self.assertEqual(len(frames), 6)
        self.assertTrue(frames[0].is_keyframe)
        for fr in frames:
            self.assertTrue(fr.data.startswith(ANNEXB_START))


if __name__ == "__main__":
    unittest.main()
