#!/usr/bin/env python3
"""Record and compile real touchscreen gestures from Android `getevent -lt`.

Streams Type-B multitouch events without root (`uid=2000` belongs to `input`),
normalizes raw axis coordinates to `[0.0, 1.0]`, classifies gestures, and
strips blind tap coordinates so `run_real_replay.py --touch-profile` can
reproduce real scroll physics safely alongside deterministic route transitions.
"""

from __future__ import annotations

import argparse
import collections
import json
import math
import os
import re
import selectors
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path
from typing import Any, Iterable

DEFAULT_SCREEN_W = 1440
DEFAULT_SCREEN_H = 3136
DEFAULT_X_MIN = 0
DEFAULT_X_MAX = 23040
DEFAULT_Y_MIN = 0
DEFAULT_Y_MAX = 50176
DEFAULT_DURATION_S = 60.0

# Matches run_real_replay.py banned margins and 640dpi kTouchSlop=72px (~0.023H).
HARD_BAN_Y_TOP_R = 0.16
HARD_BAN_Y_BOT_R = 0.78
TOUCH_SLOP_H_RATIO = 72.0 / 3136.0
FLING_MAX_MS = 320.0
FLING_MIN_STRAIGHTNESS = 0.85
TAP_MAX_MS = 350.0
CATCH_MAX_MS = 150.0
CATCH_AFTER_FLING_MAX_MS = 700.0
DRAG_KEYFRAME_MS = 45.0
DRAG_REVERSAL_PX = 12.0
PINCH_KEYFRAME_MS = 45.0

EV_SYN = 0x0000
EV_KEY = 0x0001
EV_ABS = 0x0003
SYN_REPORT = 0x0000
SYN_DROPPED = 0x0003
BTN_TOUCH = 0x014A
ABS_MT_SLOT = 0x002F
ABS_MT_POSITION_X = 0x0035
ABS_MT_POSITION_Y = 0x0036
ABS_MT_TRACKING_ID = 0x0039
TRACKING_ID_RELEASE = 0xFFFFFFFF

_EVENT_TYPES: dict[str, int] = {
    "EV_SYN": EV_SYN,
    "EV_KEY": EV_KEY,
    "EV_ABS": EV_ABS,
}
_EVENT_CODES: dict[str, int] = {
    "SYN_REPORT": SYN_REPORT,
    "SYN_DROPPED": SYN_DROPPED,
    "BTN_TOUCH": BTN_TOUCH,
    "ABS_MT_SLOT": ABS_MT_SLOT,
    "ABS_MT_POSITION_X": ABS_MT_POSITION_X,
    "ABS_MT_POSITION_Y": ABS_MT_POSITION_Y,
    "ABS_MT_TRACKING_ID": ABS_MT_TRACKING_ID,
}

_LINE_RE = re.compile(
    r"^\[\s*(\d+(?:\.\d+)?)\]\s+(?:/dev/input/\S+:\s+)?(\S+)\s+(\S+)\s+(\S+)\s*$"
)
_DEV_HEADER_RE = re.compile(r"^add device\s+\d+:\s*(/dev/input/\S+)\s*$")
_DEV_NAME_RE = re.compile(r'name:\s*"([^"]*)"')
_ABS_AXIS_RE = re.compile(
    r"(?:(ABS\s*\(0003\))\s*:\s*)?(ABS_MT_POSITION_[XY]|0035|0036)\s*:\s*.*?\bmin\s+(-?\d+),\s*max\s+(-?\d+)"
)
_SCREEN_SIZE_RE = re.compile(r"^(\d+)x(\d+)$")
_PID_MARKER = "__GETEVENT_PID__="


def _resolve_adb_bin(explicit: str | None = None) -> str:
    if explicit:
        return explicit
    found = shutil.which("adb")
    if found:
        return found
    for env_key in ("ANDROID_HOME", "ANDROID_SDK_ROOT"):
        root = os.environ.get(env_key)
        if root:
            cand = Path(root) / "platform-tools" / "adb"
            if cand.is_file():
                return str(cand)
    return "adb"


def _adb_run(
    adb_bin: str,
    args: list[str],
    *,
    serial: str | None = None,
    timeout: float = 15.0,
) -> subprocess.CompletedProcess[str]:
    cmd = [adb_bin]
    if serial:
        cmd.extend(["-s", serial])
    cmd.extend(args)
    return subprocess.run(
        cmd,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=timeout,
        check=False,
    )


def _percentile(sorted_vals: list[float], pct: float) -> float:
    if not sorted_vals:
        return 0.0
    if len(sorted_vals) == 1:
        return float(sorted_vals[0])
    k = (len(sorted_vals) - 1) * (pct / 100.0)
    f = math.floor(k)
    c = math.ceil(k)
    if f == c:
        return float(sorted_vals[int(k)])
    return float(sorted_vals[f] * (c - k) + sorted_vals[c] * (k - f))


def _parse_screen_size(raw: str) -> tuple[int, int]:
    m = _SCREEN_SIZE_RE.match(raw.strip())
    if not m:
        raise ValueError(f"--screen-size must be WxH, got {raw!r}")
    w, h = int(m.group(1)), int(m.group(2))
    if w <= 0 or h <= 0:
        raise ValueError(f"--screen-size dimensions must be positive, got {raw!r}")
    return w, h


def _parse_event_type(tok: str) -> int | None:
    upper = tok.upper()
    if upper in _EVENT_TYPES:
        return _EVENT_TYPES[upper]
    try:
        return int(tok, 16)
    except ValueError:
        return None


def _parse_event_code(tok: str) -> int | None:
    upper = tok.upper()
    if upper in _EVENT_CODES:
        return _EVENT_CODES[upper]
    try:
        return int(tok, 16)
    except ValueError:
        return None


def _parse_event_value(tok: str) -> int | None:
    upper = tok.upper()
    if upper == "DOWN":
        return 1
    if upper == "UP":
        return 0
    if upper.startswith("0X"):
        try:
            return int(tok, 16)
        except ValueError:
            return None
    if tok.startswith("-"):
        try:
            val = int(tok, 10)
            return val & TRACKING_ID_RELEASE if val < 0 else val
        except ValueError:
            return None
    # Standard `getevent -lt` emits 8-char `%08x` hex values; synthetic inputs may use decimal.
    if (
        len(tok) == 8
        or any(ch in "abcdefABCDEF" for ch in tok)
        or (len(tok) >= 2 and tok.startswith("0"))
    ):
        try:
            return int(tok, 16)
        except ValueError:
            return None
    try:
        return int(tok, 10)
    except ValueError:
        return None


def parse_getevent_devices(text: str) -> list[dict[str, Any]]:
    """Parse `getevent -p` / `getevent -pl` output into input device descriptors."""
    devices: list[dict[str, Any]] = []
    cur: dict[str, Any] | None = None
    in_abs = False
    in_props = False

    def _flush() -> None:
        if cur is not None:
            devices.append(cur)

    for raw_line in text.splitlines():
        m_dev = _DEV_HEADER_RE.match(raw_line.strip())
        if m_dev:
            _flush()
            cur = {
                "path": m_dev.group(1),
                "name": "",
                "direct": False,
                "xMin": None,
                "xMax": None,
                "yMin": None,
                "yMax": None,
            }
            in_abs = False
            in_props = False
            continue
        if cur is None:
            continue
        stripped = raw_line.strip()
        m_name = _DEV_NAME_RE.match(stripped)
        if m_name:
            cur["name"] = m_name.group(1)
            continue
        if stripped.startswith("input props:"):
            in_props = True
            in_abs = False
            continue
        if re.match(r"^[A-Z]+\s*\([0-9a-fA-F]+\):", stripped):
            in_abs = stripped.startswith("ABS")
            in_props = False
        if in_props and ("INPUT_PROP_DIRECT" in stripped or stripped == "0001"):
            cur["direct"] = True
            continue
        if in_abs:
            m_axis = _ABS_AXIS_RE.search(stripped)
            if m_axis:
                code = m_axis.group(2)
                lo, hi = int(m_axis.group(3)), int(m_axis.group(4))
                if code in ("ABS_MT_POSITION_X", "0035"):
                    cur["xMin"], cur["xMax"] = lo, hi
                elif code in ("ABS_MT_POSITION_Y", "0036"):
                    cur["yMin"], cur["yMax"] = lo, hi
    _flush()
    return devices


def detect_touch_device(
    adb_bin: str,
    *,
    serial: str | None = None,
    explicit_device: str | None = None,
) -> dict[str, Any]:
    res = _adb_run(adb_bin, ["shell", "getevent", "-p"], serial=serial, timeout=15.0)
    if res.returncode != 0:
        raise RuntimeError(f"getevent -p failed: {res.stderr.strip() or res.stdout.strip()}")
    devices = parse_getevent_devices(res.stdout)
    if explicit_device:
        for dev in devices:
            if dev["path"] == explicit_device:
                if dev["xMax"] is None or dev["yMax"] is None:
                    raise RuntimeError(
                        f"Device {explicit_device} is missing ABS_MT_POSITION_X/Y bounds"
                    )
                return dev
        raise RuntimeError(f"Touch device {explicit_device} not found in `getevent -p` output")
    candidates = [
        d for d in devices if d["direct"] and d["xMax"] is not None and d["yMax"] is not None
    ]
    if not candidates:
        raise RuntimeError(
            "No direct touchscreen with ABS_MT_POSITION_X/Y found in `getevent -p`; pass --device"
        )
    return candidates[0]


def query_screen_size(adb_bin: str, *, serial: str | None = None) -> tuple[int, int]:
    res = _adb_run(adb_bin, ["shell", "wm", "size"], serial=serial, timeout=10.0)
    if res.returncode != 0:
        raise RuntimeError(f"wm size failed: {res.stderr.strip() or res.stdout.strip()}")
    m = re.search(r"Override size:\s*(\d+)x(\d+)", res.stdout) or re.search(
        r"Physical size:\s*(\d+)x(\d+)", res.stdout
    )
    if not m:
        raise RuntimeError(f"Could not parse screen size from `wm size`: {res.stdout.strip()!r}")
    return int(m.group(1)), int(m.group(2))


def _normalize_coord(raw: int, lo: int, hi: int) -> float:
    span = max(1, hi - lo)
    val = (raw - lo) / float(span)
    return max(0.0, min(1.0, val))


def _region_hint(norm_y: float) -> str:
    if norm_y < HARD_BAN_Y_TOP_R:
        return "top_bar"
    if norm_y > HARD_BAN_Y_BOT_R:
        return "bottom_dock"
    return "content"


def _dist_px(p0: tuple[float, float, float], p1: tuple[float, float, float], width: int, height: int) -> float:
    return math.hypot((p1[1] - p0[1]) * width, (p1[2] - p0[2]) * height)


def _decimate_keyframes(
    points: list[tuple[float, float, float]],
    *,
    width: int,
    height: int,
    min_dt_ms: float = DRAG_KEYFRAME_MS,
    reversal_px: float = DRAG_REVERSAL_PX,
) -> list[list[float]]:
    """Decimate `(t_ms, nx, ny)` samples while keeping endpoints and direction reversals."""
    if not points:
        return []
    t0 = points[0][0]
    if len(points) == 1:
        return [[0, round(points[0][1], 5), round(points[0][2], 5)]]

    kept_idx: list[int] = [0]
    dir_x = 0
    dir_y = 0
    ext_x_val = points[0][1] * width
    ext_y_val = points[0][2] * height
    ext_x_idx = 0
    ext_y_idx = 0

    for i in range(1, len(points) - 1):
        t_ms, nx, ny = points[i]
        px, py = nx * width, ny * height
        keep = False

        # Detect X reversals past jitter threshold.
        dx_ext = px - ext_x_val
        if dir_x == 0:
            if abs(dx_ext) >= reversal_px:
                dir_x = 1 if dx_ext > 0 else -1
                ext_x_val, ext_x_idx = px, i
        elif (dir_x > 0 and px >= ext_x_val) or (dir_x < 0 and px <= ext_x_val):
            ext_x_val, ext_x_idx = px, i
        elif abs(dx_ext) >= reversal_px:
            if ext_x_idx != kept_idx[-1]:
                kept_idx.append(ext_x_idx)
            dir_x = -dir_x
            ext_x_val, ext_x_idx = px, i

        # Detect Y reversals past jitter threshold.
        dy_ext = py - ext_y_val
        if dir_y == 0:
            if abs(dy_ext) >= reversal_px:
                dir_y = 1 if dy_ext > 0 else -1
                ext_y_val, ext_y_idx = py, i
        elif (dir_y > 0 and py >= ext_y_val) or (dir_y < 0 and py <= ext_y_val):
            ext_y_val, ext_y_idx = py, i
        elif abs(dy_ext) >= reversal_px:
            if ext_y_idx != kept_idx[-1]:
                kept_idx.append(ext_y_idx)
            dir_y = -dir_y
            ext_y_val, ext_y_idx = py, i

        if t_ms - points[kept_idx[-1]][0] >= min_dt_ms:
            keep = True
        if keep and i != kept_idx[-1]:
            kept_idx.append(i)

    last_idx = len(points) - 1
    if kept_idx[-1] != last_idx:
        kept_idx.append(last_idx)

    # Deduplicate and preserve chronological order if reversal indices were appended later.
    ordered = sorted(set(kept_idx))
    return [
        [int(round(points[idx][0] - t0)), round(points[idx][1], 5), round(points[idx][2], 5)]
        for idx in ordered
    ]


def _classify_direction(dx_px: float, dy_px: float) -> str:
    if abs(dy_px) >= abs(dx_px):
        # Finger moving up (dy < 0) scrolls viewport content downward.
        return "scroll_down" if dy_px < 0 else "scroll_up"
    return "horiz_left" if dx_px < 0 else "horiz_right"


def classify_gesture_group(
    segments: list[dict[str, Any]],
    *,
    width: int,
    height: int,
    prev_kind: str | None,
    prev_end_ms: float | None,
) -> dict[str, Any] | None:
    """Classify one simultaneous-slot gesture group into a safe replay record."""
    usable = [s for s in segments if s["points"]]
    if not usable:
        return None
    t_start = min(s["points"][0][0] for s in usable)
    t_end = max(s["points"][-1][0] for s in usable)
    duration_ms = max(0, int(round(t_end - t_start)))
    pause_before_ms = 0 if prev_end_ms is None else max(0, int(round(t_start - prev_end_ms)))
    slop_px = TOUCH_SLOP_H_RATIO * height

    if len(usable) >= 2:
        slot_entries = []
        for seg in sorted(usable, key=lambda s: (s["slot"], s["points"][0][0])):
            slot_entries.append(
                {
                    "slot": int(seg["slot"]),
                    "tOffsetMs": int(round(seg["points"][0][0] - t_start)),
                    "points": _decimate_keyframes(
                        seg["points"], width=width, height=height, min_dt_ms=PINCH_KEYFRAME_MS
                    ),
                }
            )
        return {
            "kind": "pinch",
            "t_start_ms": round(t_start, 2),
            "t_end_ms": round(t_end, 2),
            "duration_ms": duration_ms,
            "pause_before_ms": pause_before_ms,
            "slots": slot_entries,
        }

    pts: list[tuple[float, float, float]] = usable[0]["points"]
    p_start = pts[0]
    p_end = pts[-1]
    dx_px = (p_end[1] - p_start[1]) * width
    dy_px = (p_end[2] - p_start[2]) * height
    net_dist_px = math.hypot(dx_px, dy_px)
    max_excursion_px = max(_dist_px(p_start, p, width, height) for p in pts)
    path_len_px = sum(_dist_px(a, b, width, height) for a, b in zip(pts, pts[1:]))
    straightness = (net_dist_px / path_len_px) if path_len_px > 0.0 else 1.0
    disp_px = max(net_dist_px, max_excursion_px)

    if disp_px < slop_px:
        if (
            prev_kind == "fling"
            and pause_before_ms <= CATCH_AFTER_FLING_MAX_MS
            and duration_ms < CATCH_MAX_MS
        ):
            return {
                "kind": "catch",
                "t_start_ms": round(t_start, 2),
                "t_end_ms": round(t_end, 2),
                "duration_ms": duration_ms,
                "pause_before_ms": pause_before_ms,
                "norm_x": round(p_start[1], 5),
                "norm_y": round(p_start[2], 5),
                "distance_px": round(net_dist_px, 1),
            }
        meta: dict[str, Any] = {
            "kind": "tap_stripped",
            "t_start_ms": round(t_start, 2),
            "t_end_ms": round(t_end, 2),
            "pause_before_ms": pause_before_ms,
            "norm_x": round(p_start[1], 5),
            "norm_y": round(p_start[2], 5),
            "region_hint": _region_hint(p_start[2]),
        }
        if duration_ms >= TAP_MAX_MS:
            # Long stationary holds are never replayed (avoids opening CardActionSheet).
            meta["long_hold"] = True
        return meta

    if (
        duration_ms <= FLING_MAX_MS
        and straightness >= FLING_MIN_STRAIGHTNESS
        and net_dist_px >= slop_px
    ):
        velocity = net_dist_px / max(0.001, duration_ms / 1000.0)
        return {
            "kind": "fling",
            "t_start_ms": round(t_start, 2),
            "t_end_ms": round(t_end, 2),
            "duration_ms": duration_ms,
            "pause_before_ms": pause_before_ms,
            "start": [round(p_start[1], 5), round(p_start[2], 5)],
            "end": [round(p_end[1], 5), round(p_end[2], 5)],
            "distance_px": round(net_dist_px, 1),
            "velocity_px_s": round(velocity, 1),
            "straightness": round(straightness, 3),
            "direction": _classify_direction(dx_px, dy_px),
        }

    return {
        "kind": "drag",
        "t_start_ms": round(t_start, 2),
        "t_end_ms": round(t_end, 2),
        "duration_ms": duration_ms,
        "pause_before_ms": pause_before_ms,
        "points": _decimate_keyframes(pts, width=width, height=height),
        "distance_px": round(path_len_px, 1),
        "net_distance_px": round(net_dist_px, 1),
        "straightness": round(straightness, 3),
    }


def parse_getevent_stream(
    lines: Iterable[str],
    *,
    x_min: int = DEFAULT_X_MIN,
    x_max: int = DEFAULT_X_MAX,
    y_min: int = DEFAULT_Y_MIN,
    y_max: int = DEFAULT_Y_MAX,
    width: int = DEFAULT_SCREEN_W,
    height: int = DEFAULT_SCREEN_H,
) -> list[dict[str, Any]]:
    """Parse Linux Type-B multitouch `getevent -lt` lines into classified gestures."""
    current_slot = 0
    slots: dict[int, dict[str, Any]] = {}
    group_segments: list[dict[str, Any]] = []
    gestures: list[dict[str, Any]] = []
    last_group_ts: float | None = None
    last_ts_ms: float | None = None
    prev_kind: str | None = None
    prev_end_ms: float | None = None
    btn_touch_up = False

    def _slot_state(slot_id: int) -> dict[str, Any]:
        st = slots.get(slot_id)
        if st is None:
            st = {
                "tracking_id": None,
                "x": None,
                "y": None,
                "active_seg": None,
                "pending_down": False,
                "pending_up": False,
                "dirty": False,
            }
            slots[slot_id] = st
        return st

    def _append_point(seg: dict[str, Any], ts_ms: float, st: dict[str, Any], *, force: bool = False) -> None:
        if st["x"] is None or st["y"] is None:
            return
        nx = _normalize_coord(st["x"], x_min, x_max)
        ny = _normalize_coord(st["y"], y_min, y_max)
        pts = seg["points"]
        if not pts:
            pts.append((ts_ms, nx, ny))
            return
        _, last_x, last_y = pts[-1]
        if force or abs(nx - last_x) > 1e-6 or abs(ny - last_y) > 1e-6:
            pts.append((ts_ms, nx, ny))

    def _flush_group() -> None:
        nonlocal group_segments, last_group_ts, prev_kind, prev_end_ms
        if not group_segments:
            return
        gesture = classify_gesture_group(
            group_segments,
            width=width,
            height=height,
            prev_kind=prev_kind,
            prev_end_ms=prev_end_ms,
        )
        group_segments = []
        last_group_ts = None
        if gesture is not None:
            gestures.append(gesture)
            prev_kind = gesture["kind"]
            prev_end_ms = gesture["t_end_ms"]

    def _close_slot(slot_id: int, ts_ms: float) -> None:
        st = _slot_state(slot_id)
        seg = st["active_seg"]
        if seg is not None:
            _append_point(seg, ts_ms, st, force=True)
            st["active_seg"] = None
        st["tracking_id"] = None
        st["pending_down"] = False
        st["pending_up"] = False
        st["dirty"] = False

    def _flush_syn(ts_ms: float) -> None:
        nonlocal last_group_ts, btn_touch_up
        if last_group_ts is not None and not any(s["active_seg"] is not None for s in slots.values()):
            _flush_group()

        any_active_before = any(s["active_seg"] is not None for s in slots.values())
        for slot_id in sorted(slots):
            st = slots[slot_id]
            if st["pending_down"]:
                if st["active_seg"] is not None:
                    _close_slot(slot_id, ts_ms)
                if group_segments and not any_active_before:
                    _flush_group()
                seg = {"slot": slot_id, "points": []}
                st["active_seg"] = seg
                group_segments.append(seg)
                _append_point(seg, ts_ms, st, force=True)
                last_group_ts = ts_ms
                st["pending_down"] = False
                st["dirty"] = False
                any_active_before = True
            elif st["active_seg"] is not None and st["dirty"] and not st["pending_up"]:
                _append_point(st["active_seg"], ts_ms, st, force=False)
                last_group_ts = ts_ms
                st["dirty"] = False

            if st["pending_up"]:
                _close_slot(slot_id, ts_ms)
                last_group_ts = ts_ms

        if btn_touch_up:
            for slot_id in sorted(slots):
                if slots[slot_id]["active_seg"] is not None:
                    _close_slot(slot_id, ts_ms)
            btn_touch_up = False

        if group_segments and not any(s["active_seg"] is not None for s in slots.values()):
            _flush_group()

    for raw_line in lines:
        line = raw_line.strip()
        if not line or line.startswith(_PID_MARKER):
            continue
        m = _LINE_RE.match(line)
        if not m:
            continue
        ts_ms = float(m.group(1)) * 1000.0
        ev_type = _parse_event_type(m.group(2))
        ev_code = _parse_event_code(m.group(3))
        ev_val = _parse_event_value(m.group(4))
        if ev_type is None or ev_code is None or ev_val is None:
            continue
        last_ts_ms = ts_ms

        if ev_type == EV_ABS:
            st = _slot_state(current_slot)
            if ev_code == ABS_MT_SLOT:
                current_slot = ev_val
            elif ev_code == ABS_MT_TRACKING_ID:
                if ev_val == TRACKING_ID_RELEASE:
                    st["pending_up"] = True
                else:
                    st["tracking_id"] = ev_val
                    st["pending_down"] = True
            elif ev_code == ABS_MT_POSITION_X:
                st["x"] = ev_val
                st["dirty"] = True
            elif ev_code == ABS_MT_POSITION_Y:
                st["y"] = ev_val
                st["dirty"] = True
        elif ev_type == EV_KEY and ev_code == BTN_TOUCH:
            if ev_val == 0:
                btn_touch_up = True
        elif ev_type == EV_SYN:
            if ev_code == SYN_REPORT:
                _flush_syn(ts_ms)
            elif ev_code == SYN_DROPPED:
                for slot_id in sorted(slots):
                    if slots[slot_id]["active_seg"] is not None:
                        _close_slot(slot_id, ts_ms)
                _flush_group()

    # Flush any contact left open at EOF.
    if last_ts_ms is not None:
        for slot_id in sorted(slots):
            if slots[slot_id]["active_seg"] is not None:
                _close_slot(slot_id, last_ts_ms)
        _flush_group()

    return gestures


def summarize_gestures(gestures: list[dict[str, Any]], *, height: int = DEFAULT_SCREEN_H) -> dict[str, Any]:
    counts: collections.Counter[str] = collections.Counter(g["kind"] for g in gestures)
    flings = [g for g in gestures if g["kind"] == "fling"]
    fling_durs = sorted(float(g["duration_ms"]) for g in flings)
    fling_dist_pct_h = sorted(float(g["distance_px"]) * 100.0 / max(1, height) for g in flings)
    fling_vels = sorted(float(g["velocity_px_s"]) for g in flings)
    pauses = sorted(float(g["pause_before_ms"]) for g in gestures[1:]) if len(gestures) > 1 else []

    if gestures:
        span_ms = max(0.0, float(gestures[-1]["t_end_ms"]) - float(gestures[0]["t_start_ms"]))
        total_duration_s = round(span_ms / 1000.0, 2)
    else:
        total_duration_s = 0.0
    rate_per_min = round(len(gestures) * 60.0 / max(0.001, total_duration_s), 1) if gestures else 0.0

    ordered_counts = {
        k: int(counts.get(k, 0))
        for k in ("fling", "drag", "catch", "tap_stripped", "pinch")
    }
    return {
        "totalGestures": len(gestures),
        "totalDurationSec": total_duration_s,
        "gestureRatePerMin": rate_per_min,
        "counts": ordered_counts,
        "flingDurationMs": {
            "p50": round(_percentile(fling_durs, 50), 1),
            "p90": round(_percentile(fling_durs, 90), 1),
        },
        "flingDistancePctH": {
            "p50": round(_percentile(fling_dist_pct_h, 50), 2),
            "p90": round(_percentile(fling_dist_pct_h, 90), 2),
        },
        "flingVelocityPxS": {
            "p50": round(_percentile(fling_vels, 50), 1),
            "max": round(fling_vels[-1], 1) if fling_vels else 0.0,
        },
        "pauseBeforeMs": {
            "p50": round(_percentile(pauses, 50), 1),
        },
    }


def format_summary(summary: dict[str, Any]) -> str:
    c = summary["counts"]
    fd = summary["flingDurationMs"]
    fh = summary["flingDistancePctH"]
    fv = summary["flingVelocityPxS"]
    lines = [
        f"Touch Profile Summary: {summary['totalGestures']} gestures in {summary['totalDurationSec']}s ({summary['gestureRatePerMin']}/min)",
        (
            f"  Counts: fling={c['fling']}, drag={c['drag']}, catch={c['catch']}, "
            f"tap_stripped={c['tap_stripped']}, pinch={c['pinch']}"
        ),
        (
            f"  Fling duration P50/P90: {fd['p50']} / {fd['p90']} ms | "
            f"distance %H P50/P90: {fh['p50']}% / {fh['p90']}% | "
            f"velocity P50/Max: {fv['p50']} / {fv['max']} px/s"
        ),
        f"  Pause P50: {summary['pauseBeforeMs']['p50']} ms",
    ]
    return "\n".join(lines)


def build_profile(
    gestures: list[dict[str, Any]],
    *,
    source: str,
    device: str,
    width: int,
    height: int,
    x_min: int,
    x_max: int,
    y_min: int,
    y_max: int,
) -> dict[str, Any]:
    return {
        "version": 1,
        "recordedAt": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
        "source": source,
        "device": device,
        "screen": {"width": width, "height": height},
        "axisBounds": {"xMin": x_min, "xMax": x_max, "yMin": y_min, "yMax": y_max},
        "touchSlopPx": round(TOUCH_SLOP_H_RATIO * height, 1),
        "summary": summarize_gestures(gestures, height=height),
        "gestures": gestures,
    }


def _record_live_stream(
    adb_bin: str,
    *,
    serial: str | None,
    device: str,
    duration_s: float,
    stop_file: Path | None,
    raw_out: Path | None,
) -> list[str]:
    cmd = [adb_bin]
    if serial:
        cmd.extend(["-s", serial])
    # Emit the remote `exec getevent` PID on line 1 so teardown kills `getevent` even while idle in poll().
    remote_cmd = f"echo {_PID_MARKER}$$; exec getevent -lt {device}"
    cmd.extend(["shell", remote_cmd])

    proc = subprocess.Popen(
        cmd,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        encoding="utf-8",
        errors="replace",
        bufsize=1,
    )
    assert proc.stdout is not None
    sel = selectors.DefaultSelector()
    sel.register(proc.stdout, selectors.EVENT_READ)

    stop_flag = {"requested": False}
    prev_sigint = signal.getsignal(signal.SIGINT)
    prev_sigterm = signal.getsignal(signal.SIGTERM)

    def _on_signal(_signum: int, _frame: Any) -> None:
        stop_flag["requested"] = True

    signal.signal(signal.SIGINT, _on_signal)
    signal.signal(signal.SIGTERM, _on_signal)

    lines: list[str] = []
    remote_pid: str | None = None
    buf = ""
    raw_fh = None
    deadline = time.monotonic() + max(0.0, duration_s)
    stopped_by_us = False

    try:
        if raw_out is not None:
            raw_out.parent.mkdir(parents=True, exist_ok=True)
            raw_fh = raw_out.open("w", encoding="utf-8")

        os.set_blocking(proc.stdout.fileno(), False)
        while True:
            if stop_flag["requested"] or (stop_file is not None and stop_file.exists()):
                stopped_by_us = True
                break
            now = time.monotonic()
            if now >= deadline:
                stopped_by_us = True
                break
            timeout = min(0.15, max(0.01, deadline - now))
            events = sel.select(timeout=timeout)
            if not events:
                if proc.poll() is not None:
                    break
                continue
            chunk = os.read(proc.stdout.fileno(), 65536)
            if not chunk:
                break
            buf += chunk.decode("utf-8", errors="replace")
            while "\n" in buf:
                line, buf = buf.split("\n", 1)
                clean = line.rstrip("\r")
                if clean.startswith(_PID_MARKER):
                    cand = clean[len(_PID_MARKER) :].strip()
                    if cand.isdigit():
                        remote_pid = cand
                    continue
                lines.append(clean)
                if raw_fh is not None:
                    raw_fh.write(clean + "\n")
                    raw_fh.flush()
    finally:
        sel.close()
        if raw_fh is not None:
            raw_fh.close()
        if remote_pid and remote_pid.isdigit():
            try:
                _adb_run(
                    adb_bin,
                    ["shell", f"kill -TERM {remote_pid} 2>/dev/null || kill -KILL {remote_pid} 2>/dev/null || true"],
                    serial=serial,
                    timeout=5.0,
                )
            except Exception:
                pass
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=2.0)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=2.0)
        stderr_text = proc.stderr.read().strip() if proc.stderr is not None else ""
        if proc.stdout is not None:
            proc.stdout.close()
        if proc.stderr is not None:
            proc.stderr.close()
        signal.signal(signal.SIGINT, prev_sigint)
        signal.signal(signal.SIGTERM, prev_sigterm)

    if buf.strip() and not buf.strip().startswith(_PID_MARKER):
        lines.append(buf.strip())
    if not stopped_by_us and not lines and proc.returncode not in (0, -signal.SIGTERM, -signal.SIGINT, 143) and stderr_text:
        raise RuntimeError(f"getevent failed ({proc.returncode}): {stderr_text}")
    return lines


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Record real Android `getevent -lt` touch gestures into a safe replay profile JSON."
    )
    parser.add_argument("--serial", default=None, help="ADB device serial")
    parser.add_argument("--adb", default=None, help="Explicit path to adb binary")
    parser.add_argument("--duration", type=float, default=DEFAULT_DURATION_S, help="Recording duration in seconds")
    parser.add_argument("--output", default=None, help="Output profile JSON path")
    parser.add_argument("--device", default=None, help="Override input device path (e.g. /dev/input/event6)")
    parser.add_argument("--raw-out", default=None, help="Optional path to save raw getevent -lt log")
    parser.add_argument("--stop-file", default=None, help="Optional marker file path to stop recording cleanly")
    parser.add_argument("--from-raw", default=None, help="Offline mode: parse an existing raw getevent -lt log")
    parser.add_argument(
        "--screen-size",
        default=f"{DEFAULT_SCREEN_W}x{DEFAULT_SCREEN_H}",
        help="Screen WxH for --from-raw (default RMX5200 1440x3136)",
    )
    parser.add_argument("--x-min", type=int, default=DEFAULT_X_MIN, help="Raw ABS_MT_POSITION_X min for --from-raw")
    parser.add_argument("--x-max", type=int, default=DEFAULT_X_MAX, help="Raw ABS_MT_POSITION_X max for --from-raw")
    parser.add_argument("--y-min", type=int, default=DEFAULT_Y_MIN, help="Raw ABS_MT_POSITION_Y min for --from-raw")
    parser.add_argument("--y-max", type=int, default=DEFAULT_Y_MAX, help="Raw ABS_MT_POSITION_Y max for --from-raw")
    args = parser.parse_args(argv)

    if args.from_raw:
        raw_path = Path(args.from_raw)
        if not raw_path.is_file():
            raise FileNotFoundError(f"Raw getevent file not found: {raw_path}")
        width, height = _parse_screen_size(args.screen_size)
        raw_lines = raw_path.read_text(encoding="utf-8", errors="replace").splitlines()
        x_min, x_max, y_min, y_max = args.x_min, args.x_max, args.y_min, args.y_max
        device_path = args.device or str(raw_path)
        source = "raw"
    else:
        adb_bin = _resolve_adb_bin(args.adb)
        dev_info = detect_touch_device(adb_bin, serial=args.serial, explicit_device=args.device)
        width, height = query_screen_size(adb_bin, serial=args.serial)
        device_path = dev_info["path"]
        x_min, x_max = int(dev_info["xMin"]), int(dev_info["xMax"])
        y_min, y_max = int(dev_info["yMin"]), int(dev_info["yMax"])
        stop_file = Path(args.stop_file) if args.stop_file else None
        raw_out = Path(args.raw_out) if args.raw_out else None
        print(
            f"[record] Capturing {device_path} ({width}x{height}, axis X={x_min}..{x_max}, Y={y_min}..{y_max}) "
            f"for up to {args.duration}s...",
            file=sys.stderr,
            flush=True,
        )
        raw_lines = _record_live_stream(
            adb_bin,
            serial=args.serial,
            device=device_path,
            duration_s=args.duration,
            stop_file=stop_file,
            raw_out=raw_out,
        )
        source = "live"

    gestures = parse_getevent_stream(
        raw_lines,
        x_min=x_min,
        x_max=x_max,
        y_min=y_min,
        y_max=y_max,
        width=width,
        height=height,
    )
    profile = build_profile(
        gestures,
        source=source,
        device=device_path,
        width=width,
        height=height,
        x_min=x_min,
        x_max=x_max,
        y_min=y_min,
        y_max=y_max,
    )
    print(format_summary(profile["summary"]), flush=True)
    if args.output:
        out_path = Path(args.output)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        out_path.write_text(json.dumps(profile, indent=2, ensure_ascii=False), encoding="utf-8")
        print(f"Saved profile: {out_path}", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
