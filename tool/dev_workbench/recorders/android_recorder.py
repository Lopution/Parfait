"""Android KVM AVD (`parfait_api35`) OS E2E touch & adb driver."""

from __future__ import annotations

import os
import re
import shutil
import subprocess
import time
from pathlib import Path
from typing import Any

from .common import REPO_ROOT, TargetNotFoundError, WorkbenchClient

ANDROID_PKG = "io.github.lopution.parfait.dev"
ANDROID_ACTIVITY = "io.github.lopution.parfait.dev/io.github.lopution.parfait.MainActivity"
DEFAULT_ADB = "/opt/android-sdk/platform-tools/adb"
DEFAULT_EMULATOR = "/opt/android-sdk/emulator/emulator"
DEFAULT_AVD = "parfait_api35"
DEFAULT_APK = REPO_ROOT / "build" / "app" / "outputs" / "flutter-apk" / "app-github-debug.apk"

_ANDROID_KEYCODES = {
    "Escape": "111",   # KEYCODE_ESCAPE
    "Back": "4",       # KEYCODE_BACK
    "Alt+Left": "4",   # KEYCODE_BACK
    "Left": "21",
    "Right": "22",
    "Space": "62",
    "PageDown": "93",
    "PageUp": "92",
}


def _adb_bin() -> str:
    return shutil.which("adb") or DEFAULT_ADB


def _adb(args: list[str], *, serial: str | None = None, timeout: float = 20.0, check: bool = True) -> subprocess.CompletedProcess[str]:
    cmd = [_adb_bin()]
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


def ensure_emulator_running(avd_name: str = DEFAULT_AVD, *, timeout: float = 90.0) -> str:
    """Return online emulator serial (`emulator-...`), booting headless KVM AVD if absent."""
    res = _adb(["devices"], check=True)
    for line in res.stdout.splitlines()[1:]:
        parts = line.split()
        if len(parts) >= 2 and parts[0].startswith("emulator-") and parts[1] == "device":
            return parts[0]

    emulator_bin = os.environ.get("PARFAIT_ANDROID_EMULATOR", DEFAULT_EMULATOR)
    if not Path(emulator_bin).is_file():
        raise FileNotFoundError(f"Android emulator binary not found: {emulator_bin}")
    subprocess.Popen(
        [
            emulator_bin,
            "-avd",
            avd_name,
            "-no-window",
            "-no-audio",
            "-no-boot-anim",
            "-gpu",
            "swiftshader_indirect",
        ],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    deadline = time.time() + timeout
    serial = ""
    while time.time() < deadline:
        dev_out = _adb(["devices"], check=False).stdout
        for line in dev_out.splitlines()[1:]:
            parts = line.split()
            if len(parts) >= 2 and parts[0].startswith("emulator-") and parts[1] == "device":
                serial = parts[0]
                break
        if serial:
            boot = _adb(["shell", "getprop", "sys.boot_completed"], serial=serial, check=False).stdout.strip()
            if boot == "1":
                _adb(["shell", "wm", "dismiss-keyguard"], serial=serial, check=False)
                _adb(["shell", "input", "keyevent", "82"], serial=serial, check=False)
                return serial
        time.sleep(1.5)
    raise TimeoutError(f"Timed out waiting for KVM AVD {avd_name} to boot")


def build_and_install_dev_apk(
    serial: str,
    *,
    workbench_port: int,
    token: str,
    rebuild: bool = True,
) -> Path:
    if rebuild:
        flutter = os.environ.get("FLUTTER_BIN") or shutil.which("flutter") or "/opt/flutter-3.47.9/bin/flutter"
        env = os.environ.copy()
        extra_paths = [p for p in ("/opt/flutter-3.47.9/bin", "/opt/android-sdk/platform-tools") if Path(p).is_dir()]
        if extra_paths:
            env["PATH"] = f"{':'.join(extra_paths)}:{env.get('PATH', '')}"
        origin = f"http://10.0.2.2:{workbench_port}"
        abi = _adb(["shell", "getprop", "ro.product.cpu.abi"], serial=serial, check=False).stdout.strip()
        target_platform = {
            "x86_64": "android-x64",
            "arm64-v8a": "android-arm64",
            "armeabi-v7a": "android-arm",
        }.get(abi)
        flutter_cmd = [
            flutter,
            "build",
            "apk",
            "--debug",
            "--flavor",
            "github",
            "-t",
            "lib/main_dev.dart",
            *(["--target-platform", target_platform] if target_platform else []),
            "--dart-define=PARFAIT_DEV_APP_ID=true",
            "--dart-define=PARFAIT_DEV_FRESH_ONBOARDING=true",
            "--dart-define=PARFAIT_DEV_PROFILE_NAME=avd_rec",
            "--dart-define=PARFAIT_DEV_SOURCE=loopback",
            f"--dart-define=PARFAIT_DEV_LOOPBACK_URL={origin}",
            f"--dart-define=PARFAIT_WORKBENCH_URL={origin}",
            f"--dart-define=PARFAIT_WORKBENCH_TOKEN={token}",
        ]
        use_scope = False
        if shutil.which("systemd-run") and os.environ.get("CI") != "true":
            probe = subprocess.run(
                ["systemd-run", "--scope", "--quiet", "-p", "MemoryMax=6G", "true"],
                capture_output=True,
                check=False,
            )
            use_scope = probe.returncode == 0
        cmd = (
            ["systemd-run", "--scope", "--quiet", "-p", "MemoryMax=6G", "-p", "MemorySwapMax=0", *flutter_cmd]
            if use_scope
            else flutter_cmd
        )
        res = subprocess.run(cmd, cwd=str(REPO_ROOT), env=env, capture_output=True, text=True, timeout=600.0)
        if res.returncode != 0:
            raise RuntimeError(f"Android dev APK build failed:\n{res.stdout[-1500:]}\n{res.stderr[-1500:]}")
    if not DEFAULT_APK.is_file():
        raise FileNotFoundError(f"Missing dev APK: {DEFAULT_APK}")
    inst = _adb(["install", "-r", "-d", str(DEFAULT_APK)], serial=serial, timeout=90.0, check=False)
    if inst.returncode != 0:
        raise RuntimeError(f"adb install failed: {inst.stdout}\n{inst.stderr}")
    return DEFAULT_APK


def _physical_display_size(serial: str) -> tuple[int, int]:
    out = _adb(["shell", "wm", "size"], serial=serial, check=False).stdout
    m = re.search(r"Physical size:\s*(\d+)x(\d+)", out)
    if m:
        return int(m.group(1)), int(m.group(2))
    return 1080, 2400


def _launch_app(wb: WorkbenchClient, serial: str, *, clear_data: bool) -> str:
    _adb(["shell", "am", "force-stop", ANDROID_PKG], serial=serial, check=False)
    if clear_data:
        _adb(["shell", "pm", "clear", ANDROID_PKG], serial=serial, check=False)
    _adb(["shell", "am", "start", "-n", ANDROID_ACTIVITY], serial=serial, check=True)
    app_pid = ""
    for _ in range(15):
        out = _adb(["shell", "pidof", ANDROID_PKG], serial=serial, check=False).stdout.strip()
        if out:
            app_pid = out.split()[0]
            break
        time.sleep(0.3)
    client = wb.wait_for_client(
        platform_prefix="android",
        client_id_substring=f"-{app_pid}" if app_pid else None,
        timeout=50.0,
    )
    return str(client["clientId"])


def _execute_android_step(
    wb: WorkbenchClient,
    client_id: str,
    serial: str,
    snap: dict[str, Any],
    base_target: dict[str, Any],
    step: dict[str, Any],
) -> None:
    stype = step["type"]
    step_target = step.get("target") or base_target

    if stype == "wait_ms":
        time.sleep(max(0.05, float(step.get("ms", 300)) / 1000.0))
        return
    if stype == "navigate":
        wb.navigate(client_id, str(step["path"]), settle_sec=0.55)
        return
    if stype == "fault":
        if step.get("reset"):
            wb.reset_faults()
        else:
            wb.set_fault(str(step["routePrefix"]), str(step["mode"]))
        return
    if stype == "key":
        kc = _ANDROID_KEYCODES.get(str(step.get("key", "")))
        if kc:
            _adb(["shell", "input", "keyevent", kc], serial=serial, check=False)
            time.sleep(0.3)
        return
    if stype == "type_text":
        raw = str(step.get("text", "")).replace(" ", "%s")
        _adb(["shell", "input", "text", raw], serial=serial, check=False)
        time.sleep(0.3)
        return

    try:
        override = (
            float(step["offset_x_ratio"]) if "offset_x_ratio" in step else float(step_target.get("offset_x_ratio", 0.5)),
            float(step["offset_y_ratio"]) if "offset_y_ratio" in step else float(step_target.get("offset_y_ratio", 0.5)),
        )
        pt = wb.resolve_target(client_id, step_target, snap, override_offsets=override)
    except TargetNotFoundError:
        if stype == "scroll" and step.get("target") is None:
            pt = wb.resolve_target(client_id, {"kind": "viewport_ratio", "x_ratio": 0.5, "y_ratio": 0.55}, snap)
        elif step.get("optional"):
            return
        else:
            raise

    px, py = int(pt["px"]), int(pt["py"])
    disp_w, disp_h = _physical_display_size(serial)
    px = max(2, min(disp_w - 2, px))
    py = max(2, min(disp_h - 2, py))

    if stype in ("tap", "click"):
        _adb(["shell", "input", "tap", str(px), str(py)], serial=serial, check=False)
    elif stype == "double_click":
        _adb(["shell", "input", "tap", str(px), str(py)], serial=serial, check=False)
        time.sleep(0.08)
        _adb(["shell", "input", "tap", str(px), str(py)], serial=serial, check=False)
    elif stype in ("long_press", "context_action"):
        _adb(["shell", "input", "swipe", str(px), str(py), str(px), str(py), "650"], serial=serial, check=False)
    elif stype == "scroll":
        dy = float(step.get("dy", -240)) * float(pt["dpr"])
        ey = max(8, min(disp_h - 8, int(round(py + dy))))
        _adb(["shell", "input", "swipe", str(px), str(py), str(px), str(ey), "320"], serial=serial, check=False)
    elif stype in ("drag", "swipe"):
        dx = float(step.get("dx_ratio", 0.0)) * float(pt["vw"]) * float(pt["dpr"])
        dy = float(step.get("dy_ratio", 0.0)) * float(pt["vh"]) * float(pt["dpr"])
        dur = max(120, int(step.get("duration_ms", 320)))
        ex = max(2, min(disp_w - 2, int(round(px + dx))))
        ey = max(2, min(disp_h - 2, int(round(py + dy))))
        _adb(["shell", "input", "swipe", str(px), str(py), str(ex), str(ey), str(dur)], serial=serial, check=False)
    time.sleep(0.25)
