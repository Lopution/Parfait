"""Linux GTK OS E2E driver running under an isolated Xvfb display."""

from __future__ import annotations

import os
import shutil
import subprocess
import time
from pathlib import Path
from typing import Any

from .common import REPO_ROOT, TargetNotFoundError, WorkbenchClient

DEFAULT_LINUX_BUNDLE_EXE = REPO_ROOT / "build" / "linux" / "x64" / "debug" / "bundle" / "parfait"

_XDOTOOL_KEYS = {
    "Escape": "Escape",
    "F11": "F11",
    "Left": "Left",
    "Right": "Right",
    "Space": "space",
    "PageDown": "Page_Down",
    "PageUp": "Page_Up",
    "Ctrl+K": "ctrl+k",
    "Ctrl+R": "ctrl+r",
    "Alt+Left": "alt+Left",
    "Back": "alt+Left",
}


def _find_free_display(start: int = 91, end: int = 120) -> str:
    for num in range(start, end + 1):
        lock = Path(f"/tmp/.X{num}-lock")
        sock = Path(f"/tmp/.X11-unix/X{num}")
        if not lock.exists() and not sock.exists():
            return f":{num}"
    raise RuntimeError("No free Xvfb display number in :91..:120")


def _drain_async(pipe: Any) -> None:
    try:
        for _ in pipe:
            pass
    except Exception:
        pass


class _LinuxDevSession:
    def __init__(
        self,
        *,
        exe_path: Path,
        display: str,
        workbench_url: str,
        token: str,
        dev_root: Path,
        profile_name: str,
        fresh_onboarding: bool,
    ) -> None:
        self.exe_path = exe_path
        self.display = display
        self.workbench_url = workbench_url
        self.token = token
        self.dev_root = dev_root
        self.profile_name = profile_name
        self.fresh_onboarding = fresh_onboarding
        self.proc: subprocess.Popen[str] | None = None
        self.env = os.environ.copy()
        self.env["DISPLAY"] = display
        self.env["GDK_BACKEND"] = "x11"
        self.env["XDG_SESSION_TYPE"] = "x11"
        self.env["LIBGL_ALWAYS_SOFTWARE"] = "1"
        self.env.pop("WAYLAND_DISPLAY", None)
        self.env["PARFAIT_DEV_PROFILE"] = "1"
        self.env["PARFAIT_DEV_INSTANCE"] = "1"
        self.env["PARFAIT_DEV_ROOT"] = str(dev_root)
        self.env["PARFAIT_APP_ID"] = "io.github.lopution.parfait.dev"
        self.wid: str = "root"

    def _find_window_id(self) -> str:
        if self.proc is None:
            return "root"
        xdotool = shutil.which("xdotool") or "/usr/bin/xdotool"
        for _ in range(10):
            res = subprocess.run(
                [xdotool, "search", "--onlyvisible", "--pid", str(self.proc.pid)],
                env=self.env,
                stdin=subprocess.DEVNULL,
                capture_output=True,
                text=True,
                timeout=3.0,
            )
            wins = [ln.strip() for ln in res.stdout.splitlines() if ln.strip()]
            if wins:
                wid = wins[-1]
                subprocess.run([xdotool, "windowfocus", wid], env=self.env, capture_output=True, timeout=3.0)
                return wid
            time.sleep(0.25)
        return "root"

    def is_alive(self) -> bool:
        return self.proc is not None and self.proc.poll() is None

    def stop(self) -> None:
        if self.proc is not None and self.proc.poll() is None:
            self.proc.terminate()
            try:
                self.proc.wait(timeout=4.0)
            except subprocess.TimeoutExpired:
                self.proc.kill()
        self.proc = None


def _xdotool(env: dict[str, str], *args: str) -> None:
    bin_path = shutil.which("xdotool") or "/usr/bin/xdotool"
    subprocess.run(
        [bin_path, *args],
        env=env,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        timeout=5.0,
        check=False,
    )


def _execute_linux_action(
    wb: WorkbenchClient,
    client_id: str,
    env: dict[str, str],
    wid: str,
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
    if stype == "resize_window":
        wb.send_command(client_id, "resizeWindow", {"width": step["width"], "height": step["height"]}, timeout=10.0)
        time.sleep(0.35)
        return
    if stype == "key":
        kname = _XDOTOOL_KEYS.get(str(step.get("key", "")), str(step.get("key", "")))
        if wid != "root":
            _xdotool(env, "windowfocus", wid)
        _xdotool(env, "key", "--clearmodifiers", kname)
        time.sleep(0.25)
        return
    if stype == "type_text":
        _xdotool(env, "type", "--delay", "25", str(step.get("text", "")))
        time.sleep(0.25)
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

    sx = str(int(round(pt["x"])))
    sy = str(int(round(pt["y"])))
    warg = ["--window", wid] if wid != "root" else []
    if stype in ("tap", "click"):
        _xdotool(env, "mousemove", *warg, sx, sy)
        time.sleep(0.06)
        _xdotool(env, "click", "1")
    elif stype == "double_click":
        _xdotool(env, "mousemove", *warg, sx, sy)
        _xdotool(env, "click", "--repeat", "2", "--delay", "80", "1")
    elif stype in ("right_click", "context_action"):
        _xdotool(env, "mousemove", *warg, sx, sy)
        _xdotool(env, "click", "3")
    elif stype == "hover":
        _xdotool(env, "mousemove", *warg, sx, sy)
        time.sleep(max(0.15, float(step.get("duration_ms", 500)) / 1000.0))
    elif stype == "scroll":
        _xdotool(env, "mousemove", *warg, sx, sy)
        dy = float(step.get("dy", -240))
        btn = "5" if dy < 0 else "4"
        ticks = max(2, min(10, round(abs(dy) / 60.0)))
        for _ in range(ticks):
            _xdotool(env, "click", btn)
            time.sleep(0.03)
    elif stype in ("drag", "swipe"):
        dx = float(step.get("dx_ratio", 0.0)) * float(pt["vw"])
        dy = float(step.get("dy_ratio", 0.0)) * float(pt["vh"])
        steps = 10
        ex = int(round(pt["x"] + dx))
        ey = int(round(pt["y"] + dy))
        _xdotool(env, "mousemove", *warg, sx, sy)
        _xdotool(env, "mousedown", "1")
        for i in range(1, steps + 1):
            ix = str(int(round(pt["x"] + dx * i / steps)))
            iy = str(int(round(pt["y"] + dy * i / steps)))
            _xdotool(env, "mousemove", *warg, ix, iy)
            time.sleep(0.03)
        _xdotool(env, "mousemove", *warg, str(ex), str(ey))
        _xdotool(env, "mouseup", "1")
    time.sleep(0.15)
