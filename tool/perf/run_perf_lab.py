#!/usr/bin/env python3
"""Parfait --profile Performance Lab Orchestrator (Android KVM AVD, isolated port 5556).

Runs realistic stress CUJs, long-session drift, and worst-case Glass+A11y stress
matrices against a real compiled `--profile` AOT APK (`tool/perf/parfait_perf_main.dart`),
collects FrameTiming (Hitch Time Ratio ms/s, UI/Raster P50-P99/Max, Jitter,
Input-to-First-Frame), Layer-Tree structural bills, VM Service CPU & Timeline
profiles, and Android gfxinfo/Perfetto diagnostics.
"""

from __future__ import annotations

import argparse
import collections
import json
import math
import os
import re
import shutil
import socket
import statistics
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any

sys.path.insert(0, str(Path(__file__).resolve().parent))
from perf_server import PerfBrokerServer
from run_real_replay import (
    DEVICE_PBTXT_PATH,
    DEVICE_TRACE_PATH,
    build_perfetto_pbtxt,
    parse_oplusscreenmode,
    parse_perfetto_trace,
    parse_sf_timestats,
    render_perfetto_start_cmd,
)

def _resolve_sdk_bin(name: str, rel_subpath: str) -> str:
    found = shutil.which(name)
    if found:
        return found
    for env_key in ("ANDROID_HOME", "ANDROID_SDK_ROOT"):
        root = os.environ.get(env_key)
        if root:
            cand = Path(root) / rel_subpath
            if cand.is_file():
                return str(cand)
    return name


def _resolve_flutter_bin() -> str:
    found = shutil.which("flutter")
    if found:
        return found
    root = os.environ.get("FLUTTER_ROOT")
    if root:
        cand = Path(root) / "bin" / "flutter"
        if cand.is_file():
            return str(cand)
    return "flutter"


REPO_ROOT = Path(__file__).resolve().parents[2]
ARTIFACTS_DIR = REPO_ROOT / ".dart_tool" / "parfait_perf" / "reports"
ADB_BIN = _resolve_sdk_bin("adb", "platform-tools/adb")
EMULATOR_BIN = _resolve_sdk_bin("emulator", "emulator/emulator")
FLUTTER_BIN = _resolve_flutter_bin()
DEFAULT_AVD = "parfait_api35"
DEFAULT_PORT = 5556
ANDROID_PKG = "io.github.lopution.parfait.dev"
ANDROID_ACTIVITY = f"{ANDROID_PKG}/io.github.lopution.parfait.MainActivity"
APK_DIR = REPO_ROOT / "build" / "app" / "outputs" / "flutter-apk"
PROFILE_APK = APK_DIR / "app-github-profile.apk"
DEFAULT_BUDGETS_PATH = Path(__file__).resolve().parent / "structural_budgets.json"
AVD_4X_SIZE = "1440x3200"
AVD_4X_DENSITY = "640"
FIXED_BROKER_PORT = 18499
FIXED_BROKER_TOKEN = "parfait-perf-lab-local-loopback-token-0123456789"

_ENGINE_METRIC_PATTERNS: tuple[tuple[str, tuple[str, ...]], ...] = (
    ("saveLayer", ("saveLayer",)),
    ("glyphAtlas", ("CreateGlyphAtlas", "UpdateAtlasBitmap", "BulkUpdateAtlasBitmap")),
    ("bulkUpdateAtlasBitmap", ("BulkUpdateAtlasBitmap",)),
    ("createGlyphAtlas", ("CreateGlyphAtlas",)),
    ("sceneDisplayLag", ("SceneDisplayLag",)),
    ("semantics", ("SEMANTICS", "UpdateSemantics")),
    ("decompressTexture", ("DecompressTexture",)),
    ("uploadTextureToPrivate", ("UploadTextureToPrivate",)),
)


def _resolve_profile_apk(target_platform: str = "android-x64") -> Path:
    abi_name = {
        "android-arm64": "arm64-v8a",
        "android-arm": "armeabi-v7a",
        "android-x64": "x86_64",
    }.get(target_platform, "")
    candidates = []
    if abi_name:
        candidates.append(APK_DIR / f"app-{abi_name}-github-profile.apk")
    candidates.append(PROFILE_APK)
    existing = [p for p in candidates if p.is_file()]
    if existing:
        existing.sort(key=lambda p: p.stat().st_mtime, reverse=True)
        return existing[0]
    return candidates[0]


def _adb(args: list[str], *, serial: str, timeout: float = 30.0, check: bool = False) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [ADB_BIN, "-s", serial, *args],
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=timeout,
        check=check,
    )


def _find_free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return int(s.getsockname()[1])


def ensure_isolated_avd(avd_name: str, port: int, timeout: float = 90.0) -> tuple[str, subprocess.Popen[Any] | None]:
    serial = f"emulator-{port}"
    st = _adb(["get-state"], serial=serial, timeout=5.0)
    if st.returncode == 0 and st.stdout.strip() == "device":
        bc = _adb(["shell", "getprop", "sys.boot_completed"], serial=serial, timeout=5.0).stdout.strip()
        if bc == "1":
            print(f"[avd] Reusing already-running isolated AVD {serial}", flush=True)
            return serial, None

    log_path = Path(tempfile.gettempdir()) / f"parfait_perf_avd_{port}.log"
    with log_path.open("wb") as log_fp:
        proc = subprocess.Popen(
            [
                EMULATOR_BIN,
                "-avd", avd_name,
                "-port", str(port),
                "-no-window",
                "-no-audio",
                "-no-boot-anim",
                "-no-snapshot-save",
                "-gpu", "swiftshader_indirect",
                "-cores", "4",
                "-memory", "3072",
            ],
            stdin=subprocess.DEVNULL,
            stdout=log_fp,
            stderr=subprocess.STDOUT,
        )
    print(f"[avd] Booting {avd_name} headlessly on {serial} (pid={proc.pid})...", flush=True)
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            tail = log_path.read_text(errors="replace")[-1500:]
            raise RuntimeError(f"AVD {serial} exited prematurely ({proc.returncode}):\n{tail}")
        st = _adb(["get-state"], serial=serial, timeout=5.0)
        if st.returncode == 0 and st.stdout.strip() == "device":
            bc = _adb(["shell", "getprop", "sys.boot_completed"], serial=serial, timeout=5.0).stdout.strip()
            if bc == "1":
                _adb(["shell", "wm", "dismiss-keyguard"], serial=serial)
                _adb(["shell", "settings", "put", "system", "screen_off_timeout", "1800000"], serial=serial)
                _adb(["shell", "input", "keyevent", "82"], serial=serial)
                print(f"[avd] {serial} booted and ready.", flush=True)
                return serial, proc
        time.sleep(1.5)
    proc.terminate()
    raise TimeoutError(f"Timed out waiting for {serial} to boot")


def _target_platform_for_abi(abi: str) -> str:
    if abi.startswith("arm64"):
        return "android-arm64"
    if abi.startswith("armeabi"):
        return "android-arm"
    return "android-x64"


def _wrap_memory_scope(cmd: list[str], memory_max: str = "6G") -> list[str]:
    if shutil.which("systemd-run"):
        probe = subprocess.run(
            ["systemd-run", "--scope", "--quiet", "-p", f"MemoryMax={memory_max}", "true"],
            capture_output=True,
            check=False,
        )
        if probe.returncode == 0:
            return ["systemd-run", "--scope", "--quiet", "-p", f"MemoryMax={memory_max}", "-p", "MemorySwapMax=0", *cmd]
    return cmd


def apply_avd_4x_dpr(serial: str) -> None:
    print(f"[avd] Applying 4.0x DPR display profile ({AVD_4X_SIZE} @ {AVD_4X_DENSITY}dpi)...", flush=True)
    _adb(["shell", "wm", "size", AVD_4X_SIZE], serial=serial, check=True)
    _adb(["shell", "wm", "density", AVD_4X_DENSITY], serial=serial, check=True)


def reset_avd_display(serial: str) -> None:
    print("[avd] Resetting display size and density...", flush=True)
    _adb(["shell", "wm", "size", "reset"], serial=serial)
    _adb(["shell", "wm", "density", "reset"], serial=serial)


def _resolve_linux_profile_bin(machine: str | None = None) -> Path:
    raw = (machine or os.uname().machine).lower()
    arch = {
        "x86_64": "x64",
        "amd64": "x64",
        "aarch64": "arm64",
        "arm64": "arm64",
    }.get(raw, raw)
    return REPO_ROOT / "build" / "linux" / arch / "profile" / "bundle" / "parfait"


def _wait_for_linux_client(
    broker: Any,
    proc: subprocess.Popen[Any],
    log_path: Path,
    *,
    timeout: float = 60.0,
) -> str:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        rc = proc.poll()
        if rc is not None:
            tail = log_path.read_text(encoding="utf-8", errors="replace")[-2000:] if log_path.is_file() else ""
            raise RuntimeError(f"Linux profile binary exited prematurely (code={rc}):\n{tail}")
        try:
            return broker.wait_for_client(platform_prefix="linux", timeout=0.15)
        except TimeoutError:
            continue
    tail = log_path.read_text(encoding="utf-8", errors="replace")[-2000:] if log_path.is_file() else ""
    raise TimeoutError(f"Timed out waiting for Linux perf client after {timeout}s:\n{tail}")


def build_profile_linux(*, broker_port: int, token: str) -> Path:
    env = os.environ.copy()
    if "/" in FLUTTER_BIN:
        env["PATH"] = f"{Path(FLUTTER_BIN).parent}:{env.get('PATH', '')}"
    origin = f"http://127.0.0.1:{broker_port}"
    flutter_cmd = [
        FLUTTER_BIN,
        "build",
        "linux",
        "--profile",
        "-t", "tool/perf/parfait_perf_main.dart",
        "--dart-define=PARFAIT_DEV_PROFILE_NAME=perf_lab",
        "--dart-define=PARFAIT_DEV_SOURCE=loopback",
        f"--dart-define=PARFAIT_DEV_LOOPBACK_URL={origin}",
        f"--dart-define=PARFAIT_WORKBENCH_URL={origin}",
        f"--dart-define=PARFAIT_WORKBENCH_TOKEN={token}",
    ]
    cmd = _wrap_memory_scope(flutter_cmd, "6G")
    print(f"[build] Building Linux --profile bundle (parfait_perf_main.dart, origin={origin})...", flush=True)
    t0 = time.monotonic()
    res = subprocess.run(cmd, cwd=str(REPO_ROOT), env=env, capture_output=True, text=True, timeout=600.0)
    if res.returncode != 0:
        raise RuntimeError(f"Linux profile build failed:\n{res.stdout[-2000:]}\n{res.stderr[-2000:]}")
    bin_path = _resolve_linux_profile_bin()
    if not bin_path.is_file():
        raise RuntimeError(f"Linux profile binary not found after build: {bin_path}")
    print(f"[build] Linux profile binary built in {time.monotonic() - t0:.1f}s -> {bin_path}", flush=True)
    return bin_path


def load_structural_budgets(path: Path) -> dict[str, Any]:
    return json.loads(path.read_text(encoding="utf-8"))


def _resting_opacity_count(cuj: dict[str, Any]) -> int | None:
    resting = cuj.get("restingLayers")
    if isinstance(resting, dict) and isinstance(resting.get("opacity"), (int, float)):
        return int(resting["opacity"])
    owners_dump = cuj.get("restingLayerOwners")
    if isinstance(owners_dump, dict) and isinstance(owners_dump.get("owners"), list):
        return sum(1 for o in owners_dump["owners"] if isinstance(o, dict) and o.get("kind") == "OpacityLayer")
    return None


def evaluate_structural_budgets(report: dict[str, Any], budgets: dict[str, Any]) -> list[str]:
    """Check hardware-independent structural metrics against budgets.

    Returns human-readable violation strings (empty when passing). Skips keys
    listed in ``budgets['impeller_only']`` when ``report.get('renderer') == 'skia-linux'``.
    """
    cujs = report.get("cujs") or []
    if not cujs:
        return ["report contains 0 CUJs"]

    defaults = budgets.get("defaults") or {}
    overrides = budgets.get("cujs") or {}
    impeller_only = set(budgets.get("impeller_only") or ())
    renderer = str(report.get("renderer") or "")
    is_skia_linux = renderer == "skia-linux"
    if is_skia_linux and impeller_only:
        print(
            f"[budget] Notice: renderer=skia-linux — skipping Impeller-only metrics: {', '.join(sorted(impeller_only))}",
            flush=True,
        )

    failures: list[str] = []
    for cuj in cujs:
        name = str(cuj.get("cuj") or "unknown")
        effective = {**defaults, **(overrides.get(name) or {})}
        em = cuj.get("engineMetrics") or (cuj.get("vmProfile") or {}).get("engineMetrics") or {}
        layers = cuj.get("layers") or {}
        memory = cuj.get("memory") or {}

        def check_enabled(key: str) -> bool:
            return key in effective and not (is_skia_linux and key in impeller_only)

        if check_enabled("max_resting_opacity_layers"):
            limit = int(effective["max_resting_opacity_layers"])
            val = _resting_opacity_count(cuj)
            if val is None:
                failures.append(f"{name}: missing restingLayers.opacity (budget <= {limit})")
            elif val > limit:
                failures.append(f"{name}: resting_opacity_layers={val} > max_resting_opacity_layers={limit}")

        for budget_key, metric_key, display in (
            ("max_save_layer_events", "saveLayer", "saveLayer"),
            ("max_bulk_update_atlas_bitmap", "bulkUpdateAtlasBitmap", "BulkUpdateAtlasBitmap"),
            ("max_create_glyph_atlas", "createGlyphAtlas", "CreateGlyphAtlas"),
        ):
            if not check_enabled(budget_key):
                continue
            limit = int(effective[budget_key])
            entry = em.get(metric_key) if isinstance(em, dict) else None
            if not isinstance(entry, dict) or not isinstance(entry.get("count"), (int, float)):
                failures.append(f"{name}: missing engineMetrics.{metric_key}.count (budget <= {limit})")
            else:
                val = int(entry["count"])
                if val > limit:
                    failures.append(f"{name}: {display}={val} > {budget_key}={limit}")

        if check_enabled("max_dynamic_offscreen_frames"):
            limit = int(effective["max_dynamic_offscreen_frames"])
            raw_dyn = layers.get("dynamicOffscreenFrames") if isinstance(layers, dict) else None
            if not isinstance(raw_dyn, (int, float)):
                failures.append(f"{name}: missing layers.dynamicOffscreenFrames (budget <= {limit})")
            elif int(raw_dyn) > limit:
                failures.append(f"{name}: dynamicOffscreenFrames={int(raw_dyn)} > max_dynamic_offscreen_frames={limit}")

        if check_enabled("max_element_leak"):
            limit = int(effective["max_element_leak"])
            el_start = memory.get("elementsStart") if isinstance(memory, dict) else None
            el_end = memory.get("elementsEnd") if isinstance(memory, dict) else None
            if not isinstance(el_start, (int, float)) or not isinstance(el_end, (int, float)):
                failures.append(f"{name}: missing memory.elementsStart/elementsEnd (budget <= {limit})")
            else:
                leak = int(el_end) - int(el_start)
                if leak > limit:
                    failures.append(f"{name}: elementLeak={leak} > max_element_leak={limit}")

        if check_enabled("max_peak_image_cache_mb"):
            limit = float(effective["max_peak_image_cache_mb"])
            raw_bytes = memory.get("peakImageCacheBytes") if isinstance(memory, dict) else None
            raw_mb = memory.get("peakImageCacheMb") if isinstance(memory, dict) else None
            if isinstance(raw_bytes, (int, float)):
                peak_mb = float(raw_bytes) / (1024 * 1024)
            elif isinstance(raw_mb, (int, float)):
                peak_mb = float(raw_mb)
            else:
                peak_mb = None
            if peak_mb is None:
                failures.append(f"{name}: missing memory.peakImageCacheBytes/peakImageCacheMb (budget <= {limit})")
            elif peak_mb > limit:
                failures.append(f"{name}: peakImageCacheMb={peak_mb:.2f} > max_peak_image_cache_mb={limit}")

    return failures


def _print_budget_summary(report: dict[str, Any], budgets_path: Path, failures: list[str]) -> None:
    label = report.get("label", "unknown")
    renderer = report.get("renderer", "unknown")
    count = len(report.get("cujs") or [])
    if failures:
        print(f"\n[budget] FAIL ({label}, renderer={renderer}, cujs={count}, file={budgets_path}):", flush=True)
        for msg in failures:
            print(f"  - {msg}", flush=True)
    else:
        print(f"\n[budget] PASS ({label}, renderer={renderer}, cujs={count}, file={budgets_path})", flush=True)


def _android_ime_text(serial: str | None, platform: str, text: str) -> None:
    if platform == "android" and serial:
        _adb(["shell", "input", "text", text], serial=serial)
    else:
        print(f"[perf-lab] WARNING: IME text input skipped on platform={platform!r}", flush=True)


def _android_back(serial: str | None, platform: str) -> None:
    if platform == "android" and serial:
        _adb(["shell", "input", "keyevent", "4"], serial=serial)


def build_profile_apk(
    *,
    broker_port: int,
    token: str,
    target_platform: str = "android-x64",
    loopback_host: str = "10.0.2.2",
) -> Path:
    env = os.environ.copy()
    extra_dirs = [str(Path(p).parent) for p in (FLUTTER_BIN, ADB_BIN) if "/" in p]
    if extra_dirs:
        env["PATH"] = ":".join([*extra_dirs, env.get("PATH", "")])
    origin = f"http://{loopback_host}:{broker_port}"
    flutter_cmd = [
        FLUTTER_BIN,
        "build",
        "apk",
        "--profile",
        "--flavor", "github",
        "-t", "tool/perf/parfait_perf_main.dart",
        "--target-platform", target_platform,
        "--dart-define=PARFAIT_DEV_APP_ID=true",
        "--dart-define=PARFAIT_DEV_PROFILE_NAME=perf_lab",
        "--dart-define=PARFAIT_DEV_SOURCE=loopback",
        f"--dart-define=PARFAIT_DEV_LOOPBACK_URL={origin}",
        f"--dart-define=PARFAIT_WORKBENCH_URL={origin}",
        f"--dart-define=PARFAIT_WORKBENCH_TOKEN={token}",
    ]
    cmd = _wrap_memory_scope(flutter_cmd, "6G")
    print(f"[build] Building {target_platform} --profile APK (parfait_perf_main.dart, origin={origin})...", flush=True)
    t0 = time.monotonic()
    res = subprocess.run(cmd, cwd=str(REPO_ROOT), env=env, capture_output=True, text=True, timeout=600.0)
    if res.returncode != 0:
        raise RuntimeError(f"Profile APK build failed:\n{res.stdout[-2000:]}\n{res.stderr[-2000:]}")
    apk_path = _resolve_profile_apk(target_platform)
    print(f"[build] Profile APK built in {time.monotonic() - t0:.1f}s -> {apk_path}", flush=True)
    return apk_path


class VmServiceClient:
    """Minimal zero-dependency HTTP JSON-RPC client for Dart VM Service (--profile)."""

    def __init__(self, base_http_url: str) -> None:
        self.base = base_http_url.rstrip("/")
        self.isolate_id: str | None = None

    def call(self, method: str, params: dict[str, Any] | None = None, timeout: float = 15.0) -> dict[str, Any]:
        qs = urllib.parse.urlencode(params or {})
        url = f"{self.base}/{method}" + (f"?{qs}" if qs else "")
        req = urllib.request.Request(url, method="GET")
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            data = json.loads(resp.read().decode("utf-8"))
        if "error" in data:
            raise RuntimeError(f"VM Service {method} error: {data['error']}")
        return data.get("result") or {}

    def connect(self) -> bool:
        try:
            vm = self.call("getVM", timeout=6.0)
            isolates = vm.get("isolates") or []
            for iso in isolates:
                if "main" in str(iso.get("name", "")):
                    self.isolate_id = str(iso["id"])
                    break
            if self.isolate_id is None and isolates:
                self.isolate_id = str(isolates[0]["id"])
            # Enable Dart + Embedder + GC + Isolate timeline streams for deep root-cause attribution
            try:
                self.call("setVMTimelineFlags", {"recordedStreams": '["Dart","Embedder","GC","Isolate"]'})
            except Exception:
                pass
            return self.isolate_id is not None
        except Exception as exc:
            print(f"[vm] VM Service attach skipped: {exc}", flush=True)
            return False

    def clear_timeline(self) -> None:
        if not self.isolate_id:
            return
        try:
            self.call("clearVMTimeline", timeout=5.0)
        except Exception:
            pass

    def clear_cpu_samples(self) -> None:
        if not self.isolate_id:
            return
        try:
            self.call("clearCpuSamples", {"isolateId": self.isolate_id}, timeout=5.0)
        except Exception:
            pass

    def summarize_timeline_and_cpu(self) -> dict[str, Any]:
        out: dict[str, Any] = {"timelineTop": [], "cpuTop": [], "gcCount": 0, "gcTotalMs": 0.0}
        if not self.isolate_id:
            return out
        # 1. Timeline phase aggregation
        try:
            tl = self.call("getVMTimeline", timeout=20.0)
            events = tl.get("traceEvents") or []
            # Pair B/E events and collect X (complete) events
            stacks: dict[tuple[int, int, str], list[int]] = collections.defaultdict(list)
            durations: dict[str, list[float]] = collections.defaultdict(list)
            gc_durations: list[float] = []
            for ev in events:
                ph = ev.get("ph")
                name = str(ev.get("name") or "")
                cat = str(ev.get("cat") or "")
                ts = ev.get("ts")
                if not isinstance(ts, (int, float)):
                    continue
                if ph == "X" and isinstance(ev.get("dur"), (int, float)):
                    dur_ms = float(ev["dur"]) / 1000.0
                    durations[f"{cat}:{name}"].append(dur_ms)
                    if cat == "GC" or "GC" in name:
                        gc_durations.append(dur_ms)
                elif ph == "B":
                    key = (int(ev.get("pid") or 0), int(ev.get("tid") or 0), name)
                    stacks[key].append(int(ts))
                elif ph == "E":
                    key = (int(ev.get("pid") or 0), int(ev.get("tid") or 0), name)
                    if stacks[key]:
                        start_ts = stacks[key].pop()
                        dur_ms = (int(ts) - start_ts) / 1000.0
                        if 0 <= dur_ms < 60_000:
                            durations[f"{cat}:{name}"].append(dur_ms)
                            if cat == "GC" or "GC" in name:
                                gc_durations.append(dur_ms)

            rows = []
            for k, vals in durations.items():
                if k.startswith("Dart:CUJ:"):
                    continue
                vals.sort()
                tot = sum(vals)
                if tot < 1.0:
                    continue
                rows.append({
                    "event": k,
                    "count": len(vals),
                    "totalMs": round(tot, 2),
                    "p95Ms": round(_percentile(vals, 95), 2),
                    "maxMs": round(vals[-1], 2),
                })
            rows.sort(key=lambda r: r["totalMs"], reverse=True)
            out["timelineTop"] = rows[:35]
            out["gcCount"] = len(gc_durations)
            out["gcTotalMs"] = round(sum(gc_durations), 2)
            # Capture explicit engine/raster/a11y metrics BEFORE the totalMs/top-35 filter.
            engine_metrics: dict[str, dict[str, Any]] = {}
            for metric_key, tokens in _ENGINE_METRIC_PATTERNS:
                matched: list[float] = []
                for ev_key, vals in durations.items():
                    if any(tok in ev_key for tok in tokens):
                        matched.extend(vals)
                matched.sort()
                engine_metrics[metric_key] = {
                    "count": len(matched),
                    "totalMs": round(sum(matched), 2),
                    "p95Ms": round(_percentile(matched, 95), 2),
                    "maxMs": round(matched[-1], 2) if matched else 0.0,
                }
            out["engineMetrics"] = engine_metrics
        except Exception as exc:
            out["timelineError"] = str(exc)

        # 2. CPU Samples aggregation (exclusive + inclusive hot functions)
        try:
            now_us = int((self.call("getVMTimelineMicros", timeout=5.0)).get("timestamp") or 0)
            origin_us = max(0, now_us - 30_000_000)
            cpu = self.call(
                "getCpuSamples",
                {"isolateId": self.isolate_id, "timeOriginMicros": origin_us, "timeExtentMicros": 30_000_000},
                timeout=20.0,
            )
            funcs = cpu.get("functions") or []
            samples = cpu.get("samples") or []
            total_samples = len(samples)
            if total_samples > 0 and funcs:
                excl: collections.Counter[int] = collections.Counter()
                incl: collections.Counter[int] = collections.Counter()
                for s in samples:
                    stack = s.get("stack") or []
                    if not stack:
                        continue
                    excl[int(stack[0])] += 1
                    for fid in set(int(x) for x in stack):
                        incl[fid] += 1
                top_funcs = []
                for fid, cnt in excl.most_common(25):
                    f = funcs[fid] if 0 <= fid < len(funcs) else {}
                    fn_obj = f.get("function") or {}
                    name = str(fn_obj.get("name") or f.get("name") or "?")
                    owner = fn_obj.get("owner") or {}
                    owner_name = str(owner.get("name") or "")
                    loc = fn_obj.get("location") or {}
                    script = (loc.get("script") or {}).get("uri") or ""
                    top_funcs.append({
                        "fn": f"{owner_name}.{name}" if owner_name else name,
                        "script": str(script).replace("package:parfait/", ""),
                        "exclPct": round(cnt * 100.0 / total_samples, 2),
                        "inclPct": round(incl[fid] * 100.0 / total_samples, 2),
                        "samples": cnt,
                    })
                out["cpuSampleCount"] = total_samples
                out["cpuTop"] = top_funcs[:20]
        except Exception as exc:
            out["cpuError"] = str(exc)
        return out


def _run_diagnose_suite(
    args: argparse.Namespace,
    srv: PerfBrokerServer,
    cid: str,
    vm: VmServiceClient | None,
    serial: str | None,
    k_cpu: float,
    cmd: Any,
    *,
    platform: str = "android",
) -> dict[str, Any]:
    """Deep per-Widget Build / per-RenderObject Layout+Paint / CPU / Layer owner attribution."""
    print("[diag] Running deep attribution pass (CPU profiler + per-Widget/RO timeline + Layer owners)...", flush=True)
    diag: dict[str, Any] = {"layerOwners": {}, "profiles": {}}

    # 1. Feed scroll diagnosis
    cmd("navigate", {"path": "/recommended"})
    time.sleep(0.8)
    diag["layerOwners"]["recommended"] = cmd("dumpLayerOwners")
    cmd("setProfileFlags", {"builds": True, "layouts": True, "paints": True})
    diag["profiles"]["feed_scroll"] = run_cuj(srv, cid, vm, serial, "diag_feed_scroll", k_cpu, lambda: (
        cmd("injectGesture", {"kind": "slow_thumb_drag", "durationMs": 700, "seed": 2}),
        cmd("injectGesture", {"kind": "diagonal_fling", "up": True, "durationMs": 145, "seed": 11}),
        time.sleep(0.4),
        cmd("injectGesture", {"kind": "diagonal_fling", "up": True, "durationMs": 145, "seed": 12}),
        time.sleep(0.4),
    ), platform=platform)
    cmd("setProfileFlags", {"builds": False, "layouts": False, "paints": False})

    # 2. Detail + Pager diagnosis
    card = cmd("findCard", {"index": 0})
    if card.get("found"):
        cmd("injectGesture", {"kind": "tap", "x": card["x"], "y": card["y"]})
    else:
        cmd("navigate", {"path": "/recommended/illust/900001", "push": True})
    time.sleep(0.9)
    diag["layerOwners"]["detail"] = cmd("dumpLayerOwners")
    cmd("setProfileFlags", {"builds": True, "layouts": True, "paints": True})
    diag["profiles"]["detail_pager"] = run_cuj(srv, cid, vm, serial, "diag_detail_pager", k_cpu, lambda: (
        cmd("injectGesture", {"kind": "slow_thumb_drag", "durationMs": 600, "seed": 51}),
        cmd("injectGesture", {"kind": "horizontal_swipe", "left": True, "durationMs": 200}),
        time.sleep(0.6),
        cmd("injectGesture", {"kind": "horizontal_swipe", "left": True, "durationMs": 200}),
        time.sleep(0.6),
    ), platform=platform)
    cmd("setProfileFlags", {"builds": False, "layouts": False, "paints": False})
    cmd("pop")
    time.sleep(0.4)

    # 3. Branch switch diagnosis (the 221ms spike!)
    cmd("setProfileFlags", {"builds": True, "layouts": True, "paints": True})
    diag["profiles"]["branch_switch"] = run_cuj(srv, cid, vm, serial, "diag_branch_switch", k_cpu, lambda: (
        cmd("navigate", {"path": "/ranking"}),
        time.sleep(0.45),
        cmd("navigate", {"path": "/new"}),
        time.sleep(0.45),
        cmd("navigate", {"path": "/search"}),
        time.sleep(0.45),
        cmd("navigate", {"path": "/settings"}),
        time.sleep(0.45),
        cmd("navigate", {"path": "/recommended"}),
        time.sleep(0.45),
    ), platform=platform)
    cmd("setProfileFlags", {"builds": False, "layouts": False, "paints": False})
    diag["layerOwners"]["settings_or_recommended"] = cmd("dumpLayerOwners")

    # 4. Author Profile nested scroll diagnosis (24ms P95 layout!)
    cmd("navigate", {"path": "/recommended/user/910001", "push": True})
    time.sleep(0.8)
    diag["layerOwners"]["profile"] = cmd("dumpLayerOwners")
    cmd("setProfileFlags", {"builds": True, "layouts": True, "paints": True})
    diag["profiles"]["profile_scroll"] = run_cuj(srv, cid, vm, serial, "diag_profile_scroll", k_cpu, lambda: (
        cmd("injectGesture", {"kind": "slow_thumb_drag", "durationMs": 800, "seed": 81}),
        cmd("injectGesture", {"kind": "diagonal_fling", "up": True, "durationMs": 150, "seed": 82}),
        time.sleep(0.4),
        cmd("injectGesture", {"kind": "horizontal_swipe", "left": True, "durationMs": 200}),
        time.sleep(0.4),
    ), platform=platform)
    cmd("setProfileFlags", {"builds": False, "layouts": False, "paints": False})

    out_path = ARTIFACTS_DIR / f"{args.label}_diagnose.json"
    out_path.write_text(json.dumps(diag, indent=2, ensure_ascii=False), encoding="utf-8")
    print(f"[diag] Deep diagnostic report written to {out_path}", flush=True)
    return diag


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


def analyze_cuj_result(
    raw: dict[str, Any],
    *,
    k_cpu: float,
    real_device: bool = False,
    platform: str = "android",
) -> dict[str, Any]:
    frames = raw.get("frames") or []
    dur_ms = max(1.0, float(raw.get("durationMs") or 1.0))
    dur_s = dur_ms / 1000.0
    builds = sorted(f["b"] / 1000.0 for f in frames)
    rasters = sorted(f["r"] / 1000.0 for f in frames)
    totals = sorted(f["t"] / 1000.0 for f in frames)
    input_ms = sorted(u / 1000.0 for u in (raw.get("inputLatenciesUs") or []))
    start_env = raw.get("startEnv") or {}
    end_env = raw.get("endEnv") or {}
    start_img_bytes = int(start_env.get("imageCacheBytes") or 0)
    end_img_bytes = int(end_env.get("imageCacheBytes") or 0)
    raw_peak_bytes = raw.get("peakImageCacheBytes")
    peak_img_bytes = (
        int(raw_peak_bytes)
        if isinstance(raw_peak_bytes, (int, float))
        else max(start_img_bytes, end_img_bytes)
    )
    start_live = int(start_env.get("liveImages") or 0)
    end_live = int(end_env.get("liveImages") or 0)
    raw_peak_live = raw.get("peakLiveImageCount")
    peak_live = (
        int(raw_peak_live)
        if isinstance(raw_peak_live, (int, float))
        else max(start_live, end_live)
    )

    # Estimate mainstream 120Hz phone UI build time by scaling AVD CPU build times by k_cpu.
    est_phone_builds = [b * k_cpu for b in builds]

    # Apple Hitch Time Ratio (ms/s): sum of overtime past frame budget divided by duration_sec.
    def hitch_stats(vals_ms: list[float], budget_ms: float) -> dict[str, Any]:
        hitch_total = 0.0
        jank_count = 0
        severe_count = 0
        frozen_count = 0
        cur_streak = 0
        max_streak = 0
        for v in vals_ms:
            if v > budget_ms:
                hitch_total += (v - budget_ms)
                jank_count += 1
                cur_streak += 1
                if cur_streak > max_streak:
                    max_streak = cur_streak
            else:
                cur_streak = 0
            if v > budget_ms * 2.0:
                severe_count += 1
            if v > 700.0:
                frozen_count += 1
        return {
            "hitchMsPerSec": round(hitch_total / dur_s, 2),
            "jankFrames": jank_count,
            "jankPct": round(jank_count * 100.0 / max(1, len(vals_ms)), 2),
            "severeFrames": severe_count,
            "frozenFrames": frozen_count,
            "maxConsecutiveJank": max_streak,
        }

    # Unsorted chronological frame-to-frame delta jitter (ms) on vsync intervals
    vsync_starts = [f["s"] for f in frames if f.get("s", 0) > 0]
    intervals = [
        (vsync_starts[i] - vsync_starts[i - 1]) / 1000.0
        for i in range(1, len(vsync_starts))
        if 0 < (vsync_starts[i] - vsync_starts[i - 1]) < 500_000
    ]
    jitter_ms = round(statistics.pstdev(intervals), 2) if len(intervals) >= 2 else 0.0

    # Preserve chronological order for consecutive jank streaks
    chrono_builds = [f["b"] / 1000.0 for f in frames]
    chrono_est_phone_builds = [b * k_cpu for b in chrono_builds]
    chrono_rasters = [f["r"] / 1000.0 for f in frames]

    # Worst 5 UI build frames
    worst_ui = sorted(
        (
            {
                "frameIdx": idx,
                "buildMs": round(f["b"] / 1000.0, 2),
                "estPhoneBuildMs": round((f["b"] / 1000.0) * k_cpu, 2),
                "rasterMs": round(f["r"] / 1000.0, 2),
                "totalMs": round(f["t"] / 1000.0, 2),
            }
            for idx, f in enumerate(frames)
        ),
        key=lambda item: item["buildMs"],
        reverse=True,
    )[:5]

    return {
        "cuj": raw.get("cuj"),
        "durationMs": round(dur_ms, 1),
        "frameCount": len(frames),
        "uiBuildMs": {
            "p50": round(_percentile(builds, 50), 2),
            "p90": round(_percentile(builds, 90), 2),
            "p95": round(_percentile(builds, 95), 2),
            "p99": round(_percentile(builds, 99), 2),
            "max": round(builds[-1], 2) if builds else 0.0,
        },
        "estMainstreamPhoneUiMs": {
            "kCpu": round(k_cpu, 2),
            "p50": round(_percentile(est_phone_builds, 50), 2),
            "p95": round(_percentile(est_phone_builds, 95), 2),
            "p99": round(_percentile(est_phone_builds, 99), 2),
            "max": round(est_phone_builds[-1], 2) if est_phone_builds else 0.0,
            "hitch120Hz": hitch_stats(chrono_est_phone_builds, 8.33),
            "hitch60Hz": hitch_stats(chrono_est_phone_builds, 16.67),
        },
        "avdRawUiHitch120Hz": hitch_stats(chrono_builds, 8.33),
        "rasterMs": {
            "p50": round(_percentile(rasters, 50), 2),
            "p95": round(_percentile(rasters, 95), 2),
            "p99": round(_percentile(rasters, 99), 2),
            "max": round(rasters[-1], 2) if rasters else 0.0,
            "note": (
                "Linux desktop Skia raster — ignore wall-clock timings; use structural budgets"
                if platform == "linux"
                else (
                    "Real hardware GPU Impeller Vulkan raster"
                    if real_device
                    else "SwiftShader Vulkan CPU raster — use for relative A/B regression + structural layer bill"
                )
            ),
            "hitch120Hz": hitch_stats(chrono_rasters, 8.33),
            "hitch60Hz": hitch_stats(chrono_rasters, 16.67),
        },
        "totalSpanMs": {
            "p50": round(_percentile(totals, 50), 2),
            "p95": round(_percentile(totals, 95), 2),
            "p99": round(_percentile(totals, 99), 2),
            "max": round(totals[-1], 2) if totals else 0.0,
        },
        "frameIntervalJitterMs": jitter_ms,
        "inputToFirstFrameMs": {
            "samples": len(input_ms),
            "p50": round(_percentile(input_ms, 50), 2),
            "p95": round(_percentile(input_ms, 95), 2),
            "max": round(input_ms[-1], 2) if input_ms else 0.0,
        },
        "layers": {
            "samples": raw.get("layerSamples", 0),
            "peak": raw.get("layerPeak") or {},
            "avg": {k: round(float(v), 2) for k, v in (raw.get("layerAvg") or {}).items()},
            "dynamicOffscreenFrames": raw.get("dynamicOffscreenFrames", 0),
        },
        "memory": {
            "rssStartMb": round(((start_env).get("rssBytes") or 0) / (1024 * 1024), 1),
            "rssEndMb": round(((end_env).get("rssBytes") or 0) / (1024 * 1024), 1),
            "imageCacheStartMb": round(start_img_bytes / (1024 * 1024), 2),
            "imageCacheEndMb": round(end_img_bytes / (1024 * 1024), 2),
            "peakImageCacheBytes": peak_img_bytes,
            "peakImageCacheMb": round(peak_img_bytes / (1024 * 1024), 2),
            "peakLiveImageCount": peak_live,
            "elementsStart": int(start_env.get("elements") or 0),
            "elementsEnd": int(end_env.get("elements") or 0),
            "errorsEnd": int(end_env.get("errorCount") or 0),
        },
        "worstUiFrames": worst_ui,
    }


def _gfxinfo_summary(serial: str) -> dict[str, Any]:
    out = _adb(["shell", "dumpsys", "gfxinfo", ANDROID_PKG], serial=serial, timeout=10.0).stdout
    res: dict[str, Any] = {}
    for pat, key in [
        (r"Total frames rendered:\s*(\d+)", "totalFrames"),
        (r"Janky frames:\s*(\d+)\s*\(([\d.]+)%\)", "jankyFrames"),
        (r"50th percentile:\s*(\d+)ms", "p50Ms"),
        (r"90th percentile:\s*(\d+)ms", "p90Ms"),
        (r"95th percentile:\s*(\d+)ms", "p95Ms"),
        (r"99th percentile:\s*(\d+)ms", "p99Ms"),
    ]:
        m = re.search(pat, out)
        if m:
            res[key] = int(m.group(1))
            if key == "jankyFrames" and m.lastindex and m.lastindex >= 2:
                res["jankyPct"] = float(m.group(2))
    return res


def run_cuj(
    broker: PerfBrokerServer,
    cid: str,
    vm: VmServiceClient | None,
    serial: str | None,
    name: str,
    k_cpu: float,
    action: Any,
    real_device: bool = False,
    *,
    platform: str = "android",
) -> dict[str, Any]:
    print(f"  -> Running {name} ...", flush=True)
    if platform == "android" and serial:
        _adb(["shell", "dumpsys", "gfxinfo", ANDROID_PKG, "reset"], serial=serial)
    if vm:
        vm.clear_timeline()
        vm.clear_cpu_samples()
    start_meta = broker.broker.send_command(cid, "perfStart", {"cuj": name})
    start_errs = int(((start_meta.get("startEnv") or {}).get("errorCount")) or 0)
    try:
        action()
    finally:
        raw = broker.broker.send_command(cid, "perfStop", {})
    real = platform == "android" and bool(serial) and (real_device or not serial.startswith("emulator-"))
    summary = analyze_cuj_result(raw, k_cpu=k_cpu, real_device=real, platform=platform)
    try:
        owners_dump = broker.broker.send_command(cid, "dumpLayerOwners", {})
        owners_list = owners_dump.get("owners") or []
        summary["restingLayerOwners"] = owners_dump
        tree_resting = owners_dump.get("restingLayers")
        if isinstance(tree_resting, dict) and isinstance(tree_resting.get("opacity"), (int, float)):
            # Prefer the direct view.layer tree walk so LayerHandle<OpacityLayer>
            # fields (where RenderObject.layer is null) are always counted.
            summary["restingLayers"] = {k: int(v) for k, v in tree_resting.items() if isinstance(v, (int, float))}
        else:
            resting_counts = collections.Counter(str(o.get("kind") or "") for o in owners_list if isinstance(o, dict))
            summary["restingLayers"] = {
                "opacity": resting_counts.get("OpacityLayer", 0),
                "backdrop": resting_counts.get("BackdropFilterLayer", 0),
                "shaderMask": resting_counts.get("ShaderMaskLayer", 0),
                "clipPath": resting_counts.get("ClipPathLayer", 0),
                "colorFilter": resting_counts.get("ColorFilterLayer", 0),
                "imageFilter": resting_counts.get("ImageFilterLayer", 0),
                "total": len(owners_list),
            }
    except Exception as exc:
        print(f"     [warn] dumpLayerOwners failed: {exc}", flush=True)
    if summary["memory"]["errorsEnd"] > start_errs:
        try:
            err_dump = broker.broker.send_command(cid, "recentErrors", {})
            summary["recentErrors"] = err_dump.get("errors") or []
            print(f"     [warn] new runtime errors: {summary['recentErrors']}", flush=True)
        except Exception:
            pass
    summary["androidGfxinfo"] = _gfxinfo_summary(serial) if (platform == "android" and serial) else {}
    if vm:
        summary["vmProfile"] = vm.summarize_timeline_and_cpu()
        summary["engineMetrics"] = (summary["vmProfile"] or {}).get("engineMetrics") or {}
    est = summary["estMainstreamPhoneUiMs"]
    ly = summary["layers"]["peak"]
    rest = summary.get("restingLayers") or {}
    mem = summary["memory"]
    print(
        f"     frames={summary['frameCount']} "
        f"ui(raw P95={summary['uiBuildMs']['p95']}ms max={summary['uiBuildMs']['max']}ms | "
        f"est120Hz P95={est['p95']}ms max={est['max']}ms hitch={est['hitch120Hz']['hitchMsPerSec']}ms/s) "
        f"raster(P95={summary['rasterMs']['p95']}ms) "
        f"inLat(P95={summary['inputToFirstFrameMs']['p95']}ms) "
        f"layers(op={ly.get('opacity',0)} bf={ly.get('backdrop',0)} sm={ly.get('shaderMask',0)} cp={ly.get('clipPath',0)} "
        f"dyn={summary['layers']['dynamicOffscreenFrames']} restOp={rest.get('opacity', '?')}) "
        f"imgPeak={mem['peakImageCacheMb']}MB elDelta={mem['elementsEnd'] - mem['elementsStart']:+d}",
        flush=True,
    )
    return summary


def _matrix_settings(matrix: str) -> dict[str, Any]:
    if matrix == "realistic":
        return {"glassMode": "standard", "accessibilitySemantics": True}
    return {"glassMode": "none", "accessibilitySemantics": False}


def run_suite(args: argparse.Namespace) -> dict[str, Any]:
    ARTIFACTS_DIR.mkdir(parents=True, exist_ok=True)
    platform = getattr(args, "platform", "android")
    avd_4x_dpr = bool(getattr(args, "avd_4x_dpr", False))
    active_matrix = getattr(args, "active_matrix", args.matrix)
    if active_matrix == "both":
        active_matrix = "realistic"
    base_cfg = _matrix_settings(active_matrix)
    real_device = False
    serial: str | None = None
    avd_proc: subprocess.Popen[Any] | None = None
    linux_proc: subprocess.Popen[Any] | None = None
    linux_dev_root: Path | None = None
    linux_log_path: Path | None = None
    display_overridden = False
    if platform == "linux":
        device_model = "linux-desktop"
        device_soc = "host"
        device_abi = os.uname().machine
        renderer = "skia-linux"
        serial = "linux-local"
    elif args.serial:
        serial = args.serial
        st = _adb(["get-state"], serial=serial, timeout=10.0)
        if st.returncode != 0 or st.stdout.strip() != "device":
            raise RuntimeError(f"Target ADB device not ready: {serial} ({st.stdout.strip()} {st.stderr.strip()})")
        device_abi = _adb(["shell", "getprop", "ro.product.cpu.abi"], serial=serial).stdout.strip() or "arm64-v8a"
        device_model = _adb(["shell", "getprop", "ro.product.model"], serial=serial).stdout.strip() or serial
        device_soc = _adb(["shell", "getprop", "ro.soc.model"], serial=serial).stdout.strip() or "unknown"
        real_device = not serial.startswith("emulator-")
        renderer = "impeller-android"
        print(f"[device] Targeting {'real device' if real_device else 'emulator'} {serial} ({device_model}, SoC={device_soc}, abi={device_abi})", flush=True)
    else:
        serial, avd_proc = ensure_isolated_avd(args.avd, args.avd_port)
        device_model = args.avd
        device_soc = "avd"
        device_abi = "x86_64"
        renderer = "impeller-android"
    target_platform = _target_platform_for_abi(device_abi)
    loopback_host = "127.0.0.1" if (real_device or platform == "linux") else "10.0.2.2"
    vm_fwd_port: int | None = None
    reverse_active = False
    perfetto_pid = ""
    sf_timestats_summary: dict[str, Any] = {}
    oplus_screenmode_summary: dict[str, Any] = {}
    perfetto_summary: dict[str, Any] = {}
    try:
        if platform == "android" and avd_4x_dpr and serial:
            if real_device:
                raise RuntimeError(
                    f"--avd-4x-dpr is restricted to Android emulators (AVDs); refusing to override display on physical device {serial}"
                )
            display_overridden = True
            apply_avd_4x_dpr(serial)

        broker_port = 0 if platform == "linux" else FIXED_BROKER_PORT
        bin_path: Path | None = None
        if platform == "linux":
            bin_path = _resolve_linux_profile_bin(device_abi)
            if not args.no_build or not bin_path.is_file():
                bin_path = build_profile_linux(broker_port=FIXED_BROKER_PORT, token=FIXED_BROKER_TOKEN)
        else:
            assert serial is not None
            apk_path = _resolve_profile_apk(target_platform)
            if not args.no_build or not apk_path.is_file():
                apk_path = build_profile_apk(
                    broker_port=FIXED_BROKER_PORT,
                    token=FIXED_BROKER_TOKEN,
                    target_platform=target_platform,
                    loopback_host=loopback_host,
                )
            inst = _adb(["install", "-r", "-d", str(apk_path)], serial=serial, timeout=120.0)
            if inst.returncode != 0:
                raise RuntimeError(f"adb install failed: {inst.stdout}\n{inst.stderr}")
            if real_device:
                _adb(["reverse", f"tcp:{FIXED_BROKER_PORT}", f"tcp:{FIXED_BROKER_PORT}"], serial=serial, check=True)
                reverse_active = True

        with PerfBrokerServer(
            port=broker_port,
            network_profile=args.network_profile,
            token=FIXED_BROKER_TOKEN,
        ) as srv:
            print(f"[broker] Stress gateway ready on 127.0.0.1:{srv.port} (profile={args.network_profile})", flush=True)

            if platform == "linux":
                linux_dev_root = Path(tempfile.mkdtemp(prefix="parfait_perf_linux_"))
                linux_log_path = ARTIFACTS_DIR / f"{args.label}_linux.log"
                origin = f"http://127.0.0.1:{srv.port}"
                proc_env = os.environ.copy()
                proc_env.update({
                    "PARFAIT_DEV_ROOT": str(linux_dev_root),
                    "PARFAIT_DEV_PROFILE_NAME": "perf_lab",
                    "PARFAIT_DEV_SOURCE": "loopback",
                    "PARFAIT_DEV_LOOPBACK_URL": origin,
                    "PARFAIT_WORKBENCH_URL": origin,
                    "PARFAIT_WORKBENCH_TOKEN": srv.token,
                })
                assert bin_path is not None
                with linux_log_path.open("wb") as log_fp:
                    linux_proc = subprocess.Popen(
                        [str(bin_path)],
                        cwd=str(REPO_ROOT),
                        env=proc_env,
                        stdin=subprocess.DEVNULL,
                        stdout=log_fp,
                        stderr=subprocess.STDOUT,
                    )
                print(f"[app] Launched Linux profile binary (pid={linux_proc.pid}, log={linux_log_path})", flush=True)
                cid = _wait_for_linux_client(srv.broker, linux_proc, linux_log_path, timeout=60.0)
            else:
                assert serial is not None
                _adb(["shell", "am", "force-stop", ANDROID_PKG], serial=serial)
                _adb(["shell", "pm", "clear", ANDROID_PKG], serial=serial)
                start_cmd = ["shell", "am", "start", "-n", ANDROID_ACTIVITY]
                if args.diagnose:
                    start_cmd.extend(["--ez", "enable-dart-profiling", "true"])
                _adb(start_cmd, serial=serial, check=True)
                cid = srv.broker.wait_for_client(platform_prefix="android", timeout=60.0)
            print(f"[app] Connected perf client: {cid}", flush=True)

            # Attach VM Service for --profile CPU + Timeline root-cause extraction
            vm: VmServiceClient | None = None
            vm_info = srv.broker.send_command(cid, "getVmInfo", {})
            raw_uri = vm_info.get("serverUri")
            if isinstance(raw_uri, str) and raw_uri:
                parsed = urllib.parse.urlsplit(raw_uri)
                if parsed.port:
                    if platform == "linux":
                        local_vm_url = f"http://127.0.0.1:{parsed.port}{parsed.path}"
                    else:
                        assert serial is not None
                        vm_fwd_port = _find_free_port()
                        _adb(["forward", f"tcp:{vm_fwd_port}", f"tcp:{parsed.port}"], serial=serial)
                        local_vm_url = f"http://127.0.0.1:{vm_fwd_port}{parsed.path}"
                    client = VmServiceClient(local_vm_url)
                    if client.connect():
                        vm = client
                        print(f"[vm] Attached Dart VM Service at {local_vm_url}", flush=True)

            # Step 0: Sign in + seed 400 SQLite history records (mutes auto-import 150 tags + 50 users)
            srv.broker.send_command(cid, "loopbackSignIn", {})
            time.sleep(1.5)
            seed_res = srv.broker.send_command(cid, "seedHistory", {"count": 400}, timeout=60.0)
            print(f"[seed] Seeded {seed_res.get('seeded')} SQLite history rows in {seed_res.get('elapsedMs')}ms", flush=True)

            # Step 1: Deterministic CPU speed calibration (3 runs, take median)
            cal_runs = [srv.broker.send_command(cid, "calibrateCpu", {}) for _ in range(3)]
            med_total = statistics.median(float(r["totalMs"]) for r in cal_runs)
            med_json = statistics.median(float(r["jsonMs"]) for r in cal_runs)
            med_layout = statistics.median(float(r["layoutMs"]) for r in cal_runs)
            med_img = statistics.median(float(r["imgMs"]) for r in cal_runs)
            # Reference mainstream 2026 mid-high phone (Snapdragon 7+ Gen 3 / 8s Gen 3 / Dimensity 8300)
            # conservative single-thread Dart AOT target (~95ms for 25x60-illust JSON + 120 CJK layouts + 800x800 upload).
            ref_mainstream_ms = 95.0
            k_cpu = 1.0 if real_device else max(1.0, min(4.0, ref_mainstream_ms / max(10.0, med_total)))
            print(
                f"[cal] CPU bench median={med_total:.1f}ms (json={med_json:.1f} layout={med_layout:.1f} img={med_img:.1f}) "
                f"-> {'real device raw' if real_device else 'estimated mainstream-phone'} scale factor K_cpu={k_cpu:.2f}x",
                flush=True,
            )

            def cmd(t: str, a: dict[str, Any] | None = None, timeout: float = 40.0) -> dict[str, Any]:
                return srv.broker.send_command(cid, t, a or {}, timeout=timeout)

            if args.diagnose:
                return _run_diagnose_suite(args, srv, cid, vm, serial, k_cpu, cmd, platform=platform)

            # Apply matrix defaults (realistic keeps glassMode=standard + a11y ON across ALL CUJs!)
            print(f"[matrix] Applying matrix={active_matrix}: {base_cfg}", flush=True)
            cmd("configurePerf", base_cfg)

            if real_device:
                _adb(["shell", "dumpsys", "SurfaceFlinger", "--timestats", "-clear", "-enable"], serial=serial)
                sm_before = parse_oplusscreenmode(_adb(["shell", "dumpsys", "oplusscreenmode"], serial=serial).stdout)
                oplus_screenmode_summary["before"] = sm_before
                if args.perfetto:
                    pbtxt = build_perfetto_pbtxt(pkg=ANDROID_PKG, duration_ms=300_000, profile_dart=True)
                    with tempfile.TemporaryDirectory(prefix="parfait_lab_pf_") as td:
                        local_cfg = Path(td) / "config.pbtxt"
                        local_cfg.write_text(pbtxt, encoding="utf-8")
                        _adb(["push", str(local_cfg), DEVICE_PBTXT_PATH], serial=serial, check=True)
                    pf_res = _adb(["shell", render_perfetto_start_cmd()], serial=serial, timeout=30.0)
                    perfetto_pid = pf_res.stdout.strip().splitlines()[-1].strip() if pf_res.stdout.strip() else ""

            def exec_cuj(name: str, action: Any) -> dict[str, Any]:
                return run_cuj(
                    srv,
                    cid,
                    vm,
                    serial,
                    name,
                    k_cpu,
                    action,
                    real_device=real_device,
                    platform=platform,
                )

            cujs: list[dict[str, Any]] = []
            run_core = args.only in ("all", "core")
            run_blind = args.only in ("all", "blindspots")
            run_cuj17 = args.only in ("all", "blindspots", "cuj17")
            run_cuj18 = args.only in ("all", "cuj18")
            blindspot_layer_owners: dict[str, Any] = {}
            cache_warmed = False

            if run_cuj18:
                # CUJ 18: Cold-start sweep across all 5 bottom navigation tabs (before any tab warm-up),
                # matching the cold_tab_sweep probe that caught saveLayer 40->0 & BulkUpdateAtlasBitmap 2->0.
                def _cuj_cold_tab_sweep() -> None:
                    tabs = ("/ranking", "/new", "/search", "/settings", "/recommended")
                    for idx, path in enumerate(tabs):
                        cmd("navigate", {"path": path})
                        # Give the final tab arrival extra settle margin under software GL Xvfb.
                        time.sleep(1.0 if idx == len(tabs) - 1 else 0.45)

                cujs.append(exec_cuj("cuj_18_cold_tab_sweep", _cuj_cold_tab_sweep))

            if run_core:
                # CUJ 1: Cold-cache feed arrival & first scroll (baseline only clears cache; realistic keeps warm cache)
                if active_matrix == "baseline":
                    cmd("clearImageCache")
                cmd("navigate", {"path": "/recommended"})
                time.sleep(0.3)
                cujs.append(exec_cuj("cuj_01_feed_cold_arrival", lambda: (
                    time.sleep(1.4),
                    cmd("injectGesture", {"kind": "slow_thumb_drag", "durationMs": 950, "seed": 1}),
                    time.sleep(0.3),
                )))
                cache_warmed = True

                # CUJ 2: Feed slow thumb tracking + diagonal arc flings across 6+ pages (LoadMore + concurrent decodes)
                def _cuj_feed_scroll() -> None:
                    cmd("injectGesture", {"kind": "slow_thumb_drag", "durationMs": 1000, "arcPx": 18, "seed": 2})
                    time.sleep(0.15)
                    for i in range(5):
                        cmd("injectGesture", {"kind": "diagonal_fling", "up": True, "durationMs": 145, "arcPx": 26, "seed": 10 + i})
                        time.sleep(0.45)
                    cmd("injectGesture", {"kind": "slow_thumb_drag", "y0r": 0.30, "y1r": 0.72, "durationMs": 900, "arcPx": -16, "seed": 9})
                    time.sleep(0.3)

                cujs.append(exec_cuj("cuj_02_feed_slow_and_diagonal_flings", _cuj_feed_scroll))

                # CUJ 3: Violent mid-flight fling catch & reversal loops
                def _cuj_interrupt_flings() -> None:
                    for i in range(4):
                        cmd("injectGesture", {"kind": "interrupt_fling_reversal", "catchAfterMs": 170 + i * 25})
                        time.sleep(0.35)

                cujs.append(exec_cuj("cuj_03_feed_interrupt_reversal", _cuj_interrupt_flings))

                # CUJ 4: Card tap -> Hero flight -> mid-flight abort back + full enter/settle/pop
                cmd("navigate", {"path": "/recommended"})
                time.sleep(0.6)

                def _cuj_hero_enter_abort() -> None:
                    for idx in range(4):
                        card = cmd("findCard", {"index": idx % 3})
                        if card.get("found"):
                            cmd("injectGesture", {"kind": "tap", "x": card["x"], "y": card["y"]})
                            if idx < 2:
                                # Mid-flight abort (135ms into Hero transition!)
                                time.sleep(0.135)
                                cmd("pop")
                                time.sleep(0.45)
                            else:
                                # Settle then pop
                                time.sleep(0.85)
                                cmd("pop")
                                time.sleep(0.55)

                cujs.append(exec_cuj("cuj_04_hero_enter_and_midflight_abort", _cuj_hero_enter_abort))

                # CUJ 5: Detail vertical scroll (info/tags/comments/related) + horizontal pager swipes (single + 30P manga + 60f Ugoira)
                cmd("navigate", {"path": "/recommended"})
                time.sleep(0.5)
                card0 = cmd("findCard", {"index": 0})
                if card0.get("found"):
                    cmd("injectGesture", {"kind": "tap", "x": card0["x"], "y": card0["y"]})
                else:
                    cmd("navigate", {"path": "/recommended/illust/900001", "push": True})
                time.sleep(0.8)

                def _cuj_detail_and_pager() -> None:
                    # Scroll down through info, tags, comments, related works
                    cmd("injectGesture", {"kind": "slow_thumb_drag", "durationMs": 900, "seed": 51})
                    cmd("injectGesture", {"kind": "diagonal_fling", "up": True, "durationMs": 160, "seed": 52})
                    time.sleep(0.45)
                    cmd("injectGesture", {"kind": "diagonal_fling", "up": False, "durationMs": 160, "seed": 53})
                    time.sleep(0.45)
                    # Aborted horizontal swipe then 4 consecutive pager swipes (hits 30P manga & 60-frame ugoira!)
                    cmd("injectGesture", {"kind": "horizontal_swipe", "left": True, "abort": True})
                    time.sleep(0.25)
                    for _ in range(4):
                        cmd("injectGesture", {"kind": "horizontal_swipe", "left": True, "durationMs": 200})
                        time.sleep(0.65)
                    cmd("injectGesture", {"kind": "horizontal_swipe", "left": False, "durationMs": 200})
                    time.sleep(0.5)

                cujs.append(exec_cuj("cuj_05_detail_scroll_and_pager_ugoira", _cuj_detail_and_pager))
                cmd("pop")
                time.sleep(0.4)

                # CUJ 6: Full-screen ImageViewer pinch zoom (previewDecodeWidth -> full original upgrade) + DragToDismiss
                cmd("navigate", {"path": "/recommended/illust/900001", "push": True})
                time.sleep(0.75)

                def _cuj_viewer_zoom_dismiss() -> None:
                    # Tap top artwork area to open ImageViewer
                    cmd("injectGesture", {"kind": "tap", "xr": 0.5, "yr": 0.34})
                    time.sleep(0.65)
                    # Dual-finger pinch zoom > 1.8x to trigger full-res original decode upgrade
                    cmd("injectGesture", {"kind": "pinch_zoom"})
                    time.sleep(0.7)
                    # Pan while zoomed
                    cmd("injectGesture", {"kind": "slow_thumb_drag", "x0r": 0.65, "y0r": 0.55, "x1r": 0.35, "y1r": 0.42, "durationMs": 550})
                    time.sleep(0.35)
                    # Double-tap reset or pop cleanly
                    cmd("pop")
                    time.sleep(0.45)

                cujs.append(exec_cuj("cuj_06_viewer_pinch_zoom_and_exit", _cuj_viewer_zoom_dismiss))
                cmd("pop")
                time.sleep(0.35)

                # CUJ 7: Rapid 5-branch switching + horizontal top-tab swipes
                def _cuj_branch_and_tabs() -> None:
                    for path in ("/ranking", "/new", "/search", "/settings", "/recommended", "/ranking", "/recommended"):
                        cmd("navigate", {"path": path})
                        time.sleep(0.35)
                        if path in ("/ranking", "/new", "/recommended"):
                            cmd("injectGesture", {"kind": "horizontal_swipe", "left": True, "abort": True})
                            time.sleep(0.18)
                            cmd("injectGesture", {"kind": "horizontal_swipe", "left": True, "durationMs": 190})
                            time.sleep(0.35)

                cujs.append(exec_cuj("cuj_07_branch_and_tab_rapid_switch", _cuj_branch_and_tabs))

                # CUJ 8: Author profile NestedScrollView header collapse/expand + tab switch
                cmd("navigate", {"path": "/recommended/user/910001", "push": True})
                time.sleep(0.8)

                def _cuj_profile_nested() -> None:
                    cmd("injectGesture", {"kind": "slow_thumb_drag", "durationMs": 950, "seed": 81})
                    cmd("injectGesture", {"kind": "diagonal_fling", "up": True, "durationMs": 150, "seed": 82})
                    time.sleep(0.4)
                    cmd("injectGesture", {"kind": "horizontal_swipe", "left": True, "durationMs": 200})
                    time.sleep(0.45)
                    cmd("injectGesture", {"kind": "horizontal_swipe", "left": True, "durationMs": 200})
                    time.sleep(0.45)
                    cmd("injectGesture", {"kind": "diagonal_fling", "up": False, "durationMs": 160, "seed": 83})
                    time.sleep(0.45)

                cujs.append(exec_cuj("cuj_08_profile_nested_scroll_and_tabs", _cuj_profile_nested))
                cmd("pop")
                time.sleep(0.35)

                # CUJ 9: 50,000-character multilingual Novel reader + chrome toggle
                cmd("navigate", {"path": "/recommended/novel/800001", "push": True})
                time.sleep(1.1)

                def _cuj_novel_reader() -> None:
                    for i in range(4):
                        cmd("injectGesture", {"kind": "slow_thumb_drag", "durationMs": 800, "seed": 90 + i})
                        time.sleep(0.25)
                    # Tap center to toggle reader chrome
                    cmd("injectGesture", {"kind": "tap", "xr": 0.5, "yr": 0.5})
                    time.sleep(0.4)
                    cmd("injectGesture", {"kind": "tap", "xr": 0.5, "yr": 0.5})
                    time.sleep(0.4)

                cujs.append(exec_cuj("cuj_09_novel_50k_reader_and_chrome", _cuj_novel_reader))
                cmd("pop")
                time.sleep(0.35)

                # CUJ 10: Long-session continuous state-growth + dwell-ambush (StillWork collision) + deep route stack
                cmd("navigate", {"path": "/recommended"})
                time.sleep(0.4)

                def _cuj_long_session() -> None:
                    # Round 1..2: deep dive Home -> Detail -> Author -> Detail -> Back -> Switch -> Dwell 2.1s -> Ambush Fling
                    for rnd in range(2):
                        cmd("injectGesture", {"kind": "diagonal_fling", "up": True, "durationMs": 145, "seed": 110 + rnd})
                        time.sleep(0.35)
                        cmd("navigate", {"path": f"/recommended/illust/{900001 + rnd * 5}", "push": True})
                        time.sleep(0.55)
                        cmd("navigate", {"path": f"/recommended/user/{910001 + rnd}", "push": True})
                        time.sleep(0.55)
                        cmd("navigate", {"path": f"/recommended/illust/{900004 + rnd * 5}", "push": True})
                        time.sleep(0.55)
                        cmd("injectGesture", {"kind": "slow_thumb_drag", "durationMs": 700, "seed": 120 + rnd})
                        cmd("pop")
                        time.sleep(0.25)
                        cmd("pop")
                        time.sleep(0.25)
                        cmd("pop")
                        time.sleep(0.25)
                        # Dwell 2.1s so StillWork/prewarm wakes up, then immediately ambush with violent reversal fling!
                        time.sleep(2.1)
                        cmd("injectGesture", {"kind": "interrupt_fling_reversal", "catchAfterMs": 180})
                        time.sleep(0.3)

                cujs.append(exec_cuj("cuj_10_long_session_deep_stack_ambush", _cuj_long_session))

                # CUJ 11: Worst-case real-user Stress Matrix (GlassMaterialMode.standard + Accessibility Semantics ON + Dark mode)
                print("[stress] Enabling GlassMaterialMode.standard + active Accessibility Semantics + Dark mode...", flush=True)
                cmd("configurePerf", {"glassMode": "standard", "darkMode": True, "accessibilitySemantics": True, "hideMuted": False})
                cmd("navigate", {"path": "/recommended"})
                time.sleep(0.7)

                def _cuj_stress_glass_a11y() -> None:
                    cmd("injectGesture", {"kind": "slow_thumb_drag", "durationMs": 950, "arcPx": 20, "seed": 140})
                    for i in range(4):
                        cmd("injectGesture", {"kind": "diagonal_fling", "up": True, "durationMs": 145, "arcPx": 24, "seed": 141 + i})
                        time.sleep(0.35)
                    card = cmd("findCard", {"index": 0})
                    if card.get("found"):
                        cmd("injectGesture", {"kind": "tap", "x": card["x"], "y": card["y"]})
                        time.sleep(0.14)
                        cmd("pop")
                        time.sleep(0.45)
                    cmd("navigate", {"path": "/ranking"})
                    time.sleep(0.35)
                    cmd("navigate", {"path": "/recommended"})
                    time.sleep(0.35)

                cujs.append(exec_cuj("cuj_11_stress_glass_a11y_combo", _cuj_stress_glass_a11y))

                # Restore active matrix flags (realistic keeps glassMode=standard + a11y ON!)
                cmd("configurePerf", {**base_cfg, "darkMode": False})
                time.sleep(0.35)

            if run_blind:
                # Preserve active matrix flags (realistic keeps glassMode=standard + a11y ON!)
                cmd("configurePerf", {**base_cfg, "darkMode": False})
                cmd("navigate", {"path": "/recommended"})
                time.sleep(0.6)

                # CUJ 12: Search IME typing + autocomplete + SearchFilterSheet + SearchResultPage flings & tab swipes
                def _cuj_search_ime_filter() -> None:
                    cmd("navigate", {"path": "/search"})
                    time.sleep(0.45)
                    cmd("navigate", {"path": "/search/input", "push": True})
                    time.sleep(0.5)
                    inp = cmd("findWidget", {"typeName": "EditableText", "index": 0})
                    if inp.get("found"):
                        cmd("injectGesture", {"kind": "tap", "x": inp["x"], "y": inp["y"]})
                        time.sleep(0.45)
                        _android_ime_text(serial, platform, "sakura")
                        time.sleep(0.45)
                        _android_ime_text(serial, platform, "_art")
                        time.sleep(0.4)
                        # Collapse real Android IME
                        _android_back(serial, platform)
                        time.sleep(0.4)
                    flt = cmd("findWidget", {"typeName": "SearchFilterButton", "index": 0})
                    if flt.get("found"):
                        cmd("injectGesture", {"kind": "tap", "x": flt["x"], "y": flt["y"]})
                        time.sleep(0.5)
                        cmd("injectGesture", {"kind": "slow_thumb_drag", "y0r": 0.78, "y1r": 0.42, "durationMs": 650, "seed": 121})
                        preset = cmd("findTarget", {"key": "search-bookmark-preset-1000"})
                        if preset.get("found"):
                            cmd("injectGesture", {"kind": "tap", "x": preset["x"], "y": preset["y"]})
                            time.sleep(0.25)
                        cmd("pop")
                        time.sleep(0.35)
                    cmd("navigate", {"path": "/search/results?q=風景&type=illust", "push": True})
                    time.sleep(0.65)
                    blindspot_layer_owners["search_results"] = cmd("dumpLayerOwners")
                    cmd("injectGesture", {"kind": "slow_thumb_drag", "durationMs": 850, "seed": 122})
                    for i in range(3):
                        cmd("injectGesture", {"kind": "diagonal_fling", "up": True, "durationMs": 145, "seed": 123 + i})
                        time.sleep(0.35)
                    # Switch result tabs (illust -> novel -> user)
                    cmd("injectGesture", {"kind": "horizontal_swipe", "left": True, "durationMs": 200})
                    time.sleep(0.45)
                    cmd("injectGesture", {"kind": "horizontal_swipe", "left": True, "durationMs": 200})
                    time.sleep(0.45)
                    cmd("pop")
                    time.sleep(0.25)
                    cmd("pop")
                    time.sleep(0.25)

                cujs.append(exec_cuj("cuj_12_search_ime_filter_results", _cuj_search_ime_filter))

                # CUJ 13: Long-press CardActionSheet + BookmarkEditSheet + CommentsPage (stamps) + CommentComposer IME/Emoji/Stamp switch
                cmd("navigate", {"path": "/recommended"})
                time.sleep(0.5)

                def _cuj_sheets_comments_composer() -> None:
                    # 1. Long-press card -> CardActionSheet
                    card = cmd("findCard", {"index": 0})
                    if card.get("found"):
                        cmd("injectGesture", {"kind": "long_press", "x": card["x"], "y": card["y"], "holdMs": 650})
                        time.sleep(0.55)
                        cmd("pop")
                        time.sleep(0.4)
                    # 2. Long-press bookmark heart -> BookmarkEditSheet + IME tag focus
                    heart = cmd("findWidget", {"typeName": "BookmarkSwitchButton", "index": 0})
                    if heart.get("found"):
                        cmd("injectGesture", {"kind": "long_press", "x": heart["x"], "y": heart["y"], "holdMs": 650})
                        time.sleep(0.65)
                        cmd("injectGesture", {"kind": "slow_thumb_drag", "y0r": 0.72, "y1r": 0.45, "durationMs": 550, "seed": 131})
                        cmd("pop")
                        time.sleep(0.4)
                    # 3. CommentsPage with 200 comments (including stamps) + CommentComposer keyboard/emoji/stamp switches
                    cmd("navigate", {"path": "/recommended/illust/900001/comments", "push": True})
                    time.sleep(0.7)
                    blindspot_layer_owners["comments"] = cmd("dumpLayerOwners")
                    cmd("injectGesture", {"kind": "slow_thumb_drag", "durationMs": 800, "seed": 132})
                    for i in range(2):
                        cmd("injectGesture", {"kind": "diagonal_fling", "up": True, "durationMs": 150, "seed": 133 + i})
                        time.sleep(0.35)
                    # Focus composer EditableText -> IME up -> toggle emoji panel -> scroll -> toggle stamp panel -> scroll
                    c_inp = cmd("findWidget", {"typeName": "EditableText", "index": 0, "minYr": 0.7})
                    if c_inp.get("found"):
                        cmd("injectGesture", {"kind": "tap", "x": c_inp["x"], "y": c_inp["y"]})
                        time.sleep(0.5)
                        _android_ime_text(serial, platform, "nice")
                        time.sleep(0.3)
                    # CommentComposer bottom row has 3 iconCircle buttons after text field: emoji, stamp, send
                    btns = cmd("findWidget", {"typeName": "ParfaitButton", "index": 0, "minYr": 0.45})
                    b_count = int(btns.get("count") or 0)
                    if b_count >= 3:
                        emoji_btn = cmd("findWidget", {"typeName": "ParfaitButton", "index": b_count - 3, "minYr": 0.45})
                        if emoji_btn.get("found"):
                            cmd("injectGesture", {"kind": "tap", "x": emoji_btn["x"], "y": emoji_btn["y"]})
                            time.sleep(0.55)
                            cmd("injectGesture", {"kind": "slow_thumb_drag", "y0r": 0.88, "y1r": 0.68, "durationMs": 500, "seed": 136})
                        stamp_btn = cmd("findWidget", {"typeName": "ParfaitButton", "index": b_count - 2, "minYr": 0.45})
                        if stamp_btn.get("found"):
                            cmd("injectGesture", {"kind": "tap", "x": stamp_btn["x"], "y": stamp_btn["y"]})
                            time.sleep(0.6)
                            cmd("injectGesture", {"kind": "slow_thumb_drag", "y0r": 0.88, "y1r": 0.68, "durationMs": 550, "seed": 137})
                    # Close panel / IME and pop
                    _android_back(serial, platform)
                    time.sleep(0.35)
                    cmd("pop")
                    time.sleep(0.35)

                cujs.append(exec_cuj("cuj_13_sheets_comments_composer", _cuj_sheets_comments_composer))

                # CUJ 14: PullToRefresh + real FuncBottomNavDock optical lens scrub + 30P PageScrubber + DragToDismiss
                cmd("navigate", {"path": "/recommended"})
                time.sleep(0.5)

                def _cuj_gestures_dock_scrubber_dismiss() -> None:
                    # 1. PullToRefresh overscroll drag & damping release
                    cmd("injectGesture", {
                        "kind": "drag_points",
                        "points": [{"xr": 0.5, "yr": 0.28}, {"xr": 0.5, "yr": 0.70}],
                        "durationMs": 650,
                    })
                    time.sleep(0.7)
                    # 2. Real finger scrub across FuncBottomNavDock optical lens (all 5 tabs & back!)
                    dock = cmd("findWidget", {"typeName": "FuncBottomNavDock", "index": 0})
                    if dock.get("found"):
                        y = dock["y"]
                        l, w = dock["left"], dock["width"]
                        cmd("injectGesture", {
                            "kind": "drag_points",
                            "points": [
                                {"x": l + w * 0.12, "y": y},
                                {"x": l + w * 0.50, "y": y},
                                {"x": l + w * 0.88, "y": y},
                                {"x": l + w * 0.30, "y": y},
                                {"x": l + w * 0.12, "y": y},
                            ],
                            "durationMs": 1400,
                            "holdStartMs": 120,
                        })
                        time.sleep(0.6)
                    # 3. 30-page manga ImageViewer -> PageScrubber rapid scrub + aborted & full DragToDismiss
                    cmd("navigate", {"path": "/recommended/illust/900002", "push": True})
                    time.sleep(0.75)
                    cmd("injectGesture", {"kind": "tap", "xr": 0.5, "yr": 0.34})
                    time.sleep(0.7)
                    # Ensure chrome & PageScrubber are visible
                    slider = cmd("findWidget", {"typeName": "ParfaitSlider", "index": 0})
                    if not slider.get("found"):
                        cmd("injectGesture", {"kind": "tap", "xr": 0.5, "yr": 0.5})
                        time.sleep(0.35)
                        slider = cmd("findWidget", {"typeName": "ParfaitSlider", "index": 0})
                    if slider.get("found"):
                        sy = slider["y"]
                        sl, sw = slider["left"], slider["width"]
                        cmd("injectGesture", {
                            "kind": "drag_points",
                            "points": [
                                {"x": sl + sw * 0.12, "y": sy},
                                {"x": sl + sw * 0.85, "y": sy},
                                {"x": sl + sw * 0.25, "y": sy},
                                {"x": sl + sw * 0.65, "y": sy},
                            ],
                            "durationMs": 1150,
                        })
                        time.sleep(0.45)
                    # Aborted DragToDismiss (drag down then back up)
                    cmd("injectGesture", {
                        "kind": "drag_points",
                        "points": [
                            {"xr": 0.5, "yr": 0.40},
                            {"xr": 0.5, "yr": 0.56},
                            {"xr": 0.5, "yr": 0.41},
                        ],
                        "durationMs": 550,
                    })
                    time.sleep(0.45)
                    # Full DragToDismiss downward exit
                    cmd("injectGesture", {
                        "kind": "drag_points",
                        "points": [
                            {"xr": 0.5, "yr": 0.35},
                            {"xr": 0.5, "yr": 0.84},
                        ],
                        "durationMs": 320,
                    })
                    time.sleep(0.55)
                    cmd("pop")
                    time.sleep(0.35)

                cujs.append(exec_cuj("cuj_14_interactive_gestures_dock_drag", _cuj_gestures_dock_scrubber_dismiss))

                # CUJ 15: 400-row History (scroll/search/multi-select) + Settings LargeTitle + Theme/Glass flip + DownloadTasks live progress
                def _cuj_history_settings_downloads() -> None:
                    # 1. HistoryPage (400 seeded SQLite records)
                    cmd("navigate", {"path": "/recommended/history", "push": True})
                    time.sleep(0.65)
                    blindspot_layer_owners["history"] = cmd("dumpLayerOwners")
                    cmd("injectGesture", {"kind": "slow_thumb_drag", "durationMs": 850, "seed": 151})
                    for i in range(2):
                        cmd("injectGesture", {"kind": "diagonal_fling", "up": True, "durationMs": 150, "seed": 152 + i})
                        time.sleep(0.35)
                    # Live search filter on 400 rows
                    sbtn = cmd("findTarget", {"key": "history-search-button"})
                    if sbtn.get("found"):
                        cmd("injectGesture", {"kind": "tap", "x": sbtn["x"], "y": sbtn["y"]})
                        time.sleep(0.4)
                        _android_ime_text(serial, platform, "12")
                        time.sleep(0.45)
                        _android_back(serial, platform)
                        time.sleep(0.3)
                        clr = cmd("findTarget", {"key": "history-search-back"})
                        if clr.get("found"):
                            cmd("injectGesture", {"kind": "tap", "x": clr["x"], "y": clr["y"]})
                            time.sleep(0.35)
                    # Enter multi-select via long-press on a history card
                    hcard = cmd("findCard", {"index": 0})
                    if hcard.get("found"):
                        cmd("injectGesture", {"kind": "long_press", "x": hcard["x"], "y": hcard["y"], "holdMs": 620})
                        time.sleep(0.4)
                        hcard2 = cmd("findCard", {"index": 1})
                        if hcard2.get("found"):
                            cmd("injectGesture", {"kind": "tap", "x": hcard2["x"], "y": hcard2["y"]})
                            time.sleep(0.25)
                    cmd("pop")
                    time.sleep(0.25)
                    cmd("pop")
                    time.sleep(0.3)

                    # 2. SettingsPage (LargeTitle collapse scroll) + ThemeSettingsPage live flips
                    cmd("navigate", {"path": "/settings"})
                    time.sleep(0.45)
                    cmd("navigate", {"path": "/settings/all", "push": True})
                    time.sleep(0.5)
                    blindspot_layer_owners["settings_all"] = cmd("dumpLayerOwners")
                    cmd("injectGesture", {"kind": "slow_thumb_drag", "durationMs": 800, "seed": 155})
                    cmd("injectGesture", {"kind": "diagonal_fling", "up": True, "durationMs": 160, "seed": 156})
                    time.sleep(0.35)
                    cmd("injectGesture", {"kind": "diagonal_fling", "up": False, "durationMs": 160, "seed": 157})
                    time.sleep(0.35)
                    cmd("navigate", {"path": "/settings/theme", "push": True})
                    time.sleep(0.5)
                    cmd("configurePerf", {"darkMode": True, "glassMode": "standard"})
                    time.sleep(0.45)
                    cmd("injectGesture", {"kind": "slow_thumb_drag", "durationMs": 700, "seed": 158})
                    cmd("configurePerf", {"darkMode": False, **base_cfg})
                    time.sleep(0.45)
                    cmd("pop")
                    time.sleep(0.25)
                    cmd("pop")
                    time.sleep(0.25)

                    # 3. DownloadTasksPage under 12 live concurrent chunked downloads
                    cmd("enqueueStressDownloads", {"count": 12})
                    cmd("navigate", {"path": "/settings/tasks", "push": True})
                    time.sleep(0.4)
                    blindspot_layer_owners["download_tasks"] = cmd("dumpLayerOwners")
                    for i in range(3):
                        cmd("injectGesture", {"kind": "slow_thumb_drag", "y0r": 0.72 if i % 2 == 0 else 0.35, "y1r": 0.35 if i % 2 == 0 else 0.72, "durationMs": 700, "seed": 159 + i})
                        time.sleep(0.2)
                    cmd("pop")
                    time.sleep(0.3)

                cujs.append(exec_cuj("cuj_15_history_settings_theme_downloads", _cuj_history_settings_downloads))

                # CUJ 16: 60-frame Ugoira continuous playback + speed toggle & 50k-char Novel paged mode + font-size reflow + search
                def _cuj_ugoira_and_novel_reflow() -> None:
                    # 1. 60-frame Ugoira continuous playback + speed change
                    cmd("navigate", {"path": "/recommended/illust/900003", "push": True})
                    time.sleep(1.2)
                    # Observe active 60f Ugoira playback for 2.5s + gentle scroll
                    time.sleep(2.5)
                    spd = cmd("findWidget", {"typeName": "UgoiraSpeedButton", "index": 0})
                    if spd.get("found"):
                        cmd("injectGesture", {"kind": "tap", "x": spd["x"], "y": spd["y"]})
                        time.sleep(0.4)
                        # Select 2x or dismiss speed menu cleanly
                        opt = cmd("findTarget", {"text": "2x"})
                        if opt.get("found"):
                            cmd("injectGesture", {"kind": "tap", "x": opt["x"], "y": opt["y"]})
                        else:
                            cmd("pop")
                        time.sleep(1.5)
                    cmd("pop")
                    time.sleep(0.35)

                    # 2. 50,000-char Novel Reader: open chrome -> live A+/A- font-size reflow -> switch to Paged mode -> swipe pages -> search
                    cmd("navigate", {"path": "/recommended/novel/800001", "push": True})
                    time.sleep(1.1)
                    # Show chrome bars
                    cmd("injectGesture", {"kind": "tap", "xr": 0.5, "yr": 0.5})
                    time.sleep(0.4)
                    # Tap A+ twice and A- once to force full 50k-char live NovelLayout reflow!
                    ap = cmd("findTarget", {"text": "A+"})
                    am = cmd("findTarget", {"text": "A-"})
                    if ap.get("found"):
                        cmd("injectGesture", {"kind": "tap", "x": ap["x"], "y": ap["y"]})
                        time.sleep(0.55)
                        cmd("injectGesture", {"kind": "tap", "x": ap["x"], "y": ap["y"]})
                        time.sleep(0.55)
                    if am.get("found"):
                        cmd("injectGesture", {"kind": "tap", "x": am["x"], "y": am["y"]})
                        time.sleep(0.55)
                    # Open reader settings sheet (icon button immediately right of A+ in bottom bar)
                    set_pt = None
                    if ap.get("found"):
                        set_pt = (ap["x"] + 48.0, ap["y"])
                    else:
                        b_bar = cmd("findWidget", {"typeName": "ParfaitButton", "index": 0, "minYr": 0.78})
                        bc = int(b_bar.get("count") or 0)
                        if bc >= 1:
                            set_btn = cmd("findWidget", {"typeName": "ParfaitButton", "index": bc - 1, "minYr": 0.78})
                            if set_btn.get("found"):
                                set_pt = (set_btn["x"], set_btn["y"])
                    if set_pt is not None:
                        cmd("injectGesture", {"kind": "tap", "x": set_pt[0], "y": set_pt[1]})
                        time.sleep(0.5)
                        # Switch pageTurn to pages (2nd AppChoiceChip in the page-turn section)
                        chips = cmd("findWidget", {"typeName": "AppChoiceChip", "index": 1})
                        if chips.get("found"):
                            cmd("injectGesture", {"kind": "tap", "x": chips["x"], "y": chips["y"]})
                            time.sleep(0.6)
                        # Drag font-size slider inside settings sheet
                        ns = cmd("findWidget", {"typeName": "ParfaitSlider", "index": 0})
                        if ns.get("found"):
                            cmd("injectGesture", {
                                "kind": "drag_points",
                                "points": [
                                    {"x": ns["left"] + ns["width"] * 0.35, "y": ns["y"]},
                                    {"x": ns["left"] + ns["width"] * 0.75, "y": ns["y"]},
                                    {"x": ns["left"] + ns["width"] * 0.45, "y": ns["y"]},
                                ],
                                "durationMs": 700,
                            })
                            time.sleep(0.45)
                        cmd("pop")
                        time.sleep(0.45)
                    # Hide chrome and swipe 4 paginated spreads
                    cmd("injectGesture", {"kind": "tap", "xr": 0.5, "yr": 0.5})
                    time.sleep(0.35)
                    blindspot_layer_owners["novel_paged"] = cmd("dumpLayerOwners")
                    for _ in range(4):
                        cmd("injectGesture", {"kind": "horizontal_swipe", "left": True, "durationMs": 200})
                        time.sleep(0.4)
                    cmd("pop")
                    time.sleep(0.35)

                cujs.append(exec_cuj("cuj_16_ugoira_playback_and_novel_reflow", _cuj_ugoira_and_novel_reflow))

            if run_cuj17:
                # CUJ 17: Fresh unique CJK cards + overlays/transitions + live text-scale reflow
                # with glassMode=standard + a11y ON (in realistic matrix) and a WARM image cache.
                cmd("configurePerf", {**base_cfg, "darkMode": False})
                cmd("navigate", {"path": "/recommended"})
                time.sleep(0.6)
                if not cache_warmed:
                    # Non-recorded cache warm-up when running --only blindspots/cuj17
                    for i in range(3):
                        cmd("injectGesture", {"kind": "diagonal_fling", "up": True, "durationMs": 150, "seed": 200 + i})
                        time.sleep(0.45)
                    cmd("navigate", {"path": "/recommended"})
                    time.sleep(0.5)

                def _cuj_cjk_atlas_savelayer_burst() -> None:
                    # 1. Scroll deep into unseen high-entropy CJK titles/authors/tags (warm cache, cold glyphs)
                    for i in range(4):
                        cmd("injectGesture", {"kind": "diagonal_fling", "up": True, "durationMs": 145, "arcPx": 22, "seed": 210 + i})
                        time.sleep(0.4)
                    # 2. Rapid card detail & comment sheet overlay transitions
                    card = cmd("findCard", {"index": 0})
                    if card.get("found"):
                        cmd("injectGesture", {"kind": "tap", "x": card["x"], "y": card["y"]})
                        time.sleep(0.65)
                        cmd("pop")
                        time.sleep(0.35)
                    cmd("navigate", {"path": "/recommended/illust/900001/comments", "push": True})
                    time.sleep(0.65)
                    cmd("injectGesture", {"kind": "diagonal_fling", "up": True, "durationMs": 150, "seed": 215})
                    time.sleep(0.35)
                    cmd("pop")
                    time.sleep(0.35)
                    # 3. Live font-scale transitions to thrash GlyphAtlas + saveLayer under glass/a11y
                    cmd("setTextScale", {"scale": 1.18})
                    time.sleep(0.35)
                    cmd("injectGesture", {"kind": "diagonal_fling", "up": True, "durationMs": 150, "seed": 216})
                    time.sleep(0.35)
                    cmd("setTextScale", {"scale": 0.94})
                    time.sleep(0.35)
                    cmd("injectGesture", {"kind": "diagonal_fling", "up": False, "durationMs": 160, "seed": 217})
                    time.sleep(0.35)
                    cmd("setTextScale", {"scale": None})
                    time.sleep(0.3)

                cujs.append(exec_cuj("cuj_17_cjk_atlas_and_savelayer_burst", _cuj_cjk_atlas_savelayer_burst))

            if real_device:
                if perfetto_pid.isdigit():
                    _adb(["shell", f"kill -TERM {perfetto_pid} 2>/dev/null || true"], serial=serial)
                    time.sleep(0.8)
                    local_trace = ARTIFACTS_DIR / f"{args.label}.perfetto-trace"
                    pull = _adb(["pull", DEVICE_TRACE_PATH, str(local_trace)], serial=serial, timeout=120.0)
                    if pull.returncode == 0 and local_trace.is_file():
                        perfetto_summary = parse_perfetto_trace(local_trace, pkg=ANDROID_PKG)
                    else:
                        perfetto_summary = {"error": f"trace pull failed: {pull.stderr.strip()}"}
                sf_raw = _adb(["shell", "dumpsys", "SurfaceFlinger", "--timestats", "-dump"], serial=serial, timeout=20.0).stdout
                _adb(["shell", "dumpsys", "SurfaceFlinger", "--timestats", "-disable"], serial=serial)
                sf_timestats_summary = parse_sf_timestats(sf_raw, pkg=ANDROID_PKG)
                oplus_screenmode_summary["after"] = parse_oplusscreenmode(
                    _adb(["shell", "dumpsys", "oplusscreenmode"], serial=serial).stdout
                )

            report = {
                "timestamp": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
                "label": args.label,
                "platform": platform,
                "renderer": renderer,
                "matrix": active_matrix,
                "matrixSettings": base_cfg,
                "networkProfile": args.network_profile,
                "avd": {
                    "name": device_model,
                    "serial": serial,
                    "realDevice": real_device,
                    "soc": device_soc,
                    "abi": device_abi,
                },
                "calibration": {
                    "medianTotalMs": round(med_total, 2),
                    "medianJsonMs": round(med_json, 2),
                    "medianLayoutMs": round(med_layout, 2),
                    "medianImgMs": round(med_img, 2),
                    "refMainstreamPhoneMs": ref_mainstream_ms,
                    "kCpu": round(k_cpu, 2),
                },
                "gatewayStats": dict(srv.broker.gateway_stats),
                "surfaceFlingerTimestats": sf_timestats_summary,
                "oplusScreenmode": oplus_screenmode_summary,
                "perfetto": perfetto_summary,
                "blindspotLayerOwners": blindspot_layer_owners,
                "cujs": cujs,
            }
            out_path = ARTIFACTS_DIR / f"{args.label}.json"
            out_path.write_text(json.dumps(report, indent=2, ensure_ascii=False), encoding="utf-8")
            md_path = ARTIFACTS_DIR / f"{args.label}.md"
            md_path.write_text(render_markdown(report), encoding="utf-8")
            print(f"\n[done] Report saved:\n  JSON: {out_path}\n  MD:   {md_path}", flush=True)
            return report
    finally:
        if linux_proc is not None:
            linux_proc.terminate()
            try:
                linux_proc.wait(timeout=3.0)
            except subprocess.TimeoutExpired:
                linux_proc.kill()
                linux_proc.wait(timeout=3.0)
        if linux_dev_root is not None:
            shutil.rmtree(linux_dev_root, ignore_errors=True)
        if display_overridden and serial:
            reset_avd_display(serial)
        if reverse_active and serial:
            _adb(["reverse", "--remove", f"tcp:{FIXED_BROKER_PORT}"], serial=serial)
        if vm_fwd_port is not None and serial:
            _adb(["forward", "--remove", f"tcp:{vm_fwd_port}"], serial=serial)
        if avd_proc is not None and serial and not args.keep_avd:
            _adb(["emu", "kill"], serial=serial)
            time.sleep(1.5)
            if avd_proc.poll() is None:
                avd_proc.terminate()


def _fmt_engine_cell(em: dict[str, Any], key: str) -> str:
    row = em.get(key) or {}
    cnt = int(row.get("count") or 0)
    if cnt <= 0:
        return "-"
    return f"{cnt}/{row.get('p95Ms', 0)}"


def render_markdown(report: dict[str, Any]) -> str:
    cal = report["calibration"]
    lines = [
        f"# Parfait `--profile` Performance Report ({report['label']})",
        "",
        f"- **Timestamp:** {report['timestamp']} | **Platform:** `{report.get('platform', 'android')}` | **Renderer:** `{report.get('renderer', 'unknown')}` | **Matrix:** `{report.get('matrix', 'baseline')}` | **Network:** `{report['networkProfile']}` | **Device:** `{report['avd']['serial']}`",
        f"- **CPU Calibration:** median `{cal['medianTotalMs']} ms` (json `{cal['medianJsonMs']}`, layout `{cal['medianLayoutMs']}`, img `{cal['medianImgMs']}`) → `K_cpu = {cal['kCpu']}x` (mainstream 120Hz phone target: UI ≤ 8.33ms, Hitch ≤ 10 ms/s)",
        f"- **Gateway Traffic:** {report['gatewayStats']}",
        "",
        "| CUJ | Frames | Raw UI P95 / Max (ms) | Est. 120Hz UI P95 / Max (ms) | Est. 120Hz Hitch (ms/s) | Raster P95 (ms) | Input Lat P95 (ms) | Layers Peak (op/bf/sm/cp, dyn) | saveLayer | glyphAtlas | SceneDisplayLag | SEMANTICS | DecompressTex | UploadTex | RSS End (MB) |",
        "|---|---:|---:|---:|---:|---:|---:|---|---|---|---|---|---|---|---:|",
    ]
    for c in report["cujs"]:
        ui = c["uiBuildMs"]
        est = c["estMainstreamPhoneUiMs"]
        hitch = est["hitch120Hz"]["hitchMsPerSec"]
        ly = c["layers"]["peak"]
        dyn = c["layers"]["dynamicOffscreenFrames"]
        ly_s = f"{ly.get('opacity',0)}/{ly.get('backdrop',0)}/{ly.get('shaderMask',0)}/{ly.get('clipPath',0)}, d={dyn}"
        em = c.get("engineMetrics") or (c.get("vmProfile") or {}).get("engineMetrics") or {}
        lines.append(
            f"| `{c['cuj']}` | {c['frameCount']} | {ui['p95']} / {ui['max']} | "
            f"{est['p95']} / {est['max']} | **{hitch}** | {c['rasterMs']['p95']} | "
            f"{c['inputToFirstFrameMs']['p95']} | {ly_s} | "
            f"{_fmt_engine_cell(em, 'saveLayer')} | {_fmt_engine_cell(em, 'glyphAtlas')} | "
            f"{_fmt_engine_cell(em, 'sceneDisplayLag')} | {_fmt_engine_cell(em, 'semantics')} | "
            f"{_fmt_engine_cell(em, 'decompressTexture')} | {_fmt_engine_cell(em, 'uploadTextureToPrivate')} | "
            f"{c['memory']['rssEndMb']} |"
        )
    sf_sv = (report.get("surfaceFlingerTimestats") or {}).get("surfaceView") or {}
    if sf_sv.get("totalFrames", 0) > 0:
        lines.extend([
            "",
            "## SurfaceFlinger `--timestats` (Multi-Hz Aggregate)",
            f"- Total Frames: **{sf_sv['totalFrames']}** | Weighted Avg FPS: **{sf_sv['weightedAverageFPS']}** | Share: `{sf_sv.get('shareByRefreshRatePct', {})}`",
        ])
    lines.append("")
    lines.append("## Top VM Timeline & CPU Hotspots")
    for c in report["cujs"]:
        vp = c.get("vmProfile") or {}
        tl = vp.get("timelineTop") or []
        cpu = vp.get("cpuTop") or []
        if not tl and not cpu:
            continue
        lines.append(f"\n### `{c['cuj']}` (GC: {vp.get('gcCount', 0)} / {vp.get('gcTotalMs', 0)} ms)")
        if tl:
            lines.append("- **Timeline Top 6:** " + ", ".join(
                f"`{r['event']}`={r['totalMs']}ms (n={r['count']}, max={r['maxMs']}ms)" for r in tl[:6]
            ))
        if cpu:
            lines.append("- **CPU Top 6:** " + ", ".join(
                f"`{r['fn']}` {r['exclPct']}% (incl {r['inclPct']}%)" for r in cpu[:6]
            ))
    return "\n".join(lines) + "\n"


def compare_reports(before_path: Path, after_path: Path) -> str:
    b = json.loads(before_path.read_text(encoding="utf-8"))
    a = json.loads(after_path.read_text(encoding="utf-8"))
    b_map = {c["cuj"]: c for c in b["cujs"]}
    lines = [
        f"# A/B Performance Diff: `{b['label']}` → `{a['label']}`",
        "",
        "| CUJ | Raw UI P95 (ms) | Raw UI Max (ms) | Est. 120Hz Hitch (ms/s) | Raster P95 (ms) | Layers Peak (op/bf/sm/cp) | saveLayer | glyphAtlas | SceneDisplayLag | SEMANTICS | DecompressTex | UploadTex |",
        "|---|---:|---:|---:|---:|---|---|---|---|---|---|---|",
    ]
    for c in a["cujs"]:
        cid = c["cuj"]
        old = b_map.get(cid)
        if not old:
            continue
        def fmt_delta(ov: float, nv: float) -> str:
            diff = nv - ov
            pct = (diff / ov * 100.0) if ov > 0 else 0.0
            sign = "+" if diff > 0 else ""
            return f"{ov} → **{nv}** ({sign}{pct:.1f}%)"
        oly = old["layers"]["peak"]
        nly = c["layers"]["peak"]
        oem = old.get("engineMetrics") or (old.get("vmProfile") or {}).get("engineMetrics") or {}
        nem = c.get("engineMetrics") or (c.get("vmProfile") or {}).get("engineMetrics") or {}
        lines.append(
            f"| `{cid}` | {fmt_delta(old['uiBuildMs']['p95'], c['uiBuildMs']['p95'])} | "
            f"{fmt_delta(old['uiBuildMs']['max'], c['uiBuildMs']['max'])} | "
            f"{fmt_delta(old['estMainstreamPhoneUiMs']['hitch120Hz']['hitchMsPerSec'], c['estMainstreamPhoneUiMs']['hitch120Hz']['hitchMsPerSec'])} | "
            f"{fmt_delta(old['rasterMs']['p95'], c['rasterMs']['p95'])} | "
            f"{oly.get('opacity',0)}/{oly.get('backdrop',0)}/{oly.get('shaderMask',0)}/{oly.get('clipPath',0)} → "
            f"{nly.get('opacity',0)}/{nly.get('backdrop',0)}/{nly.get('shaderMask',0)}/{nly.get('clipPath',0)} | "
            f"{_fmt_engine_cell(oem, 'saveLayer')}→{_fmt_engine_cell(nem, 'saveLayer')} | "
            f"{_fmt_engine_cell(oem, 'glyphAtlas')}→{_fmt_engine_cell(nem, 'glyphAtlas')} | "
            f"{_fmt_engine_cell(oem, 'sceneDisplayLag')}→{_fmt_engine_cell(nem, 'sceneDisplayLag')} | "
            f"{_fmt_engine_cell(oem, 'semantics')}→{_fmt_engine_cell(nem, 'semantics')} | "
            f"{_fmt_engine_cell(oem, 'decompressTexture')}→{_fmt_engine_cell(nem, 'decompressTexture')} | "
            f"{_fmt_engine_cell(oem, 'uploadTextureToPrivate')}→{_fmt_engine_cell(nem, 'uploadTextureToPrivate')} |"
        )
    return "\n".join(lines) + "\n"


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Parfait --profile Performance Lab")
    parser.add_argument("--label", default="baseline", help="Report label")
    parser.add_argument("--platform", choices=("android", "linux"), default="android", help="Target runtime platform")
    parser.add_argument("--avd", default=DEFAULT_AVD)
    parser.add_argument("--avd-port", type=int, default=DEFAULT_PORT)
    parser.add_argument("--avd-4x-dpr", action="store_true", help="Set Android AVD to 1440x3200 @ 640dpi (4.0x DPR) and reset on teardown")
    parser.add_argument("--serial", default=None, help="Run against an attached physical device/emulator serial instead of booting AVD")
    parser.add_argument("--network-profile", choices=("realistic_mobile", "fast"), default="realistic_mobile")
    parser.add_argument("--no-build", action="store_true", help="Reuse existing profile APK or Linux bundle")
    parser.add_argument("--keep-avd", action="store_true", help="Leave isolated AVD running for rapid A/B iterations")
    parser.add_argument("--diagnose", action="store_true", help="Run deep per-Widget/RenderObject/CPU/Layer diagnostic pass on top hotspots")
    parser.add_argument("--only", choices=("all", "core", "blindspots", "cuj17", "cuj18"), default="all", help="Select CUJ subset to run")
    parser.add_argument("--matrix", choices=("realistic", "baseline", "both"), default="realistic", help="realistic keeps glassMode=standard + a11y ON across all CUJs")
    parser.add_argument("--perfetto", action="store_true", help="Record Perfetto frametimeline + ftrace alongside real-device suite")
    parser.add_argument(
        "--assert-budgets",
        nargs="?",
        const=str(DEFAULT_BUDGETS_PATH),
        default=None,
        metavar="BUDGETS_JSON",
        help="Validate structural budgets against the report (defaults to tool/perf/structural_budgets.json)",
    )
    parser.add_argument("--compare", nargs=2, metavar=("BEFORE_JSON", "AFTER_JSON"), help="Diff two JSON reports")
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_arg_parser()
    args = parser.parse_args(argv)
    if args.avd_4x_dpr and args.platform != "android":
        parser.error("--avd-4x-dpr is only supported with --platform android")
    if args.diagnose and args.assert_budgets is not None:
        parser.error("--assert-budgets cannot be combined with --diagnose")
    if args.compare:
        print(compare_reports(Path(args.compare[0]), Path(args.compare[1])))
        return 0
    budgets: dict[str, Any] | None = None
    budgets_path: Path | None = None
    if args.assert_budgets is not None:
        budgets_path = Path(args.assert_budgets)
        budgets = load_structural_budgets(budgets_path)
    if args.matrix == "both":
        base_label = args.label
        args.active_matrix = "baseline"
        args.label = f"{base_label}_baseline"
        baseline_report = run_suite(args)
        args.active_matrix = "realistic"
        args.label = f"{base_label}_realistic"
        args.no_build = True
        realistic_report = run_suite(args)
        diff_md = compare_reports(
            ARTIFACTS_DIR / f"{base_label}_baseline.json",
            ARTIFACTS_DIR / f"{base_label}_realistic.json",
        )
        diff_path = ARTIFACTS_DIR / f"{base_label}_matrix_diff.md"
        diff_path.write_text(diff_md, encoding="utf-8")
        print(f"[done] Matrix diff saved: {diff_path}", flush=True)
        if budgets is not None and budgets_path is not None:
            any_fail = False
            for rep in (baseline_report, realistic_report):
                failures = evaluate_structural_budgets(rep, budgets)
                _print_budget_summary(rep, budgets_path, failures)
                any_fail = any_fail or bool(failures)
            return 1 if any_fail else 0
        return 0
    args.active_matrix = args.matrix
    report = run_suite(args)
    if budgets is not None and budgets_path is not None:
        failures = evaluate_structural_budgets(report, budgets)
        _print_budget_summary(report, budgets_path, failures)
        return 1 if failures else 0
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
