#!/usr/bin/env python3
"""Read-only, zero-observer-overhead real-device replay runner for RMX5200.

Runs repeatable safe-box touch gestures and optional `parfait://` deep links
against the official `--release` `<profileable>` app (`io.github.lopution.parfait`),
records Perfetto + boundary-only dumpsys telemetry (ZERO mid-scroll polling!),
and parses traces offline using `trace_processor_shell` and pure stdlib Python.
"""

from __future__ import annotations

import argparse
import collections
import csv
import io
import json
import math
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Any

PKG = "io.github.lopution.parfait"
ACTIVITY = f"{PKG}/.MainActivity"
DEFAULT_OUTPUT_DIR = Path(__file__).resolve().parents[2] / ".dart_tool" / "parfait_perf" / "real_replay"
DEFAULT_SCREEN_W = 1440
DEFAULT_SCREEN_H = 3136
MAX_BATTERY_TEMP_C = 40.0
DEFAULT_MAX_PAUSE_MS = 2000
CATCH_DRAG_PX = 120

# Strictly read-only viewport guardrails:
# - Never tap y < 0.16H (top bar / search / menu) or y > 0.78H (bottom dock / bars).
# - Never tap right-edge card footer bookmark buttons (BookmarkSwitchButton).
# - Never use long_press (opens CardActionSheet), Settings/Account tabs, or uiautomator dump.
HARD_BAN_Y_TOP_R = 0.16
HARD_BAN_Y_BOT_R = 0.78
SAFE_X_MIN_R = 0.22
SAFE_X_MAX_R = 0.78
SAFE_Y_MIN_R = 0.22
SAFE_Y_MAX_R = 0.74
PAGER_Y_MIN_R = 0.28
PAGER_Y_MAX_R = 0.50
FEED_TAP_X_R = 0.20
FEED_TAP_Y_MIN_R = 0.35
FEED_TAP_Y_MAX_R = 0.45

PERFETTO_PREBUILT_DIR = Path.home() / ".local" / "share" / "perfetto" / "prebuilts"
DEVICE_TMP_DIR = "/data/local/tmp"
DEVICE_TRACE_PATH = "/data/misc/perfetto-traces/parfait_replay.perfetto-trace"
DEVICE_PBTXT_PATH = f"{DEVICE_TMP_DIR}/parfait_replay_config.pbtxt"
DEVICE_SCRIPT_PATH = f"{DEVICE_TMP_DIR}/parfait_replay_gestures.sh"
DEVICE_PHASE_LOG = f"{DEVICE_TMP_DIR}/parfait_replay_phases.log"
DEVICE_SIMPLEPERF_PATH = f"{DEVICE_TMP_DIR}/parfait_replay.perf.data"
DEVICE_TOUCH_BIN = f"{DEVICE_TMP_DIR}/parfait_touch_inject"
DEVICE_UI_DUMP_PATH = f"{DEVICE_TMP_DIR}/parfait_home_ui.xml"
DEFAULT_TOUCH_DEVICE = "/dev/input/event6"
DEFAULT_NDK_ROOT = Path("/opt/android-sdk/ndk")
LOCAL_TOUCH_SRC = Path(__file__).resolve().parent / "touch_inject.c"
LOCAL_TOUCH_BIN = (
    Path(__file__).resolve().parents[2]
    / ".dart_tool"
    / "parfait_perf"
    / "bin"
    / "parfait_touch_inject"
)
# Matches HomeDestination enum order (me/settings strictly excluded).
DEFAULT_BOTTOM_TAB_RATIOS: dict[str, tuple[float, float]] = {
    "recommended": (0.10, 0.945),
    "ranking": (0.30, 0.945),
    "newworks": (0.50, 0.945),
    "search": (0.70, 0.945),
}
_BOTTOM_TAB_LABELS: dict[str, tuple[tuple[str, ...], tuple[str, ...]]] = {
    "recommended": (("推荐", "发现", "首页"), ("recommended", "discover", "home")),
    "ranking": (("排行", "榜单"), ("ranking", "rankings")),
    "newworks": (("动态", "新作", "关注新作"), ("following", "new works", "new")),
    "search": (("搜索",), ("search",)),
}
_TAB_EXCLUDE_CJK = ("我的", "设置", "个人", "账户", "账号")
_TAB_EXCLUDE_EN_RE = re.compile(r"\b(me|my|profile|account|settings?|more|menu)\b", re.IGNORECASE)
_CARD_EXCLUDE_CJK = ("收藏", "喜欢", "关注", "更多", "菜单", "设置", "搜索", "举报", "分享", "下载", "赞", "我的")
_CARD_EXCLUDE_EN_RE = re.compile(
    r"\b(bookmark\w*|like\w*|favou?rite\w*|follow\w*|more|menu|settings?|search|report|share|download)\b",
    re.IGNORECASE,
)
_BOUNDS_RE = re.compile(r"^\[(-?\d+),(-?\d+)\]\[(-?\d+),(-?\d+)\]$")

TRACKED_SLICE_SPECS: tuple[tuple[str, str], ...] = (
    ("vsyncProcessCallback", "VsyncProcessCallback"),
    ("gpuRasterizerDraw", "GPURasterizer::Draw"),
    ("surfaceFrameEncode", "SurfaceFrame::Encode"),
    ("surfaceFrameSubmit", "SurfaceFrame::Submit"),
    ("saveLayer", "saveLayer"),
    ("createGlyphAtlas", "CreateGlyphAtlas"),
    ("updateAtlasBitmap", "UpdateAtlasBitmap"),
    ("bulkUpdateAtlasBitmap", "BulkUpdateAtlasBitmap"),
    ("sceneDisplayLag", "SceneDisplayLag"),
    ("decompressTexture", "DecompressTexture"),
    ("uploadTextureToPrivate", "UploadTextureToPrivate"),
    ("dartBuild", "BUILD"),
    ("dartLayout", "LAYOUT"),
    ("dartPaint", "PAINT"),
    ("dartSemantics", "SEMANTICS"),
)

_GLYPH_ATLAS_KEYS = ("createGlyphAtlas", "updateAtlasBitmap", "bulkUpdateAtlasBitmap")
_MAIN_THREAD_SPEC = "__main__"
VULKAN_RELEASE_SLICE_SPECS: tuple[tuple[str, str, str], ...] = (
    ("rasterAcquireNextImage", "1.raster", "AcquireNextImageKHR"),
    ("rasterQueueSubmit", "1.raster", "QueueSubmit"),
    ("rasterQueuePresent", "1.raster", "QueuePresentKHR"),
    ("rasterWaitForever", "1.raster", "waitForever"),
    ("rasterQueueBuffer", "1.raster", "queueBuffer"),
    ("gpuCompletionWaitForever", "GPU completion", "waitForever"),
    ("mainChoreographerFrameCallback", _MAIN_THREAD_SPEC, "AChoreographer_frameCallback64"),
)
_VULKAN_TAIL_DIFF_KEYS = ("rasterQueuePresent", "gpuCompletionWaitForever")


def _resolve_adb_bin() -> str:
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


def find_trace_processor(explicit: str | None = None) -> str | None:
    if explicit:
        p = Path(explicit)
        if p.is_file() and os.access(p, os.X_OK):
            return str(p)
        raise FileNotFoundError(f"trace_processor_shell not executable: {explicit}")
    found = shutil.which("trace_processor_shell")
    if found:
        return found
    if PERFETTO_PREBUILT_DIR.is_dir():
        cands = [
            p
            for p in PERFETTO_PREBUILT_DIR.glob("trace_processor_shell-*")
            if p.is_file() and not p.name.endswith(".tmp") and os.access(p, os.X_OK)
        ]
        if cands:
            cands.sort(key=lambda p: p.stat().st_mtime, reverse=True)
            return str(cands[0])
    return None


def _adb(
    args: list[str],
    *,
    serial: str | None = None,
    timeout: float = 30.0,
    check: bool = False,
) -> subprocess.CompletedProcess[str]:
    cmd = [_resolve_adb_bin()]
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
        check=check,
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


def _parse_int_ids(raw: str | None, flag_name: str) -> list[int]:
    if not raw:
        return []
    out: list[int] = []
    for part in raw.split(","):
        tok = part.strip()
        if not tok:
            continue
        if not tok.isdigit() or int(tok) <= 0:
            raise ValueError(f"{flag_name} requires positive integer IDs, got {tok!r}")
        out.append(int(tok))
    return out


def _assert_safe_point(
    x: int,
    y: int,
    width: int,
    height: int,
    *,
    allow_feed_tap: bool = False,
) -> None:
    if y < int(height * HARD_BAN_Y_TOP_R) or y > int(height * HARD_BAN_Y_BOT_R):
        raise ValueError(f"Unsafe y={y} outside banned vertical margins [{HARD_BAN_Y_TOP_R}H, {HARD_BAN_Y_BOT_R}H]")
    if allow_feed_tap:
        expected_x = int(round(width * FEED_TAP_X_R))
        if x != expected_x:
            raise ValueError(f"Feed tap x={x} must strictly equal 0.20W ({expected_x})")
        if not (int(height * FEED_TAP_Y_MIN_R) <= y <= int(height * FEED_TAP_Y_MAX_R)):
            raise ValueError(f"Feed tap y={y} outside [{FEED_TAP_Y_MIN_R}H, {FEED_TAP_Y_MAX_R}H]")
        return
    if not (int(width * SAFE_X_MIN_R) <= x <= int(width * SAFE_X_MAX_R)):
        raise ValueError(f"Unsafe x={x} outside safe box [{SAFE_X_MIN_R}W, {SAFE_X_MAX_R}W]")
    if not (int(height * SAFE_Y_MIN_R) <= y <= int(height * SAFE_Y_MAX_R)):
        raise ValueError(f"Unsafe y={y} outside safe box [{SAFE_Y_MIN_R}H, {SAFE_Y_MAX_R}H]")


def _assert_safe_swipe(
    x1: int,
    y1: int,
    x2: int,
    y2: int,
    width: int,
    height: int,
    *,
    pager: bool = False,
) -> None:
    _assert_safe_point(x1, y1, width, height)
    _assert_safe_point(x2, y2, width, height)
    if pager:
        lo = int(height * PAGER_Y_MIN_R)
        hi = int(height * PAGER_Y_MAX_R)
        if not (lo <= y1 <= hi and lo <= y2 <= hi):
            raise ValueError(f"Pager swipe y=({y1},{y2}) outside [{PAGER_Y_MIN_R}H, {PAGER_Y_MAX_R}H]")


def build_perfetto_pbtxt(
    *,
    pkg: str = PKG,
    duration_ms: int = 180_000,
    buffer_kb: int = 131_072,
    profile_dart: bool = False,
) -> str:
    """Build Perfetto text-proto config covering FrameTimeline, ftrace, GPU mem & stats."""
    atrace_cats = [
        "gfx",
        "view",
        "input",
        "wm",
        "am",
        "sched",
        "freq",
        "idle",
        "res",
        "binder_driver",
        "memory",
        "thermal",
    ]
    if profile_dart:
        # Keeps the same ftrace pipeline; Dart markers emit via atrace_apps on --profile APKs.
        pass
    cats_lines = "\n".join(f'      atrace_categories: "{c}"' for c in atrace_cats)
    return f"""buffers: {{
  size_kb: {buffer_kb}
  fill_policy: RING_BUFFER
}}
duration_ms: {duration_ms}
write_into_file: true
file_write_period_ms: 2500
flush_period_ms: 5000

data_sources: {{
  config {{
    name: "linux.ftrace"
    target_buffer: 0
    ftrace_config {{
      ftrace_events: "sched/sched_switch"
      ftrace_events: "sched/sched_waking"
      ftrace_events: "power/cpu_frequency"
      ftrace_events: "power/cpu_idle"
{cats_lines}
      atrace_apps: "{pkg}"
    }}
  }}
}}

data_sources: {{
  config {{
    name: "android.surfaceflinger.frametimeline"
    target_buffer: 0
  }}
}}

data_sources: {{
  config {{
    name: "android.gpu.memory"
    target_buffer: 0
  }}
}}

data_sources: {{
  config {{
    name: "linux.process_stats"
    target_buffer: 0
    process_stats_config {{
      proc_stats_poll_ms: 2000
    }}
  }}
}}

data_sources: {{
  config {{
    name: "linux.sys_stats"
    target_buffer: 0
    sys_stats_config {{
      meminfo_period_ms: 2000
      meminfo_counters: MEMINFO_MEM_TOTAL
      meminfo_counters: MEMINFO_MEM_AVAILABLE
      meminfo_counters: MEMINFO_CACHED
    }}
  }}
}}
"""


def _emit_motion_drag(
    lines: list[str],
    x0: int,
    y0: int,
    x1: int,
    y1: int,
    width: int,
    height: int,
    *,
    steps: int = 6,
    step_sleep_s: float = 0.06,
    arc_px: int = 0,
) -> None:
    _assert_safe_swipe(x0, y0, x1, y1, width, height)
    x_min = int(width * SAFE_X_MIN_R)
    x_max = int(width * SAFE_X_MAX_R)
    lines.append(f"input motionevent DOWN {x0} {y0}")
    for i in range(1, steps + 1):
        u = i / float(steps)
        arc = int(round(math.sin(u * math.pi) * arc_px))
        mx = max(x_min, min(x_max, int(round(x0 + (x1 - x0) * u + arc))))
        my = int(round(y0 + (y1 - y0) * u))
        _assert_safe_point(mx, my, width, height)
        lines.append(f"sleep {step_sleep_s:.2f}")
        lines.append(f"input motionevent MOVE {mx} {my}")
    lines.append(f"input motionevent UP {x1} {y1}")


def _emit_detail_scroll_and_pager(lines: list[str], width: int, height: int) -> None:
    cx = int(round(width * 0.50))
    y_bot = int(round(height * 0.70))
    y_top = int(round(height * 0.28))
    pager_y = int(round(height * 0.39))
    px_r = int(round(width * 0.75))
    px_l = int(round(width * 0.25))

    _assert_safe_swipe(cx, y_bot, cx, y_top, width, height)
    _assert_safe_swipe(px_r, pager_y, px_l, pager_y, width, height, pager=True)

    lines.append("phase detail_vertical_scroll")
    _emit_motion_drag(lines, cx + 12, y_bot, cx - 12, y_top, width, height, steps=6, step_sleep_s=0.06, arc_px=20)
    lines.append("sleep 0.30")
    lines.append(f"input swipe {cx} {y_bot} {cx - 28} {y_top} 180")
    lines.append("sleep 0.45")
    lines.append(f"input swipe {cx} {y_top} {cx + 24} {y_bot} 220")
    lines.append("sleep 0.40")
    lines.append("phase detail_pager_swipes")
    for _ in range(2):
        lines.append(f"input swipe {px_r} {pager_y} {px_l} {pager_y} 210")
        lines.append("sleep 0.55")
    lines.append(f"input swipe {px_l} {pager_y} {px_r} {pager_y} 210")
    lines.append("sleep 0.40")


def _emit_user_scroll_and_pager(lines: list[str], width: int, height: int) -> None:
    x_mid = int(round(width * 0.50))
    y_lo = int(round(height * 0.71))
    y_hi = int(round(height * 0.26))
    pager_y = int(round(height * 0.39))
    px_r = int(round(width * 0.75))
    px_l = int(round(width * 0.25))
    _assert_safe_swipe(px_r, pager_y, px_l, pager_y, width, height, pager=True)
    _emit_motion_drag(lines, x_mid, y_lo, x_mid - 16, y_hi, width, height, steps=6, step_sleep_s=0.06, arc_px=18)
    lines.append("sleep 0.35")
    lines.append(f"input swipe {px_r} {pager_y} {px_l} {pager_y} 210")
    lines.append("sleep 0.50")
    lines.append(f"input swipe {px_l} {pager_y} {px_r} {pager_y} 210")
    lines.append("sleep 0.40")


def _emit_checkpoint_transition(
    lines: list[str],
    kind: str,
    target_id: int | None,
    *,
    width: int,
    height: int,
    pkg: str = PKG,
) -> float:
    if kind == "feed_tap":
        tx = int(round(width * FEED_TAP_X_R))
        ty = int(round(height * 0.40))
        _assert_safe_point(tx, ty, width, height, allow_feed_tap=True)
        lines.append("phase feed_left_card_tap")
        lines.append(f"input tap {tx} {ty}")
        lines.append("sleep 0.90")
        _emit_detail_scroll_and_pager(lines, width, height)
        lines.append("input keyevent 4")
        lines.append("sleep 0.55")
        return 5.5
    if kind == "illust":
        lines.append(f"phase deeplink_illust_{target_id}")
        lines.append(
            f'am start -W -a android.intent.action.VIEW -d "parfait://illusts/{target_id}" {pkg} >/dev/null 2>&1 || true'
        )
        lines.append("sleep 0.95")
        _emit_detail_scroll_and_pager(lines, width, height)
        lines.append("input keyevent 4")
        lines.append("sleep 0.50")
        return 5.6
    if kind == "user":
        lines.append(f"phase deeplink_user_{target_id}")
        lines.append(
            f'am start -W -a android.intent.action.VIEW -d "parfait://users/{target_id}" {pkg} >/dev/null 2>&1 || true'
        )
        lines.append("sleep 0.95")
        _emit_user_scroll_and_pager(lines, width, height)
        lines.append("input keyevent 4")
        lines.append("sleep 0.50")
        return 4.5
    raise ValueError(f"Unknown checkpoint kind: {kind!r}")


def _fit_points_in_safe_box(
    raw_points: list[tuple[float, float]],
    width: int,
    height: int,
) -> tuple[list[tuple[int, int]], float]:
    """Shift (and uniformly scale only if oversized) points strictly inside the safe viewport box."""
    x_min = int(width * SAFE_X_MIN_R)
    x_max = int(width * SAFE_X_MAX_R)
    y_min = int(height * SAFE_Y_MIN_R)
    y_max = int(height * SAFE_Y_MAX_R)
    box_w = max(1, x_max - x_min)
    box_h = max(1, y_max - y_min)

    xs = [p[0] for p in raw_points]
    ys = [p[1] for p in raw_points]
    min_x, max_x = min(xs), max(xs)
    min_y, max_y = min(ys), max(ys)
    span_x = max_x - min_x
    span_y = max_y - min_y

    scale_x = (box_w / span_x) if span_x > box_w else 1.0
    scale_y = (box_h / span_y) if span_y > box_h else 1.0
    scale = min(scale_x, scale_y)

    scaled = [(min_x + (x - min_x) * scale, min_y + (y - min_y) * scale) for x, y in raw_points]
    s_min_x = min(p[0] for p in scaled)
    s_max_x = max(p[0] for p in scaled)
    s_min_y = min(p[1] for p in scaled)
    s_max_y = max(p[1] for p in scaled)

    shift_x = 0.0
    if s_min_x < x_min:
        shift_x = x_min - s_min_x
    elif s_max_x > x_max:
        shift_x = x_max - s_max_x

    shift_y = 0.0
    if s_min_y < y_min:
        shift_y = y_min - s_min_y
    elif s_max_y > y_max:
        shift_y = y_max - s_max_y

    fitted: list[tuple[int, int]] = []
    for sx, sy in scaled:
        fx = max(x_min, min(x_max, int(round(sx + shift_x))))
        fy = max(y_min, min(y_max, int(round(sy + shift_y))))
        _assert_safe_point(fx, fy, width, height)
        fitted.append((fx, fy))
    return fitted, scale


def build_profile_gesture_script(
    profile: dict[str, Any],
    *,
    width: int = DEFAULT_SCREEN_W,
    height: int = DEFAULT_SCREEN_H,
    illust_ids: list[int] | None = None,
    user_ids: list[int] | None = None,
    allow_feed_tap: bool = False,
    max_pause_ms: int = DEFAULT_MAX_PAUSE_MS,
    backend: str = "cmd-input",
    touch_device: str = DEFAULT_TOUCH_DEVICE,
    pkg: str = PKG,
) -> tuple[str, int, dict[str, Any]]:
    """Compile a recorded touch profile into a safe on-device shell script.

    Raw `tap_stripped` coordinates and multi-finger `pinch` gestures are never
    emitted. Content `tap_stripped` boundaries optionally host deterministic
    deep-link or safe left-edge feed transitions with balanced `keyevent 4`.
    """
    if max_pause_ms < 0:
        raise ValueError(f"--max-pause-ms must be >= 0, got {max_pause_ms}")
    gestures = profile.get("gestures")
    if not isinstance(gestures, list):
        raise ValueError("Touch profile must contain a 'gestures' list")

    x_min = int(width * SAFE_X_MIN_R)
    x_max = int(width * SAFE_X_MAX_R)
    y_min = int(height * SAFE_Y_MIN_R)
    y_max = int(height * SAFE_Y_MAX_R)

    checkpoints: collections.deque[tuple[str, int | None]] = collections.deque()
    if allow_feed_tap:
        checkpoints.append(("feed_tap", None))
    for iid in illust_ids or []:
        checkpoints.append(("illust", iid))
    for uid in user_ids or []:
        checkpoints.append(("user", uid))

    use_ksu = backend == "ksu-evdev"
    lines: list[str] = (
        _emit_ksu_prelude(touch_device, width, height)
        if use_ksu
        else [
            "#!/system/bin/sh",
            "set -u",
            f'LOG="{DEVICE_PHASE_LOG}"',
            ': > "$LOG"',
            'phase() { echo "$(date +%s%3N) $1" >> "$LOG"; }',
        ]
    )
    ksu_block: list[str] = []

    def _flush_ksu() -> None:
        nonlocal ksu_block
        if use_ksu and ksu_block:
            _append_ksu_block(lines, ksu_block)
            ksu_block = []

    def _emit_phase(name: str) -> None:
        if use_ksu:
            ksu_block.append(f"PHASE {name}")
        else:
            lines.append(f"phase {name}")

    _emit_phase("replay_start")
    if use_ksu:
        ksu_block.append("SLEEP 500")
    else:
        lines.append("sleep 0.50")
    est_s = 1.0
    recorded_counts: collections.Counter[str] = collections.Counter()
    replayed = {
        "flings": 0,
        "drags": 0,
        "catches": 0,
        "checkpoints": 0,
        "skippedTaps": 0,
        "skippedPinches": 0,
        "skippedInvalid": 0,
    }

    def _emit_pause(raw_pause_ms: Any) -> None:
        nonlocal est_s
        pause_ms = min(max(0, int(round(float(raw_pause_ms or 0)))), max_pause_ms)
        if pause_ms >= 10:
            if use_ksu:
                ksu_block.append(f"SLEEP {pause_ms}")
            else:
                lines.append(f"sleep {pause_ms / 1000.0:.3f}")
            est_s += pause_ms / 1000.0

    for idx, g in enumerate(gestures):
        if not isinstance(g, dict):
            replayed["skippedInvalid"] += 1
            continue
        kind = str(g.get("kind") or "")
        recorded_counts[kind] += 1

        if kind == "pinch":
            replayed["skippedPinches"] += 1
            continue

        if kind == "tap_stripped":
            replayed["skippedTaps"] += 1
            if g.get("region_hint") == "content" and checkpoints:
                _emit_pause(g.get("pause_before_ms", 0))
                _flush_ksu()
                ck_kind, ck_id = checkpoints.popleft()
                if use_ksu:
                    lines.append(f"mark checkpoint_{ck_kind}_{ck_id or 'tap'}")
                est_s += _emit_checkpoint_transition(
                    lines, ck_kind, ck_id, width=width, height=height, pkg=pkg
                )
                replayed["checkpoints"] += 1
            continue

        if kind == "fling":
            start = g.get("start")
            end = g.get("end")
            if not (isinstance(start, list) and len(start) == 2 and isinstance(end, list) and len(end) == 2):
                replayed["skippedInvalid"] += 1
                continue
            pts, scale = _fit_points_in_safe_box(
                [(float(start[0]) * width, float(start[1]) * height), (float(end[0]) * width, float(end[1]) * height)],
                width,
                height,
            )
            dur_ms = max(20, int(round(max(1.0, float(g.get("duration_ms") or 180)) * scale)))
            _emit_pause(g.get("pause_before_ms", 0))
            _emit_phase(f"profile_{idx + 1}_fling_{g.get('direction', 'move')}")
            if use_ksu:
                ksu_block.append(f"FLING {pts[0][0]} {pts[0][1]} {pts[1][0]} {pts[1][1]} {dur_ms} 1.65")
            else:
                lines.append(f"input swipe {pts[0][0]} {pts[0][1]} {pts[1][0]} {pts[1][1]} {dur_ms}")
            est_s += dur_ms / 1000.0 + 0.05
            replayed["flings"] += 1
            continue

        if kind == "drag":
            raw_pts = g.get("points")
            if not isinstance(raw_pts, list) or len(raw_pts) < 2:
                replayed["skippedInvalid"] += 1
                continue
            coords = [(float(p[1]) * width, float(p[2]) * height) for p in raw_pts if isinstance(p, list) and len(p) == 3]
            times_ms = [float(p[0]) for p in raw_pts if isinstance(p, list) and len(p) == 3]
            if len(coords) < 2:
                replayed["skippedInvalid"] += 1
                continue
            pts, _ = _fit_points_in_safe_box(coords, width, height)
            _emit_pause(g.get("pause_before_ms", 0))
            _emit_phase(f"profile_{idx + 1}_drag")
            if use_ksu:
                total_dur = max(40, int(round(max(0.0, times_ms[-1] - times_ms[0]))))
                ksu_block.append(f"DRAG {pts[0][0]} {pts[0][1]} {pts[-1][0]} {pts[-1][1]} {total_dur}")
                est_s += total_dur / 1000.0 + 0.05
            else:
                lines.append(f"input motionevent DOWN {pts[0][0]} {pts[0][1]}")
                for i in range(1, len(pts)):
                    dt_ms = min(max(0, int(round(times_ms[i] - times_ms[i - 1]))), max_pause_ms)
                    if dt_ms >= 10:
                        lines.append(f"sleep {dt_ms / 1000.0:.3f}")
                        est_s += dt_ms / 1000.0
                    lines.append(f"input motionevent MOVE {pts[i][0]} {pts[i][1]}")
                lines.append(f"input motionevent UP {pts[-1][0]} {pts[-1][1]}")
                est_s += 0.1
            replayed["drags"] += 1
            continue

        if kind == "catch":
            raw_x = float(g.get("norm_x", 0.5)) * width
            raw_y = float(g.get("norm_y", 0.5)) * height
            cx = max(x_min, min(x_max, int(round(raw_x))))
            min_catch_start_y = min(y_max, y_min + CATCH_DRAG_PX)
            cy = max(min_catch_start_y, min(y_max, int(round(raw_y))))
            cy_end = cy - CATCH_DRAG_PX
            _assert_safe_point(cx, cy, width, height)
            _assert_safe_point(cx, cy_end, width, height)
            _emit_pause(g.get("pause_before_ms", 0))
            _emit_phase(f"profile_{idx + 1}_catch")
            if use_ksu:
                ksu_block.append(f"CATCH {cx} {cy} {-CATCH_DRAG_PX} 120")
            else:
                lines.append(f"input motionevent DOWN {cx} {cy}")
                lines.append("sleep 0.05")
                lines.append(f"input motionevent MOVE {cx} {cy_end}")
                lines.append("sleep 0.02")
                lines.append(f"input motionevent UP {cx} {cy_end}")
            est_s += 0.15
            replayed["catches"] += 1
            continue

        replayed["skippedInvalid"] += 1

    # Flush any explicitly requested checkpoints not yet placed on a content tap boundary.
    while checkpoints:
        _flush_ksu()
        ck_kind, ck_id = checkpoints.popleft()
        if use_ksu:
            lines.append(f"mark checkpoint_{ck_kind}_{ck_id or 'tap'}")
        est_s += _emit_checkpoint_transition(lines, ck_kind, ck_id, width=width, height=height, pkg=pkg)
        replayed["checkpoints"] += 1

    _flush_ksu()
    if use_ksu:
        lines.append("mark home_recovery")
    _emit_back_recovery(lines, pkg=pkg)
    if use_ksu:
        lines.append("mark replay_done")
    else:
        lines.append("phase replay_done")
    est_s += 2.5
    stats = {
        "backend": backend,
        "maxPauseMs": max_pause_ms,
        "recordedCounts": dict(sorted(recorded_counts.items())),
        "replayed": replayed,
    }
    return "\n".join(lines) + "\n", int(math.ceil(est_s)), stats


def _emit_back_recovery(lines: list[str], pkg: str = PKG) -> None:
    activity = ACTIVITY if pkg == PKG else f"{pkg}/.MainActivity"
    lines.append("phase home_recovery")
    lines.append(
        f'FOCUS=$(dumpsys window 2>/dev/null | grep -m1 "mCurrentFocus" || true)\n'
        f'case "$FOCUS" in\n'
        f'  *{pkg}*) ;;\n'
        f'  *) am start -W -n {activity} >/dev/null 2>&1 || true; sleep 0.40 ;;\n'
        f'esac'
    )


def build_gesture_script(
    *,
    width: int = DEFAULT_SCREEN_W,
    height: int = DEFAULT_SCREEN_H,
    rounds: int = 2,
    illust_ids: list[int] | None = None,
    user_ids: list[int] | None = None,
    allow_feed_tap: bool = False,
    pkg: str = PKG,
) -> tuple[str, int]:
    """Generate a single on-device read-only gesture script and estimated duration (sec)."""
    illusts = illust_ids or []
    users = user_ids or []
    x_mid = int(round(width * 0.50))
    x_fl_start = int(round(width * 0.56))
    x_fl_end = int(round(width * 0.42))
    y_lo = int(round(height * 0.71))
    y_hi = int(round(height * 0.26))
    y_catch = int(round(height * 0.48))
    y_catch_end = y_catch - 120

    _assert_safe_swipe(x_fl_start, y_lo, x_fl_end, y_hi, width, height)
    _assert_safe_point(x_mid, y_catch, width, height)
    _assert_safe_point(x_mid, y_catch_end, width, height)

    lines: list[str] = [
        "#!/system/bin/sh",
        "set -u",
        f'LOG="{DEVICE_PHASE_LOG}"',
        ': > "$LOG"',
        'phase() { echo "$(date +%s%3N) $1" >> "$LOG"; }',
        "phase replay_start",
        "sleep 0.50",
    ]
    est_s = 1.0

    for r in range(max(1, rounds)):
        lines.append(f"phase home_round_{r + 1}_slow_drag")
        _emit_motion_drag(
            lines,
            x_mid + 24,
            y_lo,
            x_mid - 20,
            y_hi,
            width,
            height,
            steps=7,
            step_sleep_s=0.06,
            arc_px=26 if r % 2 == 0 else -26,
        )
        lines.append("sleep 0.30")
        est_s += 1.2

        lines.append(f"phase home_round_{r + 1}_fast_flings_and_catch")
        for i in range(3):
            lines.append(f"input swipe {x_fl_start} {y_lo} {x_fl_end} {y_hi} {145 + i * 10}")
            lines.append("sleep 0.19")
            # Mid-flight catch with >100px vertical MOVE (past kTouchSlop=72px @ 640dpi)
            # before UP so TapGestureRecognizer never fires onTap if fling settled.
            lines.append(f"input motionevent DOWN {x_mid} {y_catch}")
            lines.append("sleep 0.05")
            lines.append(f"input motionevent MOVE {x_mid} {y_catch_end}")
            lines.append("sleep 0.02")
            lines.append(f"input motionevent UP {x_mid} {y_catch_end}")
            lines.append("sleep 0.35")
            est_s += 0.9

        lines.append(f"phase home_round_{r + 1}_reversal_fling")
        lines.append(f"input swipe {x_fl_end} {y_hi} {x_fl_start} {y_lo} 165")
        lines.append("sleep 0.45")
        lines.append(f"input swipe {x_fl_start} {y_lo} {x_fl_end} {y_hi} 150")
        lines.append("sleep 0.40")
        est_s += 1.2

    if allow_feed_tap:
        est_s += _emit_checkpoint_transition(lines, "feed_tap", None, width=width, height=height, pkg=pkg)

    for iid in illusts:
        est_s += _emit_checkpoint_transition(lines, "illust", iid, width=width, height=height, pkg=pkg)

    for uid in users:
        est_s += _emit_checkpoint_transition(lines, "user", uid, width=width, height=height, pkg=pkg)

    _emit_back_recovery(lines, pkg=pkg)
    lines.append("phase replay_done")
    est_s += 2.5
    return "\n".join(lines) + "\n", int(math.ceil(est_s))


def parse_battery(text: str) -> dict[str, Any]:
    out: dict[str, Any] = {}
    m_temp = re.search(r"temperature:\s*(-?\d+)", text)
    if m_temp:
        out["temperatureC"] = round(int(m_temp.group(1)) / 10.0, 1)
    m_lvl = re.search(r"level:\s*(\d+)", text)
    if m_lvl:
        out["levelPct"] = int(m_lvl.group(1))
    m_st = re.search(r"status:\s*(\d+)", text)
    if m_st:
        out["status"] = int(m_st.group(1))
    return out


def parse_meminfo(text: str) -> dict[str, float]:
    out: dict[str, float] = {}
    patterns = (
        ("totalPssMb", r"TOTAL PSS:\s*(\d+)"),
        ("totalRssMb", r"TOTAL RSS:\s*(\d+)"),
        ("nativeHeapMb", r"Native Heap\s+(\d+)"),
        ("dalvikHeapMb", r"Dalvik Heap\s+(\d+)"),
        ("graphicsMb", r"Graphics:\s*(\d+)"),
        ("eglMtrackMb", r"EGL mtrack\s+(\d+)"),
        ("glMtrackMb", r"GL mtrack\s+(\d+)"),
        ("unknownMb", r"Unknown\s+(\d+)"),
    )
    for key, pat in patterns:
        m = re.search(pat, text)
        if m:
            out[key] = round(int(m.group(1)) / 1024.0, 2)
    return out


def parse_oplusscreenmode(text: str) -> dict[str, Any]:
    out: dict[str, Any] = {}
    m_mode = re.search(r"current mode=\{([^}]+)\}", text)
    if m_mode:
        body = m_mode.group(1)
        out["currentMode"] = body
        m_fps = re.search(r"fps=([\d.]+)", body)
        if m_fps:
            out["currentModeFps"] = round(float(m_fps.group(1)), 2)
    for key, pat, cast in (
        ("pickRateHz", r"mCurrentPickRate=([\d.]+)", float),
        ("defaultRateId", r"mCurrentDefaultRateId\s*=\s*(\d+)", int),
        ("windowOverrideRateId", r"mWindowOverrideRateId:(\d+)", int),
        ("oifaceOverrideRateId", r"mOifaceOverrideRateId:(\d+)", int),
        ("directorState", r"mCurrentDirectorState=(\d+)", int),
    ):
        m = re.search(pat, text)
        if m:
            out[key] = cast(m.group(1))
    m_adfr = re.search(r"mSupportAdfrV32Lp=(true|false)", text)
    if m_adfr:
        out["adfrV32LpSupported"] = m_adfr.group(1) == "true"
    switches = re.findall(r"Refresh rate changing from [\d.]+ to [\d.]+", text)
    if switches:
        out["refreshRateSwitchCount"] = len(switches)
        out["refreshRateSwitchesTail"] = switches[-5:]
    return out


def _parse_histogram_line(line: str) -> dict[int, int]:
    hist: dict[int, int] = {}
    for m in re.finditer(r"(\d+)ms=(\d+)", line):
        cnt = int(m.group(2))
        if cnt > 0:
            hist[int(m.group(1))] = cnt
    return hist


def _histogram_percentiles(hist: dict[int, int]) -> dict[str, float]:
    total = sum(hist.values())
    if total <= 0:
        return {"p50": 0.0, "p95": 0.0, "p99": 0.0, "max": 0.0}
    items = sorted(hist.items())

    def at_pct(pct: float) -> float:
        target = max(1, math.ceil(total * (pct / 100.0)))
        cum = 0
        for bucket_ms, cnt in items:
            cum += cnt
            if cum >= target:
                return float(bucket_ms)
        return float(items[-1][0])

    return {
        "p50": at_pct(50.0),
        "p95": at_pct(95.0),
        "p99": at_pct(99.0),
        "max": float(items[-1][0]),
    }


def _parse_sf_layer_block(block: str) -> dict[str, Any]:
    kv: dict[str, str] = {}
    histograms: dict[str, dict[int, int]] = {}
    pending_hist: str | None = None
    for raw_line in block.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        if pending_hist is not None:
            hist = _parse_histogram_line(line)
            if hist:
                histograms[pending_hist] = hist
            pending_hist = None
            continue
        m_h = re.match(r"(\w+)\s+histogram is as below:", line)
        if m_h:
            pending_hist = m_h.group(1)
            continue
        m_kv = re.match(r"^([A-Za-z0-9_]+)\s*=\s*(.*)$", line)
        if m_kv:
            kv[m_kv.group(1)] = m_kv.group(2).strip()

    def as_int(k: str) -> int:
        try:
            return int(kv.get(k, "0"))
        except ValueError:
            return 0

    def as_float(k: str) -> float:
        try:
            return float(kv.get(k, "0"))
        except ValueError:
            return 0.0

    p2p = histograms.get("present2present", {})
    return {
        "displayRefreshRate": kv.get("displayRefreshRate", "unknown"),
        "renderRate": kv.get("renderRate", "unknown"),
        "layerName": kv.get("layerName", ""),
        "totalFrames": as_int("totalFrames"),
        "droppedFrames": as_int("droppedFrames"),
        "lateAcquireFrames": as_int("lateAcquireFrames"),
        "badDesiredPresentFrames": as_int("badDesiredPresentFrames"),
        "totalTimelineFrames": as_int("totalTimelineFrames"),
        "jankyFrames": as_int("jankyFrames"),
        "sfLongCpuJankyFrames": as_int("sfLongCpuJankyFrames"),
        "sfLongGpuJankyFrames": as_int("sfLongGpuJankyFrames"),
        "appUnattributedJankyFrames": as_int("appUnattributedJankyFrames"),
        "sfUnattributedJankyFrames": as_int("sfUnattributedJankyFrames"),
        "sfSchedulingJankyFrames": as_int("sfSchedulingJankyFrames"),
        "appBufferStuffingJankyFrames": as_int("appBufferStuffingJankyFrames"),
        "averageFPS": round(as_float("averageFPS"), 3),
        "missedFrames": as_int("missedFrames"),
        "clientCompositionFrames": as_int("clientCompositionFrames"),
        "histograms": histograms,
        "present2presentMs": _histogram_percentiles(p2p),
    }


def _aggregate_sf_blocks(blocks: list[dict[str, Any]]) -> dict[str, Any]:
    sum_fields = (
        "totalFrames",
        "droppedFrames",
        "lateAcquireFrames",
        "badDesiredPresentFrames",
        "totalTimelineFrames",
        "jankyFrames",
        "sfLongCpuJankyFrames",
        "sfLongGpuJankyFrames",
        "appUnattributedJankyFrames",
        "sfUnattributedJankyFrames",
        "sfSchedulingJankyFrames",
        "appBufferStuffingJankyFrames",
    )
    totals: dict[str, Any] = {k: sum(b[k] for b in blocks) for k in sum_fields}
    weighted_fps_num = sum(b["averageFPS"] * b["totalFrames"] for b in blocks)
    total_frames = totals["totalFrames"]
    totals["weightedAverageFPS"] = round(weighted_fps_num / total_frames, 3) if total_frames > 0 else 0.0

    by_hz: dict[str, dict[str, Any]] = {}
    merged_hists: dict[str, dict[int, int]] = collections.defaultdict(lambda: collections.defaultdict(int))
    for b in blocks:
        hz = b["displayRefreshRate"]
        if hz not in by_hz:
            by_hz[hz] = {
                "displayRefreshRate": hz,
                "blockCount": 0,
                **{k: 0 for k in sum_fields},
                "_fpsNum": 0.0,
                "_p2p": collections.defaultdict(int),
            }
        entry = by_hz[hz]
        entry["blockCount"] += 1
        for k in sum_fields:
            entry[k] += b[k]
        entry["_fpsNum"] += b["averageFPS"] * b["totalFrames"]
        for h_name, hist in b["histograms"].items():
            for bucket, cnt in hist.items():
                merged_hists[h_name][bucket] += cnt
                if h_name == "present2present":
                    entry["_p2p"][bucket] += cnt

    clean_by_hz: dict[str, dict[str, Any]] = {}
    share_pct: dict[str, float] = {}
    for hz, entry in sorted(by_hz.items()):
        hz_frames = entry["totalFrames"]
        p2p = dict(entry.pop("_p2p"))
        fps_num = entry.pop("_fpsNum")
        entry["averageFPS"] = round(fps_num / hz_frames, 3) if hz_frames > 0 else 0.0
        entry["present2presentMs"] = _histogram_percentiles(p2p)
        share_pct[hz] = round(hz_frames * 100.0 / total_frames, 2) if total_frames > 0 else 0.0
        clean_by_hz[hz] = entry

    totals["byRefreshRate"] = clean_by_hz
    totals["shareByRefreshRatePct"] = share_pct
    totals["present2presentMs"] = _histogram_percentiles(dict(merged_hists.get("present2present", {})))
    totals["mergedPresent2PresentHistogram"] = dict(sorted(merged_hists.get("present2present", {}).items()))
    return totals


def parse_sf_timestats(text: str, pkg: str = PKG) -> dict[str, Any]:
    """Parse SurfaceFlinger --timestats output, aggregating ALL displayRefreshRate blocks."""
    raw_blocks = re.split(r"(?=^displayRefreshRate\s*=)", text, flags=re.MULTILINE)
    global_blocks: list[dict[str, Any]] = []
    surface_blocks: list[dict[str, Any]] = []
    vri_blocks: list[dict[str, Any]] = []

    for chunk in raw_blocks:
        if not chunk.strip().startswith("displayRefreshRate"):
            continue
        parsed = _parse_sf_layer_block(chunk)
        layer_name = parsed["layerName"]
        if not layer_name:
            global_blocks.append(parsed)
        elif pkg in layer_name and "SurfaceView[" in layer_name:
            surface_blocks.append(parsed)
        elif pkg in layer_name:
            vri_blocks.append(parsed)

    global_summary: dict[str, Any] = {
        "missedFrames": sum(b["missedFrames"] for b in global_blocks),
        "clientCompositionFrames": sum(b["clientCompositionFrames"] for b in global_blocks),
        "totalTimelineFrames": sum(b["totalTimelineFrames"] for b in global_blocks),
        "jankyFrames": sum(b["jankyFrames"] for b in global_blocks),
        "refreshRatesSeen": sorted({b["displayRefreshRate"] for b in global_blocks}),
    }
    return {
        "global": global_summary,
        "surfaceView": _aggregate_sf_blocks(surface_blocks),
        "vri": _aggregate_sf_blocks(vri_blocks),
    }


def _run_tp_query(tp_bin: str, trace_path: Path, sql: str, timeout: float = 120.0) -> list[dict[str, str]]:
    res = subprocess.run(
        [tp_bin, "query", "--no-agent", "--format", "csv", str(trace_path), sql],
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=timeout,
        check=False,
    )
    if res.returncode != 0:
        raise RuntimeError(f"trace_processor query failed: {res.stderr.strip()[:400]}")
    reader = csv.DictReader(io.StringIO(res.stdout))
    return list(reader)


def parse_perfetto_trace(
    trace_path: Path,
    *,
    pkg: str = PKG,
    trace_processor: str | None = None,
) -> dict[str, Any]:
    tp_bin = find_trace_processor(trace_processor)
    if not tp_bin:
        return {"error": "trace_processor_shell not found in PATH or ~/.local/share/perfetto/prebuilts"}
    safe_pkg = pkg.replace("'", "''")
    out: dict[str, Any] = {"traceProcessor": tp_bin, "traceFile": str(trace_path), "queriesOk": []}
    errors: dict[str, str] = {}

    # 1. Actual vs Expected FrameTimeline + LEAD(ts) effective Hz split
    # Filter to SurfaceView first so VRI and SurfaceView rows never interleave
    # in LEAD(a.ts) 120Hz/60Hz ADFR intervals; fall back only if empty.
    def _build_ft_sql(*, surface_view_only: bool) -> str:
        layer_filter = "\n  AND a.layer_name LIKE '%SurfaceView%'" if surface_view_only else ""
        return f"""
WITH app_frames AS (
  SELECT
    a.ts,
    a.dur,
    a.jank_type,
    a.on_time_finish,
    LEAD(a.ts) OVER (ORDER BY a.ts) - a.ts AS interval_ns
  FROM actual_frame_timeline_slice a
  JOIN process p ON a.upid = p.upid
  WHERE p.name LIKE '%{safe_pkg}%'{layer_filter}
)
SELECT ts, dur, jank_type, on_time_finish, interval_ns
FROM app_frames
ORDER BY ts;
"""

    try:
        rows = _run_tp_query(tp_bin, trace_path, _build_ft_sql(surface_view_only=True))
        layer_scope = "SurfaceView"
        if not rows:
            rows = _run_tp_query(tp_bin, trace_path, _build_ft_sql(surface_view_only=False))
            layer_scope = "all"
        durs_ms: list[float] = []
        intervals_ms: list[float] = []
        jank_types: collections.Counter[str] = collections.Counter()
        missed_vsyncs = 0
        hitch_total_ms = 0.0
        hz_120 = 0
        hz_60 = 0
        hz_slow = 0
        first_ts: int | None = None
        last_ts: int | None = None
        for r in rows:
            ts = int(float(r["ts"] or 0))
            if first_ts is None:
                first_ts = ts
            last_ts = ts
            dur_ms = max(0.0, float(r["dur"] or 0) / 1_000_000.0)
            durs_ms.append(dur_ms)
            if dur_ms > 8.33:
                hitch_total_ms += dur_ms - 8.33
            jt = (r.get("jank_type") or "None").strip()
            jank_types[jt] += 1
            on_time = r.get("on_time_finish")
            if jt not in ("", "None", "No Jank") or on_time == "0":
                missed_vsyncs += 1
            iv_raw = r.get("interval_ns")
            if iv_raw not in (None, "", "NULL"):
                iv_ms = float(iv_raw) / 1_000_000.0
                if 0.0 < iv_ms < 500.0:
                    intervals_ms.append(iv_ms)
                    if iv_ms < 12.5:
                        hz_120 += 1
                    elif iv_ms < 25.0:
                        hz_60 += 1
                    else:
                        hz_slow += 1
        durs_ms.sort()
        intervals_ms.sort()
        span_s = max(0.001, ((last_ts or 0) - (first_ts or 0)) / 1e9) if first_ts is not None else 1.0
        iv_total = hz_120 + hz_60 + hz_slow
        out["frameTimeline"] = {
            "layerScope": layer_scope,
            "totalFrames": len(durs_ms),
            "durationSec": round(span_s, 2),
            "missedVsyncs": missed_vsyncs,
            "missedVsyncPct": round(missed_vsyncs * 100.0 / max(1, len(durs_ms)), 2),
            "hitch120HzMsPerSec": round(hitch_total_ms / span_s, 2),
            "durationMs": {
                "p50": round(_percentile(durs_ms, 50), 2),
                "p95": round(_percentile(durs_ms, 95), 2),
                "p99": round(_percentile(durs_ms, 99), 2),
                "max": round(durs_ms[-1], 2) if durs_ms else 0.0,
            },
            "intervalMs": {
                "p50": round(_percentile(intervals_ms, 50), 2),
                "p95": round(_percentile(intervals_ms, 95), 2),
                "p99": round(_percentile(intervals_ms, 99), 2),
                "max": round(intervals_ms[-1], 2) if intervals_ms else 0.0,
            },
            "effectiveHzSplit": {
                "hz120Frames": hz_120,
                "hz60AdfrFrames": hz_60,
                "slowOver25msFrames": hz_slow,
                "hz120Pct": round(hz_120 * 100.0 / max(1, iv_total), 2),
                "hz60AdfrPct": round(hz_60 * 100.0 / max(1, iv_total), 2),
                "slowPct": round(hz_slow * 100.0 / max(1, iv_total), 2),
            },
            "jankTypes": dict(jank_types.most_common(12)),
        }
        out["queriesOk"].append("frameTimeline")
    except Exception as exc:
        errors["frameTimeline"] = str(exc)

    # 2. App C++ Embedder/Impeller + optional Dart slices
    like_clauses = " OR ".join(f"s.name LIKE '%{pat}%'" for _, pat in TRACKED_SLICE_SPECS)
    slice_sql = f"""
SELECT s.name, s.dur
FROM slice s
JOIN thread_track tt ON s.track_id = tt.id
JOIN thread t ON tt.utid = t.utid
JOIN process p ON t.upid = p.upid
WHERE p.name LIKE '%{safe_pkg}%'
  AND ({like_clauses});
"""
    try:
        rows = _run_tp_query(tp_bin, trace_path, slice_sql)
        buckets: dict[str, list[float]] = {k: [] for k, _ in TRACKED_SLICE_SPECS}
        for r in rows:
            nm = r.get("name") or ""
            dur_ms = max(0.0, float(r.get("dur") or 0) / 1_000_000.0)
            for key, pat in TRACKED_SLICE_SPECS:
                if pat in nm:
                    buckets[key].append(dur_ms)
        slices_summary: dict[str, dict[str, Any]] = {}
        for key, vals in buckets.items():
            vals.sort()
            slices_summary[key] = {
                "count": len(vals),
                "totalMs": round(sum(vals), 2),
                "p50Ms": round(_percentile(vals, 50), 2),
                "p95Ms": round(_percentile(vals, 95), 2),
                "p99Ms": round(_percentile(vals, 99), 2),
                "maxMs": round(vals[-1], 2) if vals else 0.0,
            }
        atlas_vals = sorted(v for k in _GLYPH_ATLAS_KEYS for v in buckets[k])
        slices_summary["glyphAtlas"] = {
            "count": len(atlas_vals),
            "totalMs": round(sum(atlas_vals), 2),
            "p50Ms": round(_percentile(atlas_vals, 50), 2),
            "p95Ms": round(_percentile(atlas_vals, 95), 2),
            "p99Ms": round(_percentile(atlas_vals, 99), 2),
            "maxMs": round(atlas_vals[-1], 2) if atlas_vals else 0.0,
        }
        out["slices"] = slices_summary
        out["queriesOk"].append("slices")
    except Exception as exc:
        errors["slices"] = str(exc)

    # 2b. Vulkan / Choreographer hardware slices emitted even on official --release APKs.
    # Deduplicate self-nested slices (e.g. outer queueBuffer wrapping inner queueBuffer).
    vk_clauses: list[str] = []
    for _, thread_spec, slice_name in VULKAN_RELEASE_SLICE_SPECS:
        safe_slice = slice_name.replace("'", "''")
        if thread_spec == _MAIN_THREAD_SPEC:
            vk_clauses.append(f"(t.is_main_thread = 1 AND s.name = '{safe_slice}')")
        else:
            safe_thread = thread_spec.replace("'", "''")
            vk_clauses.append(f"(t.name = '{safe_thread}' AND s.name = '{safe_slice}')")
    vk_sql = f"""
SELECT
  t.name AS thread_name,
  t.is_main_thread AS is_main_thread,
  s.name AS slice_name,
  s.dur AS dur_ns
FROM slice s
LEFT JOIN slice ps ON s.parent_id = ps.id
JOIN thread_track tt ON s.track_id = tt.id
JOIN thread t ON tt.utid = t.utid
JOIN process p ON t.upid = p.upid
WHERE p.name LIKE '%{safe_pkg}%'
  AND s.dur >= 0
  AND COALESCE(ps.name, '') != s.name
  AND ({' OR '.join(vk_clauses)});
"""
    try:
        rows = _run_tp_query(tp_bin, trace_path, vk_sql)
        vk_buckets: dict[str, list[float]] = {k: [] for k, _, _ in VULKAN_RELEASE_SLICE_SPECS}
        observed_threads: dict[str, str] = {}
        exact_lookup = {
            (thread_spec, slice_name): key
            for key, thread_spec, slice_name in VULKAN_RELEASE_SLICE_SPECS
            if thread_spec != _MAIN_THREAD_SPEC
        }
        main_lookup = {
            slice_name: key
            for key, thread_spec, slice_name in VULKAN_RELEASE_SLICE_SPECS
            if thread_spec == _MAIN_THREAD_SPEC
        }
        for r in rows:
            t_name = r.get("thread_name") or ""
            s_name = r.get("slice_name") or ""
            key = exact_lookup.get((t_name, s_name))
            if key is None and r.get("is_main_thread") == "1":
                key = main_lookup.get(s_name)
            if key is None:
                continue
            dur_ms = float(r.get("dur_ns") or 0) / 1_000_000.0
            vk_buckets[key].append(dur_ms)
            if key not in observed_threads and t_name:
                observed_threads[key] = t_name
        vk_summary: dict[str, dict[str, Any]] = {}
        for key, thread_spec, slice_name in VULKAN_RELEASE_SLICE_SPECS:
            vals = sorted(vk_buckets[key])
            over_833 = sum(1 for v in vals if v > 8.33)
            over_1667 = sum(1 for v in vals if v > 16.67)
            vk_summary[key] = {
                "thread": observed_threads.get(key) or ("main" if thread_spec == _MAIN_THREAD_SPEC else thread_spec),
                "slice": slice_name,
                "count": len(vals),
                "totalMs": round(sum(vals), 2),
                "p50Ms": round(_percentile(vals, 50), 2),
                "p95Ms": round(_percentile(vals, 95), 2),
                "p99Ms": round(_percentile(vals, 99), 2),
                "maxMs": round(vals[-1], 2) if vals else 0.0,
                "over8_33ms": over_833,
                "over16_67ms": over_1667,
                "over8_33msPct": round(over_833 * 100.0 / len(vals), 2) if vals else 0.0,
            }
        out["vulkanReleaseSlices"] = vk_summary
        out["queriesOk"].append("vulkanReleaseSlices")
    except Exception as exc:
        errors["vulkanReleaseSlices"] = str(exc)

    # 3. CPU cluster residency (cpu0..5 vs cpu6..7)
    cpu_sql = f"""
SELECT
  CASE WHEN s.cpu >= 6 THEN 'prime_6_7' ELSE 'eff_mid_0_5' END AS cluster,
  SUM(s.dur) AS dur_ns
FROM sched s
JOIN thread t ON s.utid = t.utid
JOIN process p ON t.upid = p.upid
WHERE p.name LIKE '%{safe_pkg}%' AND s.dur > 0
GROUP BY cluster;
"""
    try:
        rows = _run_tp_query(tp_bin, trace_path, cpu_sql)
        residency_ms: dict[str, float] = {}
        for r in rows:
            residency_ms[r["cluster"]] = round(float(r["dur_ns"] or 0) / 1_000_000.0, 2)
        tot = sum(residency_ms.values())
        out["cpuResidency"] = {
            "ms": residency_ms,
            "pct": {k: round(v * 100.0 / max(0.001, tot), 2) for k, v in residency_ms.items()},
        }
        out["queriesOk"].append("cpuResidency")
    except Exception as exc:
        errors["cpuResidency"] = str(exc)

    # 4. RSS & GPU memory curve
    mem_sql = f"""
SELECT
  pct.name AS track_name,
  MIN(c.value) AS min_val,
  AVG(c.value) AS avg_val,
  MAX(c.value) AS max_val,
  COUNT(*) AS samples
FROM counter c
JOIN process_counter_track pct ON c.track_id = pct.id
JOIN process p ON pct.upid = p.upid
WHERE p.name LIKE '%{safe_pkg}%'
  AND (pct.name IN ('mem.rss', 'mem.rss.anon', 'mem.swap') OR pct.name LIKE '%GPU%' OR pct.name LIKE '%gpu%')
GROUP BY pct.name;
"""
    try:
        rows = _run_tp_query(tp_bin, trace_path, mem_sql)
        mem_curve: dict[str, dict[str, Any]] = {}
        for r in rows:
            scale = 1.0 / (1024.0 * 1024.0)
            mem_curve[r["track_name"]] = {
                "minMb": round(float(r["min_val"] or 0) * scale, 2),
                "avgMb": round(float(r["avg_val"] or 0) * scale, 2),
                "maxMb": round(float(r["max_val"] or 0) * scale, 2),
                "samples": int(float(r["samples"] or 0)),
            }
        out["memoryCurve"] = mem_curve
        out["queriesOk"].append("memoryCurve")
    except Exception as exc:
        errors["memoryCurve"] = str(exc)

    if errors:
        out["queryErrors"] = errors
    return out


def parse_phase_intervals(
    phase_lines: list[str],
    *,
    trace_start_ns: int | None = None,
    trace_end_ns: int | None = None,
) -> list[dict[str, Any]]:
    """Parse `<boottime_ns> [wall_ms] <phase_name>` markers into [start_ns, end_ns) intervals."""
    markers: list[tuple[int, str]] = []
    for raw in phase_lines:
        parts = raw.strip().split()
        if len(parts) < 2 or not parts[0].isdigit():
            continue
        ts_ns = int(parts[0])
        # Ignore legacy millisecond wall-clock markers; Perfetto uses CLOCK_BOOTTIME ns.
        if ts_ns < 1_000_000_000_000:
            continue
        name = parts[2] if len(parts) >= 3 else parts[1]
        markers.append((ts_ns, name))
    if not markers:
        return []
    markers.sort(key=lambda item: item[0])
    intervals: list[dict[str, Any]] = []
    for i, (start_ns, name) in enumerate(markers):
        if name == "replay_done":
            break
        if i + 1 < len(markers):
            end_ns = markers[i + 1][0]
        elif trace_end_ns is not None:
            end_ns = trace_end_ns
        else:
            continue
        if trace_start_ns is not None:
            start_ns = max(start_ns, trace_start_ns)
        if trace_end_ns is not None:
            end_ns = min(end_ns, trace_end_ns)
        if end_ns <= start_ns:
            continue
        intervals.append({"name": name, "startNs": start_ns, "endNs": end_ns})
    return intervals


def _slice_stats_ms(vals: list[float]) -> dict[str, Any]:
    s = sorted(vals)
    over8 = sum(1 for v in s if v > 8.33)
    over16 = sum(1 for v in s if v > 16.67)
    return {
        "count": len(s),
        "p50Ms": round(_percentile(s, 50), 2),
        "p95Ms": round(_percentile(s, 95), 2),
        "maxMs": round(s[-1], 2) if s else 0.0,
        "over8_33ms": over8,
        "over16_67ms": over16,
    }


def _max_overlapping_ms(events: list[tuple[int, int, float]], win_start: int, win_end: int) -> float:
    best = 0.0
    for ts, end, dur_ms in events:
        if ts <= win_end and end >= win_start and dur_ms > best:
            best = dur_ms
    return round(best, 2)


def _auto_tag_stall(
    qp_ms: float,
    gpu_ms: float,
    choreo_ms: float,
    cpu: dict[str, float],
) -> str:
    ui_ms = cpu.get("ui", 0.0)
    io_ms = cpu.get("io_worker", 0.0)
    vk_ms = cpu.get("vk_res_mgr", 0.0)
    tags: list[str] = []
    if gpu_ms >= 12.0:
        tags.append("GPU_FENCE_SPIKE")
    if qp_ms >= 8.33:
        tags.append("RASTER_PRESENT_STALL")
    if choreo_ms >= 8.33:
        tags.append("UI_FRAME_CALLBACK_SLOW")
    elif ui_ms >= 6.0:
        tags.append("UI_CPU")
    if io_ms >= 2.0:
        tags.append("IO_DECODE")
    if vk_ms >= 1.5:
        tags.append("VULKAN_RESOURCE_DESTROY")
    if tags:
        return "+".join(tags)
    return "GPU_FENCE_SPIKE" if gpu_ms > qp_ms else "RASTER_PRESENT_STALL"


def _query_cpu_by_windows(
    tp_bin: str,
    trace_path: Path,
    safe_pkg: str,
    windows: list[tuple[int, int, int]],
) -> dict[int, dict[str, float]]:
    out: dict[int, dict[str, float]] = {
        idx: {"raster": 0.0, "ui": 0.0, "io_worker": 0.0, "vk_res_mgr": 0.0}
        for idx, _, _ in windows
    }
    if not windows:
        return out
    values_sql = ", ".join(f"({idx}, {s_ns}, {e_ns})" for idx, s_ns, e_ns in windows)
    sql = f"""
WITH windows(idx, start_ts, end_ts) AS (
  VALUES {values_sql}
)
SELECT
  w.idx AS win_idx,
  CASE
    WHEN t.name = '1.raster' THEN 'raster'
    WHEN t.is_main_thread = 1 THEN 'ui'
    WHEN t.name LIKE 'io.worker%' THEN 'io_worker'
    WHEN t.name = 'IplrVkResMgr' THEN 'vk_res_mgr'
  END AS bucket,
  SUM(MIN(sc.ts + sc.dur, w.end_ts) - MAX(sc.ts, w.start_ts)) AS cpu_ns
FROM windows w
JOIN sched sc ON sc.ts < w.end_ts AND (sc.ts + sc.dur) > w.start_ts
JOIN thread t ON sc.utid = t.utid
JOIN process p ON t.upid = p.upid
WHERE p.name = '{safe_pkg}'
  AND sc.dur > 0
  AND (
    t.name IN ('1.raster', 'IplrVkResMgr')
    OR t.is_main_thread = 1
    OR t.name LIKE 'io.worker%'
  )
GROUP BY w.idx, bucket;
"""
    for r in _run_tp_query(tp_bin, trace_path, sql):
        idx = int(r["win_idx"])
        bucket = r.get("bucket") or ""
        if idx in out and bucket in out[idx]:
            out[idx][bucket] = round(float(r.get("cpu_ns") or 0) / 1_000_000.0, 2)
    return out


def analyze_phases_in_trace(
    trace_path: Path,
    phase_lines: list[str],
    *,
    pkg: str = PKG,
    trace_processor: str | None = None,
    top_stalls_limit: int = 15,
) -> dict[str, Any]:
    """Correlate CLOCK_BOOTTIME phase markers with Perfetto slices, sched CPU, and memory."""
    tp_bin = find_trace_processor(trace_processor)
    if not tp_bin:
        return {"error": "trace_processor_shell not found"}
    safe_pkg = pkg.replace("'", "''")

    # Fetch counters + trace_bounds in a single trace load.
    mem_sql = f"""
SELECT start_ts AS ts_ns, '__trace_bounds__' AS track_name, end_ts AS val_bytes
FROM trace_bounds
UNION ALL
SELECT c.ts AS ts_ns, pct.name AS track_name, c.value AS val_bytes
FROM counter c
JOIN process_counter_track pct ON c.track_id = pct.id
JOIN process p ON pct.upid = p.upid
WHERE p.name = '{safe_pkg}'
  AND pct.name IN ('GPU Memory', 'mem.rss')
ORDER BY ts_ns;
"""
    mem_rows = _run_tp_query(tp_bin, trace_path, mem_sql)
    trace_start_ns: int | None = None
    trace_end_ns: int | None = None
    mem_samples: dict[str, list[tuple[int, float]]] = {"GPU Memory": [], "mem.rss": []}
    for r in mem_rows:
        tn = r.get("track_name") or ""
        ts_ns = int(float(r["ts_ns"] or 0))
        val = float(r["val_bytes"] or 0)
        if tn == "__trace_bounds__":
            trace_start_ns = ts_ns
            trace_end_ns = int(val)
        elif tn in mem_samples:
            mem_samples[tn].append((ts_ns, val))

    intervals = parse_phase_intervals(
        phase_lines, trace_start_ns=trace_start_ns, trace_end_ns=trace_end_ns
    )
    if not intervals:
        return {
            "traceBoundsNs": [trace_start_ns, trace_end_ns],
            "phases": [],
            "topStalls": [],
            "note": "No CLOCK_BOOTTIME phase markers overlapped the trace window.",
        }

    slice_sql = f"""
SELECT
  s.ts AS ts_ns,
  s.dur AS dur_ns,
  t.name AS thread_name,
  t.is_main_thread AS is_main_thread,
  s.name AS slice_name
FROM slice s
LEFT JOIN slice ps ON s.parent_id = ps.id
JOIN thread_track tt ON s.track_id = tt.id
JOIN thread t ON tt.utid = t.utid
JOIN process p ON t.upid = p.upid
WHERE p.name = '{safe_pkg}'
  AND s.dur >= 0
  AND COALESCE(ps.name, '') != s.name
  AND (
    (t.name = '1.raster' AND s.name = 'QueuePresentKHR')
    OR (t.name = 'GPU completion' AND s.name = 'waitForever')
    OR (t.is_main_thread = 1 AND s.name = 'AChoreographer_frameCallback64')
  )
ORDER BY s.ts;
"""
    qp_events: list[tuple[int, int, float]] = []
    gpu_events: list[tuple[int, int, float]] = []
    choreo_events: list[tuple[int, int, float]] = []
    for r in _run_tp_query(tp_bin, trace_path, slice_sql):
        ts_ns = int(float(r["ts_ns"] or 0))
        dur_ns = int(float(r["dur_ns"] or 0))
        end_ns = ts_ns + dur_ns
        dur_ms = dur_ns / 1_000_000.0
        t_name = r.get("thread_name") or ""
        s_name = r.get("slice_name") or ""
        if t_name == "1.raster" and s_name == "QueuePresentKHR":
            qp_events.append((ts_ns, end_ns, dur_ms))
        elif t_name == "GPU completion" and s_name == "waitForever":
            gpu_events.append((ts_ns, end_ns, dur_ms))
        elif r.get("is_main_thread") == "1" and s_name == "AChoreographer_frameCallback64":
            choreo_events.append((ts_ns, end_ns, dur_ms))

    def _mem_delta_mb(track: str, start_ns: int, end_ns: int) -> float | None:
        samples = mem_samples.get(track) or []
        if not samples:
            return None
        base_val: float | None = None
        end_val: float | None = None
        for ts_ns, val in samples:
            if ts_ns <= start_ns:
                base_val = val
            if ts_ns < end_ns:
                end_val = val
                if base_val is None:
                    base_val = val
            else:
                break
        if base_val is None or end_val is None:
            return None
        return round((end_val - base_val) / (1024.0 * 1024.0), 2)

    def _phase_for_ts(ts_ns: int) -> str:
        for iv in intervals:
            if iv["startNs"] <= ts_ns < iv["endNs"]:
                return iv["name"]
        return "unphased"

    phase_cpu = _query_cpu_by_windows(
        tp_bin,
        trace_path,
        safe_pkg,
        [(i, iv["startNs"], iv["endNs"]) for i, iv in enumerate(intervals)],
    )

    phases_out: list[dict[str, Any]] = []
    for i, iv in enumerate(intervals):
        s_ns, e_ns = iv["startNs"], iv["endNs"]
        qp_vals = [d for ts, _, d in qp_events if s_ns <= ts < e_ns]
        gpu_vals = [d for ts, _, d in gpu_events if s_ns <= ts < e_ns]
        ch_vals = [d for ts, _, d in choreo_events if s_ns <= ts < e_ns]
        qp_stat = _slice_stats_ms(qp_vals)
        gpu_stat = _slice_stats_ms(gpu_vals)
        ch_stat = _slice_stats_ms(ch_vals)
        severity = round(
            gpu_stat["over16_67ms"] * 100.0
            + qp_stat["over8_33ms"] * 25.0
            + gpu_stat["p95Ms"] * 2.0
            + qp_stat["p95Ms"] * 2.0
            + gpu_stat["maxMs"] * 0.5,
            2,
        )
        phases_out.append(
            {
                "name": iv["name"],
                "startNs": s_ns,
                "endNs": e_ns,
                "durationSec": round((e_ns - s_ns) / 1e9, 2),
                "severityScore": severity,
                "queuePresent": qp_stat,
                "gpuCompletion": gpu_stat,
                "choreographer": ch_stat,
                "cpuMs": phase_cpu[i],
                "gpuMemoryDeltaMb": _mem_delta_mb("GPU Memory", s_ns, e_ns),
                "rssDeltaMb": _mem_delta_mb("mem.rss", s_ns, e_ns),
            }
        )
    phases_out.sort(key=lambda item: item["severityScore"], reverse=True)

    # Deduplicate overlapping spikes within +-16ms to extract distinct Top-15 stalls.
    candidates: list[tuple[float, int, int]] = []
    for ts, end, dur_ms in gpu_events:
        candidates.append((dur_ms, ts, end))
    for ts, end, dur_ms in qp_events:
        candidates.append((dur_ms, ts, end))
    for ts, end, dur_ms in choreo_events:
        candidates.append((dur_ms, ts, end))
    candidates.sort(key=lambda item: item[0], reverse=True)

    selected_anchors: list[tuple[int, int]] = []
    dedup_pad_ns = 16_000_000
    for _, ts, end in candidates:
        if any(ts <= a_end + dedup_pad_ns and end >= a_ts - dedup_pad_ns for a_ts, a_end in selected_anchors):
            continue
        selected_anchors.append((ts, end))
        if len(selected_anchors) >= top_stalls_limit:
            break

    stall_windows = [(i, max(0, ts - 12_000_000), end + 8_000_000) for i, (ts, end) in enumerate(selected_anchors)]
    stall_cpu = _query_cpu_by_windows(tp_bin, trace_path, safe_pkg, stall_windows)
    base_ts = trace_start_ns if trace_start_ns is not None else 0
    top_stalls: list[dict[str, Any]] = []
    for i, (a_ts, a_end) in enumerate(selected_anchors):
        qp_ms = _max_overlapping_ms(qp_events, a_ts - 16_000_000, a_end + 8_000_000)
        gpu_ms = _max_overlapping_ms(gpu_events, a_ts - 8_000_000, a_end + 25_000_000)
        ch_ms = _max_overlapping_ms(choreo_events, a_ts - 20_000_000, a_end)
        cpu = stall_cpu[i]
        top_stalls.append(
            {
                "rank": i + 1,
                "elapsedSec": round((a_ts - base_ts) / 1e9, 3),
                "tsNs": a_ts,
                "phase": _phase_for_ts(a_ts),
                "queuePresentMs": qp_ms,
                "gpuCompletionMs": gpu_ms,
                "choreographerMs": ch_ms,
                "cpuMs": cpu,
                "tag": _auto_tag_stall(qp_ms, gpu_ms, ch_ms, cpu),
            }
        )

    return {
        "traceBoundsNs": [trace_start_ns, trace_end_ns],
        "phases": phases_out,
        "topStalls": top_stalls,
    }


def render_perfetto_start_cmd(
    config_path: str = DEVICE_PBTXT_PATH,
    trace_path: str = DEVICE_TRACE_PATH,
) -> str:
    quoted_cfg = shlex.quote(config_path)
    quoted_trace = shlex.quote(trace_path)
    return (
        "BEFORE=$(pidof perfetto 2>/dev/null || true); "
        f"cat {quoted_cfg} | /system/bin/perfetto --background-wait --txt -c - -o {quoted_trace}; "
        "AFTER=$(pidof perfetto 2>/dev/null || true); "
        "NEW_PID=''; for p in $AFTER; do case \" $BEFORE \" in *\" $p \"*) ;; *) NEW_PID=$p ;; esac; done; "
        'echo "$NEW_PID"'
    )


def _check_preconditions(serial: str | None) -> tuple[int, int, dict[str, Any], int | None]:
    power = _adb(["shell", "dumpsys", "power"], serial=serial).stdout
    if re.search(r"mWakefulness=(Asleep|Dozing)", power):
        raise RuntimeError("Device screen is asleep/dozing; wake and unlock before running replay")
    win = _adb(["shell", "dumpsys", "window"], serial=serial).stdout
    if re.search(r"mDreamingLockscreen=true|isStatusBarKeyguard=true|mKeyguardShowing=true", win):
        raise RuntimeError("Device keyguard is locked; unlock before running replay")
    m_focus = re.search(r"mCurrentFocus=.*", win)
    focus_line = m_focus.group(0).strip() if m_focus else ""
    if PKG not in focus_line:
        raise RuntimeError(f"Foreground focus is not {PKG} ({focus_line!r})")
    batt = parse_battery(_adb(["shell", "dumpsys", "battery"], serial=serial).stdout)
    temp_c = batt.get("temperatureC")
    if temp_c is not None and temp_c > MAX_BATTERY_TEMP_C:
        raise RuntimeError(f"Battery temperature {temp_c}C exceeds safety cap {MAX_BATTERY_TEMP_C}C")
    wm_size = _adb(["shell", "wm", "size"], serial=serial).stdout
    m_sz = re.search(r"Override size:\s*(\d+)x(\d+)", wm_size) or re.search(r"Physical size:\s*(\d+)x(\d+)", wm_size)
    width, height = (int(m_sz.group(1)), int(m_sz.group(2))) if m_sz else (DEFAULT_SCREEN_W, DEFAULT_SCREEN_H)
    pid_out = _adb(["shell", "pidof", PKG], serial=serial).stdout.strip().split()
    app_pid = int(pid_out[0]) if pid_out and pid_out[0].isdigit() else None
    return width, height, batt, app_pid


def render_markdown(report: dict[str, Any]) -> str:
    perfetto = report.get("perfetto") or {}
    ft = perfetto.get("frameTimeline") or {}
    hz = ft.get("effectiveHzSplit") or {}
    sf_sv = (report.get("surfaceFlingerTimestats") or {}).get("surfaceView") or {}
    lines = [
        f"# Parfait Real-Device Replay Report ({report.get('label', 'replay')})",
        "",
        f"- **Timestamp:** {report.get('timestamp', '')} | **Package:** `{report.get('pkg', PKG)}` | **Screen:** `{report.get('screen', '')}`",
        f"- **Battery:** `{((report.get('battery') or {}).get('before') or {}).get('temperatureC')}°C` → `{((report.get('battery') or {}).get('after') or {}).get('temperatureC')}°C`",
    ]
    if tp_meta := report.get("touchProfile"):
        rp = tp_meta.get("replayed") or {}
        rec = tp_meta.get("recordedCounts") or {}
        lines.extend([
            "",
            "## Touch Profile Replay",
            "",
            f"- Source: `{tp_meta.get('sourceFile', '')}` | Max pause cap: `{tp_meta.get('maxPauseMs', DEFAULT_MAX_PAUSE_MS)} ms`",
            f"- Recorded: `{rec}`",
            (
                f"- Replayed: `flings={rp.get('flings', 0)}`, `drags={rp.get('drags', 0)}`, "
                f"`catches={rp.get('catches', 0)}`, `checkpoints={rp.get('checkpoints', 0)}` | "
                f"Skipped: `taps={rp.get('skippedTaps', 0)}`, `pinches={rp.get('skippedPinches', 0)}`"
            ),
        ])
    if ft.get("totalFrames", 0) > 0:
        d = ft["durationMs"]
        lines.extend([
            "",
            "## FrameTimeline (120Hz budget = 8.33ms)",
            "",
            f"- Frames: **{ft['totalFrames']}** | Duration: `{ft['durationSec']}s` | Missed vsyncs: **{ft['missedVsyncs']}** ({ft['missedVsyncPct']}%)",
            f"- Duration P50/P95/P99/Max: `{d['p50']} / {d['p95']} / {d['p99']} / {d['max']} ms` | Hitch: **{ft['hitch120HzMsPerSec']} ms/s**",
            f"- Effective Hz split: `120Hz={hz.get('hz120Pct', 0)}%` ({hz.get('hz120Frames', 0)}), `60Hz ADFR={hz.get('hz60AdfrPct', 0)}%` ({hz.get('hz60AdfrFrames', 0)}), `>25ms={hz.get('slowPct', 0)}%` ({hz.get('slowOver25msFrames', 0)})",
        ])
    elif ft:
        lines.extend([
            "",
            "## FrameTimeline (120Hz budget = 8.33ms)",
            "",
            "- No `actual_frame_timeline_slice` rows emitted (expected on Android 17 Vulkan `SurfaceView` `--release`).",
        ])
    vk_slices = perfetto.get("vulkanReleaseSlices") or {}
    vk_rows = [stat for stat in vk_slices.values() if stat.get("count", 0) > 0]
    if vk_rows:
        lines.extend([
            "",
            "## Vulkan Release Hardware Slices (120Hz budget = 8.33ms)",
            "",
            "| Thread | Slice | Count | P50 / P95 / P99 / Max (ms) | >8.33ms | >16.67ms |",
            "|---|---|---:|---:|---:|---:|",
        ])
        for stat in vk_rows:
            lines.append(
                f"| `{stat['thread']}` | `{stat['slice']}` | {stat['count']} | "
                f"{stat['p50Ms']} / {stat['p95Ms']} / {stat['p99Ms']} / {stat['maxMs']} | "
                f"{stat['over8_33ms']} ({stat['over8_33msPct']}%) | {stat['over16_67ms']} |"
            )
    slices = perfetto.get("slices") or {}
    nonzero_slices = [(key, stat) for key, stat in slices.items() if stat.get("count", 0) > 0]
    if nonzero_slices:
        lines.extend([
            "",
            "## Engine & Dart Slices",
            "",
            "| Slice | Count | Total (ms) | P50 (ms) | P95 (ms) | Max (ms) |",
            "|---|---:|---:|---:|---:|---:|",
        ])
        for key, stat in nonzero_slices:
            lines.append(
                f"| `{key}` | {stat['count']} | {stat['totalMs']} | {stat['p50Ms']} | {stat['p95Ms']} | {stat['maxMs']} |"
            )
    elif slices:
        lines.extend([
            "",
            "## Engine & Dart Slices",
            "",
            "- No Flutter engine/Dart `atrace_apps` slices emitted (expected on official `--release` builds).",
        ])
    phase_analysis = perfetto.get("phaseAnalysis") or {}
    pa_phases = phase_analysis.get("phases") or []
    if pa_phases:
        lines.extend([
            "",
            "## Per-Phase Bottleneck Leaderboard (sorted by jank severity)",
            "",
            "| Phase | Dur (s) | QP cnt | QP P50/P95/Max (ms) | QP >8.33ms | GPU P50/P95/Max (ms) | GPU >8.33/>16.67 | Choreo Max | Raster/UI/IO/VkRes CPU (ms) | GPU Mem Δ / RSS Δ (MB) |",
            "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|",
        ])
        for ph in pa_phases:
            qp = ph["queuePresent"]
            gpu = ph["gpuCompletion"]
            ch = ph["choreographer"]
            cpu = ph["cpuMs"]
            gm_d = "n/a" if ph.get("gpuMemoryDeltaMb") is None else f"{ph['gpuMemoryDeltaMb']:+.2f}"
            rss_d = "n/a" if ph.get("rssDeltaMb") is None else f"{ph['rssDeltaMb']:+.2f}"
            lines.append(
                f"| `{ph['name']}` | {ph['durationSec']} | {qp['count']} | "
                f"{qp['p50Ms']}/{qp['p95Ms']}/{qp['maxMs']} | {qp['over8_33ms']} | "
                f"{gpu['p50Ms']}/{gpu['p95Ms']}/{gpu['maxMs']} | {gpu['over8_33ms']}/{gpu['over16_67ms']} | "
                f"{ch['maxMs']} | {cpu['raster']}/{cpu['ui']}/{cpu['io_worker']}/{cpu['vk_res_mgr']} | "
                f"{gm_d} / {rss_d} |"
            )
    top_stalls = phase_analysis.get("topStalls") or []
    if top_stalls:
        lines.extend([
            "",
            "## Top 15 Worst Individual Stalls (Auto-Attributed)",
            "",
            "| # | Elapsed (s) | Phase | QP (ms) | GPU (ms) | Choreo (ms) | Raster/UI/IO/VkRes CPU (ms) | Tag |",
            "|---:|---:|---|---:|---:|---:|---:|---|",
        ])
        for st in top_stalls:
            cpu = st["cpuMs"]
            lines.append(
                f"| {st['rank']} | {st['elapsedSec']} | `{st['phase']}` | "
                f"{st['queuePresentMs']} | {st['gpuCompletionMs']} | {st['choreographerMs']} | "
                f"{cpu['raster']}/{cpu['ui']}/{cpu['io_worker']}/{cpu['vk_res_mgr']} | `{st['tag']}` |"
            )
    if sf_sv.get("totalFrames", 0) > 0:
        lines.extend([
            "",
            "## SurfaceFlinger `--timestats` (SurfaceView Multi-Hz Aggregate)",
            "",
            f"- Total Frames: **{sf_sv['totalFrames']}** | Weighted Avg FPS: **{sf_sv['weightedAverageFPS']}** | Dropped: `{sf_sv['droppedFrames']}` | LateAcquire: `{sf_sv['lateAcquireFrames']}`",
            "| Refresh Rate | Frames | Share | Avg FPS | P50 / P95 / P99 / Max (ms) | Janky |",
            "|---|---:|---:|---:|---:|---:|",
        ])
        for hz_key, block in (sf_sv.get("byRefreshRate") or {}).items():
            p2p = block["present2presentMs"]
            share = (sf_sv.get("shareByRefreshRatePct") or {}).get(hz_key, 0.0)
            lines.append(
                f"| `{hz_key}` | {block['totalFrames']} | {share}% | {block['averageFPS']} | "
                f"{p2p['p50']} / {p2p['p95']} / {p2p['p99']} / {p2p['max']} | {block['jankyFrames']} |"
            )
    return "\n".join(lines) + "\n"


def compare_replay_reports(before_path: Path, after_path: Path) -> str:
    b = json.loads(before_path.read_text(encoding="utf-8"))
    a = json.loads(after_path.read_text(encoding="utf-8"))

    def fmt_delta(ov: float, nv: float, unit: str = "") -> str:
        diff = nv - ov
        pct = (diff / ov * 100.0) if ov else 0.0
        sign = "+" if diff > 0 else ""
        return f"{ov}{unit} → **{nv}{unit}** ({sign}{pct:.1f}%)"

    b_perf = b.get("perfetto") or {}
    a_perf = a.get("perfetto") or {}
    b_ft = b_perf.get("frameTimeline") or {}
    a_ft = a_perf.get("frameTimeline") or {}
    b_vk = b_perf.get("vulkanReleaseSlices") or {}
    a_vk = a_perf.get("vulkanReleaseSlices") or {}
    b_sl = b_perf.get("slices") or {}
    a_sl = a_perf.get("slices") or {}
    b_sf = (b.get("surfaceFlingerTimestats") or {}).get("surfaceView") or {}
    a_sf = (a.get("surfaceFlingerTimestats") or {}).get("surfaceView") or {}
    lines = [
        f"# Real-Device Replay Diff: `{b.get('label', before_path.stem)}` → `{a.get('label', after_path.stem)}`",
        "",
        "| Metric | Before → After (Δ) |",
        "|---|---|",
    ]
    if b_ft.get("totalFrames", 0) and a_ft.get("totalFrames", 0):
        lines.append(f"| FrameTimeline P95 | {fmt_delta(b_ft['durationMs']['p95'], a_ft['durationMs']['p95'], 'ms')} |")
        lines.append(f"| FrameTimeline P99 | {fmt_delta(b_ft['durationMs']['p99'], a_ft['durationMs']['p99'], 'ms')} |")
        lines.append(f"| FrameTimeline Max | {fmt_delta(b_ft['durationMs']['max'], a_ft['durationMs']['max'], 'ms')} |")
        lines.append(f"| Hitch 120Hz | {fmt_delta(b_ft['hitch120HzMsPerSec'], a_ft['hitch120HzMsPerSec'], ' ms/s')} |")
        lines.append(
            f"| Missed Vsync % | {fmt_delta(b_ft['missedVsyncPct'], a_ft['missedVsyncPct'], '%')} |"
        )
        lines.append(
            f"| 60Hz ADFR Share | {fmt_delta(b_ft['effectiveHzSplit']['hz60AdfrPct'], a_ft['effectiveHzSplit']['hz60AdfrPct'], '%')} |"
        )
    if b_sf and a_sf:
        lines.append(f"| SF Weighted Avg FPS | {fmt_delta(b_sf.get('weightedAverageFPS', 0), a_sf.get('weightedAverageFPS', 0))} |")
        lines.append(
            f"| SF P95 (present2present) | {fmt_delta((b_sf.get('present2presentMs') or {}).get('p95', 0), (a_sf.get('present2presentMs') or {}).get('p95', 0), 'ms')} |"
        )
    for key, thread_spec, slice_name in VULKAN_RELEASE_SLICE_SPECS:
        bv, av = b_vk.get(key) or {}, a_vk.get(key) or {}
        if not (bv.get("count", 0) or av.get("count", 0)):
            continue
        thread_label = "main" if thread_spec == _MAIN_THREAD_SPEC else thread_spec
        label = f"`{thread_label}: {slice_name}`"
        lines.append(f"| Vulkan {label} P95 | {fmt_delta(bv.get('p95Ms', 0), av.get('p95Ms', 0), 'ms')} |")
        if key in _VULKAN_TAIL_DIFF_KEYS:
            lines.append(f"| Vulkan {label} P99 | {fmt_delta(bv.get('p99Ms', 0), av.get('p99Ms', 0), 'ms')} |")
            lines.append(f"| Vulkan {label} Max | {fmt_delta(bv.get('maxMs', 0), av.get('maxMs', 0), 'ms')} |")
        lines.append(f"| Vulkan {label} >8.33ms % | {fmt_delta(bv.get('over8_33msPct', 0), av.get('over8_33msPct', 0), '%')} |")
    for key in ("saveLayer", "glyphAtlas", "sceneDisplayLag", "decompressTexture", "uploadTextureToPrivate", "dartSemantics"):
        bs, as_ = b_sl.get(key) or {}, a_sl.get(key) or {}
        if bs.get("count", 0) or as_.get("count", 0):
            lines.append(
                f"| Slice `{key}` count | {fmt_delta(bs.get('count', 0), as_.get('count', 0))} |"
            )
            lines.append(
                f"| Slice `{key}` P95 | {fmt_delta(bs.get('p95Ms', 0), as_.get('p95Ms', 0), 'ms')} |"
            )
    b_phases = {p["name"]: p for p in ((b_perf.get("phaseAnalysis") or {}).get("phases") or [])}
    a_phases = {p["name"]: p for p in ((a_perf.get("phaseAnalysis") or {}).get("phases") or [])}
    shared_phases = [name for name in a_phases if name in b_phases]
    if shared_phases:
        lines.extend([
            "",
            "## Per-Phase Deltas",
            "",
            "| Phase | QP P95 | QP >8.33ms | GPU P95 | GPU Max | GPU >16.67ms |",
            "|---|---|---|---|---|---|",
        ])
        for name in shared_phases:
            bp, ap = b_phases[name], a_phases[name]
            lines.append(
                f"| `{name}` | "
                f"{fmt_delta(bp['queuePresent']['p95Ms'], ap['queuePresent']['p95Ms'], 'ms')} | "
                f"{fmt_delta(bp['queuePresent']['over8_33ms'], ap['queuePresent']['over8_33ms'])} | "
                f"{fmt_delta(bp['gpuCompletion']['p95Ms'], ap['gpuCompletion']['p95Ms'], 'ms')} | "
                f"{fmt_delta(bp['gpuCompletion']['maxMs'], ap['gpuCompletion']['maxMs'], 'ms')} | "
                f"{fmt_delta(bp['gpuCompletion']['over16_67ms'], ap['gpuCompletion']['over16_67ms'])} |"
            )
    return "\n".join(lines) + "\n"


def find_ndk_clang(explicit: str | None = None) -> str | None:
    if explicit:
        p = Path(explicit)
        if p.is_file() and os.access(p, os.X_OK):
            return str(p)
        raise FileNotFoundError(f"NDK clang not executable: {explicit}")
    roots: list[Path] = []
    for env_key in ("ANDROID_NDK_HOME", "ANDROID_NDK_ROOT"):
        val = os.environ.get(env_key)
        if val:
            roots.append(Path(val))
    if DEFAULT_NDK_ROOT.is_dir():
        roots.extend(sorted(p for p in DEFAULT_NDK_ROOT.iterdir() if p.is_dir()))
    candidates: list[tuple[tuple[int, ...], int, Path]] = []
    for root in roots:
        bin_dir = root / "toolchains" / "llvm" / "prebuilt" / "linux-x86_64" / "bin"
        if not bin_dir.is_dir():
            continue
        ver_nums = tuple(int(x) for x in re.findall(r"\d+", root.name))
        for clang in bin_dir.glob("aarch64-linux-android*-clang"):
            m = re.match(r"^aarch64-linux-android(\d+)-clang$", clang.name)
            if m and clang.is_file() and os.access(clang, os.X_OK):
                candidates.append((ver_nums, int(m.group(1)), clang))
    if not candidates:
        return None
    candidates.sort(key=lambda item: (item[0], item[1]), reverse=True)
    return str(candidates[0][2])


def ensure_touch_injector(
    serial: str | None,
    *,
    src_path: Path = LOCAL_TOUCH_SRC,
    bin_path: Path = LOCAL_TOUCH_BIN,
    device_path: str = DEVICE_TOUCH_BIN,
    ndk_clang: str | None = None,
) -> Path:
    if not src_path.is_file():
        raise FileNotFoundError(f"Touch injector source not found: {src_path}")
    needs_build = (
        not bin_path.is_file()
        or src_path.stat().st_mtime > bin_path.stat().st_mtime
    )
    if needs_build:
        clang = find_ndk_clang(ndk_clang)
        if not clang:
            raise FileNotFoundError(
                "NDK aarch64-linux-android*-clang not found under ANDROID_NDK_HOME/ANDROID_NDK_ROOT or /opt/android-sdk/ndk"
            )
        bin_path.parent.mkdir(parents=True, exist_ok=True)
        cmd = [
            clang,
            "-std=c11",
            "-O2",
            "-Wall",
            "-Wextra",
            "-Werror",
            str(src_path),
            "-lm",
            "-o",
            str(bin_path),
        ]
        res = subprocess.run(cmd, stdin=subprocess.DEVNULL, capture_output=True, text=True, check=False)
        if res.returncode != 0:
            raise RuntimeError(f"Failed to compile touch_inject.c: {res.stderr.strip()}")
    _adb(["push", str(bin_path), device_path], serial=serial, check=True)
    _adb(["shell", f"chmod 755 {shlex.quote(device_path)}"], serial=serial, check=True)
    return bin_path


def detect_touch_device(serial: str | None, explicit: str | None = None) -> str:
    if explicit:
        return explicit
    probe = _adb(
        [
            "shell",
            'su -c \'for f in /sys/class/input/event*/device/name; do '
            '[ -f "$f" ] && echo "$(basename "$(dirname "$(dirname "$f")")") $(cat "$f")"; '
            "done'",
        ],
        serial=serial,
        timeout=10.0,
    )
    if probe.returncode == 0:
        for line in probe.stdout.splitlines():
            parts = line.strip().split(None, 1)
            if len(parts) == 2 and parts[0].startswith("event") and "touch" in parts[1].lower():
                return f"/dev/input/{parts[0]}"
    return DEFAULT_TOUCH_DEVICE


def _parse_bounds(raw: str) -> tuple[int, int, int, int] | None:
    m = _BOUNDS_RE.match(raw.strip())
    if not m:
        return None
    x1, y1, x2, y2 = (int(m.group(i)) for i in range(1, 5))
    if x2 <= x1 or y2 <= y1:
        return None
    return x1, y1, x2, y2


def _node_label_text(elem: ET.Element) -> str:
    parts = [
        elem.attrib.get("text", ""),
        elem.attrib.get("content-desc", ""),
        elem.attrib.get("resource-id", ""),
    ]
    return " ".join(p.strip() for p in parts if p and p.strip())


def _has_cjk_or_word_match(text: str, cjk_terms: tuple[str, ...], en_re: re.Pattern[str]) -> bool:
    if any(term in text for term in cjk_terms):
        return True
    return bool(en_re.search(text))


def _match_bottom_tab(label: str) -> str | None:
    if not label or _has_cjk_or_word_match(label, _TAB_EXCLUDE_CJK, _TAB_EXCLUDE_EN_RE):
        return None
    primary = label.splitlines()[0].strip().lower()
    for tab_key, (cjk_terms, en_terms) in _BOTTOM_TAB_LABELS.items():
        if any(term in primary for term in cjk_terms):
            return tab_key
        if any(re.search(rf"\b{re.escape(term)}\b", primary) for term in en_terms):
            return tab_key
    return None


def _rect_contains(rect: tuple[int, int, int, int], x: int, y: int, margin: int = 0) -> bool:
    return (
        rect[0] - margin <= x <= rect[2] + margin
        and rect[1] - margin <= y <= rect[3] + margin
    )


def _default_home_geometry(width: int, height: int) -> dict[str, Any]:
    tabs = {
        key: {
            "center": [int(round(width * xr)), int(round(height * yr))],
            "source": "default",
        }
        for key, (xr, yr) in DEFAULT_BOTTOM_TAB_RATIOS.items()
    }
    cards = [
        {"center": [int(round(width * FEED_TAP_X_R)), int(round(height * 0.38))], "source": "default"},
        {"center": [int(round(width * FEED_TAP_X_R)), int(round(height * 0.60))], "source": "default"},
    ]
    return {"tabs": tabs, "safeCards": cards, "excludedTabRects": [], "source": "default"}


def parse_home_geometry_xml(xml_text: str, width: int, height: int) -> dict[str, Any]:
    """Extract safe bottom tab centers and non-bookmark feed card tap points."""
    geo = _default_home_geometry(width, height)
    if not xml_text or "<node" not in xml_text:
        return geo
    try:
        root = ET.fromstring(xml_text)
    except ET.ParseError:
        return geo

    discovered_tabs: dict[str, dict[str, Any]] = {}
    excluded_tab_rects: list[list[int]] = []
    excluded_content_rects: list[tuple[int, int, int, int]] = []
    candidate_cards: list[tuple[int, int, int, int, str]] = []

    y_tab_floor = int(height * 0.80)
    y_content_lo = int(height * SAFE_Y_MIN_R)
    y_content_hi = int(height * SAFE_Y_MAX_R)
    y_excl_lo = int(height * HARD_BAN_Y_TOP_R)
    y_excl_hi = int(height * 0.82)
    min_card_w = int(width * 0.25)
    max_card_w = int(width * 0.95)
    min_card_h = int(height * 0.08)
    max_card_h = int(height * 0.52)

    parent_map = {child: parent for parent in root.iter() for child in parent}

    for node in root.iter("node"):
        bounds = _parse_bounds(node.attrib.get("bounds", ""))
        if bounds is None:
            continue
        x1, y1, x2, y2 = bounds
        cx = (x1 + x2) // 2
        cy = (y1 + y2) // 2
        label = _node_label_text(node)
        bw = x2 - x1
        bh = y2 - y1

        if y1 >= y_tab_floor or cy >= int(height * 0.84):
            if label and _has_cjk_or_word_match(label, _TAB_EXCLUDE_CJK, _TAB_EXCLUDE_EN_RE):
                if bw < int(width * 0.5):
                    excluded_tab_rects.append([x1, y1, x2, y2])
                continue
            primary_label = (node.attrib.get("text") or node.attrib.get("content-desc") or "").strip()
            tab_key = _match_bottom_tab(primary_label)
            if tab_key and bw < int(width * 0.45) and bh < int(height * 0.20):
                prev = discovered_tabs.get(tab_key)
                if prev is None or (bw * bh) < prev["_area"]:
                    discovered_tabs[tab_key] = {
                        "center": [cx, cy],
                        "bounds": [x1, y1, x2, y2],
                        "label": primary_label.splitlines()[0].strip(),
                        "source": "uiautomator",
                        "_area": bw * bh,
                    }
            continue

        if y2 > y_excl_lo and y1 < y_excl_hi:
            own_text = " ".join(
                p.strip()
                for p in (node.attrib.get("text", ""), node.attrib.get("content-desc", ""))
                if p and p.strip()
            )
            if own_text and _has_cjk_or_word_match(own_text, _CARD_EXCLUDE_CJK, _CARD_EXCLUDE_EN_RE):
                if bw < int(width * 0.55) and bh < int(height * 0.20):
                    excluded_content_rects.append(bounds)
                elif any(
                    _has_cjk_or_word_match(line.strip(), _CARD_EXCLUDE_CJK, _CARD_EXCLUDE_EN_RE)
                    for line in own_text.splitlines()
                ) and bh < int(height * 0.12):
                    excluded_content_rects.append(bounds)
                continue

            if (
                min_card_w <= bw <= max_card_w
                and min_card_h <= bh <= max_card_h
                and y1 < y_content_hi
                and y2 > y_content_lo
                and node.attrib.get("clickable") == "true"
            ):
                # Skip cards that wrap another clickable card child.
                has_clickable_card_child = any(
                    ch is not node
                    and ch.attrib.get("clickable") == "true"
                    and (cb := _parse_bounds(ch.attrib.get("bounds", ""))) is not None
                    and (cb[2] - cb[0]) >= min_card_w
                    and (cb[3] - cb[1]) >= min_card_h
                    for ch in node.iter("node")
                )
                if not has_clickable_card_child:
                    # Also exclude if direct parent is an excluded action node.
                    par = parent_map.get(node)
                    par_text = _node_label_text(par) if par is not None else ""
                    if not (
                        par_text
                        and len(par_text) <= 24
                        and _has_cjk_or_word_match(par_text, _CARD_EXCLUDE_CJK, _CARD_EXCLUDE_EN_RE)
                    ):
                        candidate_cards.append((x1, y1, x2, y2, own_text))

    for tab_key, info in discovered_tabs.items():
        info.pop("_area", None)
        if any(_rect_contains(tuple(er), info["center"][0], info["center"][1], margin=4) for er in excluded_tab_rects):
            continue
        geo["tabs"][tab_key] = info
    geo["excludedTabRects"] = excluded_tab_rects

    safe_cards: list[dict[str, Any]] = []
    candidate_cards.sort(key=lambda item: (item[1], item[0]))
    for x1, y1, x2, y2, own_text in candidate_cards:
        # Target upper-left image region so tap stays clear of trailing bookmark icons.
        tx = int(round(x1 + (x2 - x1) * 0.35))
        ty = int(round(y1 + (y2 - y1) * 0.38))
        tx = max(int(width * 0.12), min(int(width * 0.88), tx))
        ty = max(y_content_lo, min(y_content_hi, ty))
        if not (x1 <= tx <= x2 and y1 <= ty <= y2):
            continue
        if any(_rect_contains(er, tx, ty, margin=24) for er in excluded_content_rects):
            continue
        # Ensure tap x is strictly left of any trailing excluded button inside the same card band.
        blocked_by_trailing = any(
            er[0] >= x1
            and er[2] <= x2 + 24
            and er[1] <= ty + 80
            and er[3] >= ty - 80
            and tx + 24 >= er[0]
            for er in excluded_content_rects
        )
        if blocked_by_trailing:
            continue
        if any(math.hypot(tx - c["center"][0], ty - c["center"][1]) < width * 0.15 for c in safe_cards):
            continue
        safe_cards.append(
            {
                "center": [tx, ty],
                "bounds": [x1, y1, x2, y2],
                "label": own_text.splitlines()[0].strip()[:48] if own_text else "",
                "source": "uiautomator",
            }
        )
        if len(safe_cards) >= 4:
            break

    if safe_cards:
        geo["safeCards"] = safe_cards
    geo["source"] = "uiautomator" if (discovered_tabs or safe_cards) else "default"
    return geo


def discover_home_geometry(serial: str | None, width: int, height: int) -> dict[str, Any]:
    """Run one-shot uiautomator dump BEFORE Perfetto starts (zero tracing overhead)."""
    dump_res = _adb(
        ["shell", f"uiautomator dump {shlex.quote(DEVICE_UI_DUMP_PATH)} >/dev/null 2>&1 && cat {shlex.quote(DEVICE_UI_DUMP_PATH)}"],
        serial=serial,
        timeout=20.0,
    )
    if dump_res.returncode != 0 or "<node" not in dump_res.stdout:
        return _default_home_geometry(width, height)
    return parse_home_geometry_xml(dump_res.stdout, width, height)


def _assert_safe_tab_point(
    x: int,
    y: int,
    width: int,
    height: int,
    excluded_tab_rects: list[list[int]] | None = None,
) -> None:
    if not (0 < x < width and int(height * 0.80) <= y < height):
        raise ValueError(f"Tab coordinate ({x}, {y}) outside bottom bar region for {width}x{height}")
    for rect in excluded_tab_rects or []:
        if _rect_contains(tuple(rect), x, y, margin=4):
            raise ValueError(f"Tab coordinate ({x}, {y}) overlaps excluded tab rect {rect}")
    if not excluded_tab_rects and x >= int(width * 0.82):
        raise ValueError(f"Tab coordinate x={x} overlaps rightmost Me/Settings default zone")


def _parse_screen_size(raw: str) -> tuple[int, int]:
    m = re.match(r"^(\d+)x(\d+)$", raw.strip())
    if not m:
        raise ValueError(f"--screen-size must be WxH, got {raw!r}")
    return int(m.group(1)), int(m.group(2))


def _load_touch_profile(path_str: str | None) -> tuple[dict[str, Any] | None, str | None]:
    if not path_str:
        return None, None
    p = Path(path_str)
    if not p.is_file():
        raise FileNotFoundError(f"Touch profile not found: {p}")
    return json.loads(p.read_text(encoding="utf-8")), str(p)


def _resolve_mode(args: argparse.Namespace) -> tuple[str, str]:
    scenario = args.scenario or ("touch-profile" if args.touch_profile else "quick")
    if scenario == "touch-profile" and not args.touch_profile:
        raise ValueError("--scenario touch-profile requires --touch-profile <json>")
    backend = args.backend or ("ksu-evdev" if scenario == "semantic" else "cmd-input")
    if scenario == "quick" and backend == "ksu-evdev":
        raise ValueError("--backend ksu-evdev requires --scenario semantic or --scenario touch-profile")
    return scenario, backend


def _emit_ksu_prelude(touch_device: str, width: int, height: int) -> list[str]:
    return [
        "#!/system/bin/sh",
        "set -u",
        f'INJ="{DEVICE_TOUCH_BIN}"',
        f'DEV="{touch_device}"',
        f'LOG="{DEVICE_PHASE_LOG}"',
        f'SCR="{width}x{height}"',
        ': > "$LOG"',
        'mark() { su -c "$INJ --phase-log $LOG --trace-marker --mark $1" >/dev/null; }',
    ]


def _append_ksu_block(lines: list[str], cmds: list[str]) -> None:
    if not cmds:
        return
    lines.append('su -c "$INJ --device $DEV --screen $SCR --phase-log $LOG --trace-marker" <<\'PARFAIT_TOUCH_EOF\'')
    lines.extend(cmds)
    lines.append("PARFAIT_TOUCH_EOF")


def _build_semantic_gesture_script(
    *,
    width: int = DEFAULT_SCREEN_W,
    height: int = DEFAULT_SCREEN_H,
    backend: str = "ksu-evdev",
    touch_device: str = DEFAULT_TOUCH_DEVICE,
    geometry: dict[str, Any] | None = None,
    illust_ids: list[int] | None = None,
    user_ids: list[int] | None = None,
    pkg: str = PKG,
) -> tuple[str, int, dict[str, Any]]:
    """Build the full read-only semantic browsing scenario (~65-85s)."""
    geo = geometry or _default_home_geometry(width, height)
    tabs = geo.get("tabs") or {}
    excluded_tab_rects = geo.get("excludedTabRects") or []
    safe_cards = geo.get("safeCards") or _default_home_geometry(width, height)["safeCards"]

    def tab_pt(key: str) -> tuple[int, int]:
        raw = (tabs.get(key) or {}).get("center") or [
            int(round(width * DEFAULT_BOTTOM_TAB_RATIOS[key][0])),
            int(round(height * DEFAULT_BOTTOM_TAB_RATIOS[key][1])),
        ]
        x, y = int(raw[0]), int(raw[1])
        _assert_safe_tab_point(x, y, width, height, excluded_tab_rects)
        return x, y

    tab_rec = tab_pt("recommended")
    tab_rank = tab_pt("ranking")
    tab_new = tab_pt("newworks")

    x_mid = int(round(width * 0.50))
    x_l = int(round(width * 0.24))
    x_r = int(round(width * 0.76))
    y_bot = int(round(height * 0.72))
    y_top_min = int(round(height * SAFE_Y_MIN_R))
    y_pager = int(round(height * 0.39))
    y_subtab = int(round(height * 0.46))
    y_catch = int(round(height * 0.48))

    def clamp_y(val: int) -> int:
        return max(y_top_min, min(int(round(height * SAFE_Y_MAX_R)), val))

    def down_fling(idx: int, durs: tuple[int, ...], dists: tuple[int, ...]) -> tuple[int, int, int, int, int]:
        dur = durs[idx % len(durs)]
        dist = dists[idx % len(dists)]
        x_jitter = ((idx % 3) - 1) * 28
        sx = max(int(width * SAFE_X_MIN_R), min(int(width * SAFE_X_MAX_R), x_mid + x_jitter))
        ex = max(int(width * SAFE_X_MIN_R), min(int(width * SAFE_X_MAX_R), x_mid - x_jitter))
        sy = y_bot
        ey = clamp_y(sy - dist)
        _assert_safe_swipe(sx, sy, ex, ey, width, height)
        return sx, sy, ex, ey, dur

    lines = (
        _emit_ksu_prelude(touch_device, width, height)
        if backend == "ksu-evdev"
        else [
            "#!/system/bin/sh",
            "set -u",
            f'LOG="{DEVICE_PHASE_LOG}"',
            ': > "$LOG"',
            'phase() { echo "$(date +%s%3N) $1" >> "$LOG"; }',
        ]
    )
    est_s = 0.0
    block: list[str] = []

    def emit_mark(name: str) -> None:
        nonlocal block
        if backend == "ksu-evdev":
            if block:
                _append_ksu_block(lines, block)
                block = []
            lines.append(f"mark {name}")
        else:
            lines.append(f"phase {name}")

    def emit_phase(name: str) -> None:
        if backend == "ksu-evdev":
            block.append(f"PHASE {name}")
        else:
            lines.append(f"phase {name}")

    def emit_sleep(ms: int) -> None:
        nonlocal est_s
        est_s += ms / 1000.0
        if backend == "ksu-evdev":
            block.append(f"SLEEP {ms}")
        else:
            lines.append(f"sleep {ms / 1000.0:.3f}")

    def emit_fling(x1: int, y1: int, x2: int, y2: int, dur_ms: int, *, pager: bool = False) -> None:
        nonlocal est_s
        _assert_safe_swipe(x1, y1, x2, y2, width, height, pager=pager)
        est_s += dur_ms / 1000.0
        if backend == "ksu-evdev":
            block.append(f"FLING {x1} {y1} {x2} {y2} {dur_ms} 1.65")
        else:
            lines.append(f"input swipe {x1} {y1} {x2} {y2} {dur_ms}")

    def emit_drag(x1: int, y1: int, x2: int, y2: int, dur_ms: int) -> None:
        nonlocal est_s
        _assert_safe_swipe(x1, y1, x2, y2, width, height)
        est_s += dur_ms / 1000.0
        if backend == "ksu-evdev":
            block.append(f"DRAG {x1} {y1} {x2} {y2} {dur_ms}")
        else:
            steps = max(4, dur_ms // 60)
            _emit_motion_drag(lines, x1, y1, x2, y2, width, height, steps=steps, step_sleep_s=max(0.03, dur_ms / (steps * 1000.0)))

    def emit_catch(x: int, y: int, dy: int, dur_ms: int) -> None:
        nonlocal est_s
        if abs(dy) < CATCH_DRAG_PX:
            raise ValueError(f"Catch |dy|={abs(dy)} must be >= {CATCH_DRAG_PX}")
        _assert_safe_point(x, y, width, height)
        _assert_safe_point(x, y + dy, width, height)
        est_s += dur_ms / 1000.0
        if backend == "ksu-evdev":
            block.append(f"CATCH {x} {y} {dy} {dur_ms}")
        else:
            lines.append(f"input motionevent DOWN {x} {y}")
            lines.append("sleep 0.05")
            lines.append(f"input motionevent MOVE {x} {y + dy}")
            lines.append("sleep 0.02")
            lines.append(f"input motionevent UP {x} {y + dy}")

    def emit_tap(x: int, y: int, dur_ms: int = 45, *, is_tab: bool = False) -> None:
        nonlocal est_s
        if is_tab:
            _assert_safe_tab_point(x, y, width, height, excluded_tab_rects)
        else:
            if not (int(width * 0.08) <= x <= int(width * 0.92)):
                raise ValueError(f"Card tap x={x} outside horizontal bounds")
            if not (y_top_min <= y <= int(round(height * SAFE_Y_MAX_R))):
                raise ValueError(f"Card tap y={y} outside safe vertical bounds")
        est_s += dur_ms / 1000.0 + 0.02
        if backend == "ksu-evdev":
            block.append(f"TAP {x} {y} {dur_ms}")
        else:
            lines.append(f"input tap {x} {y}")

    def emit_cmd(shell_cmd: str) -> None:
        nonlocal block
        if backend == "ksu-evdev" and block:
            _append_ksu_block(lines, block)
            block = []
        lines.append(shell_cmd)

    # 1. home_deep_scroll: 12 accelerating downward flings + 3 catches + 2 drags.
    emit_phase("home_deep_scroll")
    emit_sleep(500)
    home_durs = (90, 100, 85, 110, 95, 115, 88, 105, 92, 108, 98, 112)
    home_dists = (560, 740, 830, 620, 790, 520, 850, 680, 760, 600, 820, 720)
    home_pauses = (420, 480, 520, 390, 460, 550, 410, 500, 440, 530, 470, 430)
    catch_after = {1, 5, 9}
    drag_after = {3, 7}
    for i in range(12):
        sx, sy, ex, ey, dur = down_fling(i, home_durs, home_dists)
        emit_fling(sx, sy, ex, ey, dur)
        if i in catch_after:
            emit_sleep(160)
            emit_catch(x_mid, y_catch, -160, 120)
            emit_sleep(380)
        else:
            emit_sleep(home_pauses[i])
        if i in drag_after:
            emit_drag(x_mid, y_bot, x_mid, clamp_y(y_bot - 640), 320)
            emit_sleep(420)

    # 2. home_subtab_swipes: 4 fast horizontal flings + 3 downward flings each.
    emit_phase("home_subtab_swipes")
    sub_dirs = ((x_r, x_l), (x_r, x_l), (x_l, x_r), (x_l, x_r))
    for s_idx, (sx, ex) in enumerate(sub_dirs):
        emit_fling(sx, y_subtab, ex, y_subtab, 80)
        emit_sleep(700)
        for j in range(3):
            fx1, fy1, fx2, fy2, dur = down_fling(s_idx * 3 + j, (92, 102, 88), (640, 760, 700))
            emit_fling(fx1, fy1, fx2, fy2, dur)
            emit_sleep(480)

    # 3. bottom_tab_ranking: 8 deep downward flings + 3 horizontal sub-tab flings + catch.
    emit_phase("bottom_tab_ranking")
    emit_tap(tab_rank[0], tab_rank[1], is_tab=True)
    emit_sleep(1000)
    for i in range(8):
        fx1, fy1, fx2, fy2, dur = down_fling(i, (90, 104, 96, 112), (620, 780, 700, 840))
        emit_fling(fx1, fy1, fx2, fy2, dur)
        if i == 3:
            emit_sleep(160)
            emit_catch(x_mid, y_catch, -150, 115)
            emit_sleep(420)
        else:
            emit_sleep(480)
    for sx, ex in ((x_r, x_l), (x_r, x_l), (x_l, x_r)):
        emit_fling(sx, y_subtab, ex, y_subtab, 80)
        emit_sleep(650)

    # 4. bottom_tab_newworks: 6 deep downward flings (cold avatar walls).
    emit_phase("bottom_tab_newworks")
    emit_tap(tab_new[0], tab_new[1], is_tab=True)
    emit_sleep(1000)
    for i in range(6):
        fx1, fy1, fx2, fy2, dur = down_fling(i, (92, 105, 88, 110), (600, 760, 820, 680))
        emit_fling(fx1, fy1, fx2, fy2, dur)
        emit_sleep(500)

    # 5. detail_hero_and_pager: return to recommended, open 2 artworks.
    emit_mark("detail_return_home")
    emit_tap(tab_rec[0], tab_rec[1], is_tab=True)
    emit_sleep(900)
    detail_targets: list[tuple[str, Any]] = [("illust", iid) for iid in (illust_ids or [])[:2]]
    card_idx = 0
    while len(detail_targets) < 2:
        card = safe_cards[min(card_idx, len(safe_cards) - 1)]["center"]
        detail_targets.append(("card", (int(card[0]), int(card[1]))))
        card_idx += 1

    for d_idx, (t_kind, t_val) in enumerate(detail_targets, start=1):
        phase_name = f"detail_hero_and_pager_{d_idx}"
        emit_mark(phase_name)
        if t_kind == "illust":
            emit_cmd(
                f'am start -W -a android.intent.action.VIEW -d "parfait://illusts/{t_val}" {pkg} >/dev/null 2>&1 || true'
            )
        else:
            emit_tap(t_val[0], t_val[1])
        emit_sleep(1200)
        for j in range(4):
            fx1, fy1, fx2, fy2, dur = down_fling(j, (95, 105, 88, 110), (640, 780, 700, 820))
            emit_fling(fx1, fy1, fx2, fy2, dur)
            emit_sleep(480)
        for sx, ex in ((x_r, x_l), (x_r, x_l), (x_r, x_l), (x_l, x_r), (x_l, x_r)):
            emit_fling(sx, y_pager, ex, y_pager, 80, pager=True)
            emit_sleep(460)
        emit_cmd("input keyevent 4")
        emit_sleep(750)

    # 6. user_profile_wall (optional).
    for uid in user_ids or []:
        emit_mark(f"user_profile_wall_{uid}")
        emit_cmd(
            f'am start -W -a android.intent.action.VIEW -d "parfait://users/{uid}" {pkg} >/dev/null 2>&1 || true'
        )
        emit_sleep(1200)
        for j in range(6):
            fx1, fy1, fx2, fy2, dur = down_fling(j, (90, 102, 95, 110), (620, 770, 700, 820))
            emit_fling(fx1, fy1, fx2, fy2, dur)
            emit_sleep(480)
        emit_cmd("input keyevent 4")
        emit_sleep(750)

    # 7. home_recovery.
    emit_mark("home_recovery")
    activity = ACTIVITY if pkg == PKG else f"{pkg}/.MainActivity"
    emit_cmd(
        f'FOCUS=$(dumpsys window 2>/dev/null | grep -m1 "mCurrentFocus" || true)\n'
        f'case "$FOCUS" in\n'
        f'  *{pkg}*) ;;\n'
        f'  *) am start -W -n {activity} >/dev/null 2>&1 || true; sleep 0.40 ;;\n'
        f"esac"
    )
    emit_tap(tab_rec[0], tab_rec[1], is_tab=True)
    emit_sleep(400)
    emit_mark("replay_done")
    if backend == "ksu-evdev" and block:
        _append_ksu_block(lines, block)

    summary = {
        "scenario": "semantic",
        "backend": backend,
        "geometrySource": geo.get("source", "default"),
        "tabs": {k: v["center"] for k, v in tabs.items()},
        "detailTargets": [
            {"kind": k, "value": v if k == "illust" else list(v)}
            for k, v in detail_targets
        ],
    }
    return "\n".join(lines) + "\n", int(math.ceil(est_s + 4.0)), summary


def _build_selected_script(
    scenario: str,
    backend: str,
    *,
    width: int,
    height: int,
    rounds: int,
    touch_device: str,
    geometry: dict[str, Any] | None,
    touch_profile: dict[str, Any] | None,
    touch_profile_path: str | None,
    illust_ids: list[int],
    user_ids: list[int],
    allow_feed_tap: bool,
    max_pause_ms: int,
) -> tuple[str, int, dict[str, Any] | None, dict[str, Any] | None]:
    if scenario == "semantic":
        script, est_s, sem_meta = _build_semantic_gesture_script(
            width=width,
            height=height,
            backend=backend,
            touch_device=touch_device,
            geometry=geometry,
            illust_ids=illust_ids,
            user_ids=user_ids,
        )
        return script, est_s, None, sem_meta
    if scenario == "touch-profile":
        assert touch_profile is not None
        script, est_s, stats = build_profile_gesture_script(
            touch_profile,
            width=width,
            height=height,
            illust_ids=illust_ids,
            user_ids=user_ids,
            allow_feed_tap=allow_feed_tap,
            max_pause_ms=max_pause_ms,
            backend=backend,
            touch_device=touch_device,
        )
        return script, est_s, {"sourceFile": touch_profile_path, **stats}, None
    script, est_s = build_gesture_script(
        width=width,
        height=height,
        rounds=rounds,
        illust_ids=illust_ids,
        user_ids=user_ids,
        allow_feed_tap=allow_feed_tap,
    )
    return script, est_s, None, None


def run_replay(args: argparse.Namespace) -> dict[str, Any]:
    scenario, backend = _resolve_mode(args)
    illust_ids = _parse_int_ids(args.illust_ids, "--illust-ids")
    user_ids = _parse_int_ids(args.user_ids, "--user-ids")
    width, height = _parse_screen_size(args.screen_size)
    out_dir = Path(args.output_dir)
    touch_profile, touch_profile_path = _load_touch_profile(args.touch_profile)
    touch_device = args.touch_device or DEFAULT_TOUCH_DEVICE

    if args.dry_run:
        geometry = _default_home_geometry(width, height) if scenario == "semantic" else None
        script, est_s, touch_profile_meta, semantic_meta = _build_selected_script(
            scenario,
            backend,
            width=width,
            height=height,
            rounds=args.rounds,
            touch_device=touch_device,
            geometry=geometry,
            touch_profile=touch_profile,
            touch_profile_path=touch_profile_path,
            illust_ids=illust_ids,
            user_ids=user_ids,
            allow_feed_tap=args.allow_feed_tap,
            max_pause_ms=args.max_pause_ms,
        )
        pbtxt = build_perfetto_pbtxt(
            duration_ms=(est_s + 45) * 1000,
            profile_dart=args.profile_dart,
        )
        tp = find_trace_processor(args.trace_processor)
        print("=== DRY RUN (ZERO DEVICE COMMANDS EXECUTED) ===")
        print(
            f"Target pkg: {PKG} | Activity: {ACTIVITY} | Screen: {width}x{height} | "
            f"Scenario: {scenario} | Backend: {backend} | Est duration: {est_s}s"
        )
        print(f"Safe mode: strict read-only | allow_feed_tap={args.allow_feed_tap} | simpleperf={args.simpleperf}")
        if backend == "ksu-evdev":
            print(f"Touch injector: {LOCAL_TOUCH_SRC} -> {DEVICE_TOUCH_BIN} | device={touch_device}")
        if semantic_meta is not None:
            print(f"Semantic plan: {json.dumps(semantic_meta, ensure_ascii=False)}")
        if touch_profile_meta is not None:
            print(f"Touch profile: {json.dumps(touch_profile_meta, ensure_ascii=False)}")
        print(f"trace_processor_shell: {tp or 'NOT FOUND'}")
        print("\n--- Precondition & Boundary Commands ---")
        for c in (
            "adb shell dumpsys power  # verify awake",
            "adb shell dumpsys window # verify unlocked & mCurrentFocus on io.github.lopution.parfait",
            f"adb shell dumpsys battery # verify temp <= {MAX_BATTERY_TEMP_C}C",
            "adb shell dumpsys SurfaceFlinger --timestats -clear -enable",
            f"adb shell dumpsys meminfo {PKG}",
            "adb shell dumpsys oplusscreenmode",
            "adb shell dumpsys battery",
        ):
            print(" ", c)
        print("\n--- Perfetto Start Command ---")
        print(" ", render_perfetto_start_cmd())
        if args.simpleperf:
            print("\n--- Optional simpleperf Command ---")
            print(f"  adb shell /system/bin/simpleperf record -p <pid> -g -f 1000 --duration {est_s + 10} -o {DEVICE_SIMPLEPERF_PATH} &")
        print("\n--- Perfetto Config (pbtxt) ---")
        print(pbtxt.rstrip())
        print("\n--- On-Device Gesture Script ---")
        print(script.rstrip())
        print("\n--- Boundary Teardown Commands ---")
        for c in (
            "adb shell 'kill -TERM <PERFETTO_PID>'",
            f"adb pull {DEVICE_TRACE_PATH} {out_dir / (args.label + '.perfetto-trace')}",
            "adb shell dumpsys SurfaceFlinger --timestats -dump",
            "adb shell dumpsys SurfaceFlinger --timestats -disable",
            f"adb shell dumpsys meminfo {PKG}",
            "adb shell dumpsys oplusscreenmode",
            "adb shell dumpsys battery",
        ):
            print(" ", c)
        return {"dryRun": True, "scenario": scenario, "backend": backend, "estimatedDurationSec": est_s}

    if args.parse_only:
        trace_path = Path(args.parse_only)
        perfetto_summary = parse_perfetto_trace(trace_path, pkg=PKG, trace_processor=args.trace_processor)
        if args.phase_log:
            phase_lines = [
                ln for ln in Path(args.phase_log).read_text(encoding="utf-8").splitlines() if ln.strip()
            ]
            perfetto_summary["phaseAnalysis"] = analyze_phases_in_trace(
                trace_path, phase_lines, pkg=PKG, trace_processor=args.trace_processor
            )
        report = {
            "timestamp": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
            "label": args.label,
            "pkg": PKG,
            "perfetto": perfetto_summary,
        }
        out_dir.mkdir(parents=True, exist_ok=True)
        j_path = out_dir / f"{args.label}.json"
        m_path = out_dir / f"{args.label}.md"
        j_path.write_text(json.dumps(report, indent=2, ensure_ascii=False), encoding="utf-8")
        m_path.write_text(render_markdown(report), encoding="utf-8")
        print(f"[done] Parsed trace:\n  JSON: {j_path}\n  MD:   {m_path}", flush=True)
        return report

    out_dir.mkdir(parents=True, exist_ok=True)
    serial = args.serial
    width, height, batt_before, app_pid = _check_preconditions(serial)
    if backend == "ksu-evdev":
        ensure_touch_injector(serial)
        touch_device = detect_touch_device(serial, args.touch_device)
    geometry = discover_home_geometry(serial, width, height) if scenario == "semantic" else None
    script, est_s, touch_profile_meta, semantic_meta = _build_selected_script(
        scenario,
        backend,
        width=width,
        height=height,
        rounds=args.rounds,
        touch_device=touch_device,
        geometry=geometry,
        touch_profile=touch_profile,
        touch_profile_path=touch_profile_path,
        illust_ids=illust_ids,
        user_ids=user_ids,
        allow_feed_tap=args.allow_feed_tap,
        max_pause_ms=args.max_pause_ms,
    )
    pbtxt = build_perfetto_pbtxt(duration_ms=(est_s + 45) * 1000, profile_dart=args.profile_dart)

    with tempfile.TemporaryDirectory(prefix="parfait_replay_") as td:
        local_pbtxt = Path(td) / "config.pbtxt"
        local_script = Path(td) / "gestures.sh"
        local_pbtxt.write_text(pbtxt, encoding="utf-8")
        local_script.write_text(script, encoding="utf-8")
        _adb(["push", str(local_pbtxt), DEVICE_PBTXT_PATH], serial=serial, check=True)
        _adb(["push", str(local_script), DEVICE_SCRIPT_PATH], serial=serial, check=True)
        _adb(["shell", f"chmod 755 {shlex.quote(DEVICE_SCRIPT_PATH)}"], serial=serial, check=True)

    # Boundary-only baseline snapshots (ZERO polling during replay!)
    _adb(["shell", "dumpsys", "SurfaceFlinger", "--timestats", "-clear", "-enable"], serial=serial)
    mem_before = parse_meminfo(_adb(["shell", "dumpsys", "meminfo", PKG], serial=serial).stdout)
    screenmode_before = parse_oplusscreenmode(_adb(["shell", "dumpsys", "oplusscreenmode"], serial=serial).stdout)

    perfetto_pid = ""
    simpleperf_pid = ""
    local_trace = out_dir / f"{args.label}.perfetto-trace"
    try:
        if not args.no_perfetto:
            res = _adb(["shell", render_perfetto_start_cmd()], serial=serial, timeout=30.0)
            perfetto_pid = res.stdout.strip().splitlines()[-1].strip() if res.stdout.strip() else ""
        if args.simpleperf and app_pid is not None:
            sp_cmd = (
                f"/system/bin/simpleperf record -p {app_pid} -g -f 1000 "
                f"--duration {est_s + 10} -o {DEVICE_SIMPLEPERF_PATH} </dev/null >/dev/null 2>&1 & echo $!"
            )
            sp_res = _adb(["shell", sp_cmd], serial=serial, timeout=15.0)
            simpleperf_pid = sp_res.stdout.strip()

        t0 = time.monotonic()
        _adb(["shell", DEVICE_SCRIPT_PATH], serial=serial, timeout=max(120.0, est_s + 60.0))
        elapsed_s = round(time.monotonic() - t0, 2)
    finally:
        if simpleperf_pid.isdigit():
            _adb(["shell", f"kill -INT {simpleperf_pid} 2>/dev/null || true"], serial=serial)
            time.sleep(0.4)
        if perfetto_pid.isdigit():
            _adb(["shell", f"kill -TERM {perfetto_pid} 2>/dev/null || true"], serial=serial)
            time.sleep(0.8)

    # Boundary-only end snapshots
    sf_raw = _adb(["shell", "dumpsys", "SurfaceFlinger", "--timestats", "-dump"], serial=serial, timeout=20.0).stdout
    _adb(["shell", "dumpsys", "SurfaceFlinger", "--timestats", "-disable"], serial=serial)
    mem_after = parse_meminfo(_adb(["shell", "dumpsys", "meminfo", PKG], serial=serial).stdout)
    screenmode_after = parse_oplusscreenmode(_adb(["shell", "dumpsys", "oplusscreenmode"], serial=serial).stdout)
    batt_after = parse_battery(_adb(["shell", "dumpsys", "battery"], serial=serial).stdout)
    phase_log = _adb(
        ["shell", f"cat {DEVICE_PHASE_LOG} 2>/dev/null || su -c 'cat {DEVICE_PHASE_LOG}' 2>/dev/null || true"],
        serial=serial,
    ).stdout
    phase_lines = [ln for ln in phase_log.splitlines() if ln.strip()]

    perfetto_summary: dict[str, Any] = {}
    if not args.no_perfetto:
        pull = _adb(["pull", DEVICE_TRACE_PATH, str(local_trace)], serial=serial, timeout=120.0)
        if pull.returncode == 0 and local_trace.is_file():
            perfetto_summary = parse_perfetto_trace(local_trace, pkg=PKG, trace_processor=args.trace_processor)
            if phase_lines:
                perfetto_summary["phaseAnalysis"] = analyze_phases_in_trace(
                    local_trace, phase_lines, pkg=PKG, trace_processor=args.trace_processor
                )
        else:
            perfetto_summary = {"error": f"trace pull failed: {pull.stderr.strip()}"}

    if args.simpleperf and app_pid is not None:
        local_sp = out_dir / f"{args.label}.perf.data"
        _adb(["pull", DEVICE_SIMPLEPERF_PATH, str(local_sp)], serial=serial, timeout=120.0)

    report = {
        "timestamp": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
        "label": args.label,
        "pkg": PKG,
        "scenario": scenario,
        "backend": backend,
        "screen": f"{width}x{height}",
        "replayDurationSec": elapsed_s,
        "battery": {"before": batt_before, "after": batt_after},
        "meminfo": {"before": mem_before, "after": mem_after},
        "oplusScreenmode": {"before": screenmode_before, "after": screenmode_after},
        "surfaceFlingerTimestats": parse_sf_timestats(sf_raw, pkg=PKG),
        "perfetto": perfetto_summary,
        "phases": phase_lines,
    }
    if semantic_meta is not None:
        report["semantic"] = semantic_meta
    if geometry is not None:
        report["homeGeometry"] = geometry
    if touch_profile_meta is not None:
        report["touchProfile"] = touch_profile_meta
    j_path = out_dir / f"{args.label}.json"
    m_path = out_dir / f"{args.label}.md"
    j_path.write_text(json.dumps(report, indent=2, ensure_ascii=False), encoding="utf-8")
    m_path.write_text(render_markdown(report), encoding="utf-8")
    print(f"[done] Report saved:\n  JSON: {j_path}\n  MD:   {m_path}", flush=True)
    return report


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Read-only RMX5200 replay runner + offline Perfetto/SF parser")
    parser.add_argument("--label", default="real_replay", help="Report label")
    parser.add_argument("--serial", default=None, help="ADB device serial")
    parser.add_argument("--output-dir", default=str(DEFAULT_OUTPUT_DIR))
    parser.add_argument("--screen-size", default=f"{DEFAULT_SCREEN_W}x{DEFAULT_SCREEN_H}", help="Screen WxH for --dry-run")
    parser.add_argument(
        "--scenario",
        choices=("semantic", "quick", "touch-profile"),
        default=None,
        help="Replay scenario (default: touch-profile if --touch-profile set, else quick)",
    )
    parser.add_argument(
        "--backend",
        choices=("ksu-evdev", "cmd-input"),
        default=None,
        help="Touch injection backend (default: ksu-evdev for semantic, else cmd-input)",
    )
    parser.add_argument("--touch-device", default=None, help="Override evdev path (default: auto-detect, fallback /dev/input/event6)")
    parser.add_argument("--phase-log", default=None, help="Optional pulled phase log for --parse-only phase correlation")
    parser.add_argument("--rounds", type=int, default=2, help="Number of Home browsing rounds")
    parser.add_argument("--illust-ids", default="", help="Comma-separated public SFW illust IDs for parfait://illusts/<id>")
    parser.add_argument("--user-ids", default="", help="Comma-separated public user IDs for parfait://users/<id>")
    parser.add_argument("--allow-feed-tap", action="store_true", help="Opt-in safe left-edge tap (x=0.20W, y in [0.35H,0.45H])")
    parser.add_argument("--touch-profile", default=None, help="Compiled touch profile JSON from record_touch_profile.py")
    parser.add_argument(
        "--max-pause-ms",
        type=int,
        default=DEFAULT_MAX_PAUSE_MS,
        help="Cap pauses between replayed touch-profile gestures in ms (default: 2000)",
    )
    parser.add_argument("--simpleperf", action="store_true", help="Also capture simpleperf call-graph on <profileable>")
    parser.add_argument("--profile-dart", action="store_true", help="Note that target is --profile APK emitting Dart Timeline slices")
    parser.add_argument("--no-perfetto", action="store_true", help="Skip Perfetto recording (SF timestats + meminfo only)")
    parser.add_argument("--trace-processor", default=None, help="Explicit path to trace_processor_shell")
    parser.add_argument("--dry-run", action="store_true", help="Print commands and Perfetto config without touching device")
    parser.add_argument("--parse-only", default=None, metavar="TRACE_FILE", help="Parse an existing Perfetto trace offline")
    parser.add_argument("--compare", nargs=2, metavar=("BEFORE_JSON", "AFTER_JSON"), help="Diff two replay JSON reports")
    args = parser.parse_args(argv)
    if args.compare:
        print(compare_replay_reports(Path(args.compare[0]), Path(args.compare[1])))
        return 0
    run_replay(args)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
