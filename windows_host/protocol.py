"""Shared wire protocol constants and helpers for ChaloDisplay."""

from __future__ import annotations

import json
import struct
from typing import Any

APP_NAME = "ChaloDisplay"
PROTOCOL_VERSION = 1

DISCOVERY_UDP_PORT = 47890
STREAM_TCP_PORT = 47891
DISCOVERY_PROBE = b"CHALO_DISCOVER_V1"

# Server -> Client binary frame types
MSG_JSON = 1
MSG_VIDEO_FRAME = 2
MSG_CODEC_CONFIG = 3

# 1B type + 4B uint32 length + 8B int64 timestamp_us
SERVER_HEADER_STRUCT = struct.Struct(">BIq")
CLIENT_LEN_STRUCT = struct.Struct(">I")


def pack_server_packet(msg_type: int, payload: bytes, timestamp_us: int = 0) -> bytes:
    """Pack a framed server->client message with 13-byte header."""
    return SERVER_HEADER_STRUCT.pack(msg_type, len(payload), timestamp_us) + payload


def pack_server_json(obj: dict[str, Any], timestamp_us: int = 0) -> bytes:
    """Serialize dict as UTF-8 JSON framed with MSG_JSON."""
    raw = json.dumps(obj, separators=(",", ":")).encode("utf-8")
    return pack_server_packet(MSG_JSON, raw, timestamp_us)


def pack_client_json(obj: dict[str, Any]) -> bytes:
    """Pack a client->server JSON frame with 4-byte length prefix."""
    raw = json.dumps(obj, separators=(",", ":")).encode("utf-8")
    return CLIENT_LEN_STRUCT.pack(len(raw)) + raw


def normalize_virtualdesk_coords(
    nx: float,
    ny: float,
    mon_x: int,
    mon_y: int,
    mon_w: int,
    mon_h: int,
    vscreen_x: int,
    vscreen_y: int,
    vscreen_w: int,
    vscreen_h: int,
) -> tuple[int, int]:
    """Map normalized [0..1] monitor coordinates to Win32 VIRTUALDESK [0..65535]."""
    clamped_nx = min(1.0, max(0.0, nx))
    clamped_ny = min(1.0, max(0.0, ny))

    px = mon_x + clamped_nx * max(1, mon_w - 1)
    py = mon_y + clamped_ny * max(1, mon_h - 1)

    vw = max(1, vscreen_w - 1)
    vh = max(1, vscreen_h - 1)

    abs_x = int(round((px - vscreen_x) * 65535.0 / vw))
    abs_y = int(round((py - vscreen_y) * 65535.0 / vh))

    abs_x = min(65535, max(0, abs_x))
    abs_y = min(65535, max(0, abs_y))
    return abs_x, abs_y
