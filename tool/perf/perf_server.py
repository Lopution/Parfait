"""Loopback Pixiv stress gateway + perf command broker for `parfait_perf_main.dart`.

Supports realistic mobile network pacing (seeded API RTT, chunked streaming
image delivery to animate watchProgress rings mid-scroll, and deterministic
slow-stall responses) as well as zero-latency mode.
"""

from __future__ import annotations

import collections
import hashlib
import hmac
import json
import secrets
import threading
import time
import urllib.parse
import uuid
from dataclasses import dataclass, field
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any

from stress_fixtures import StressPixivState


@dataclass
class _Client:
    client_id: str
    platform: str
    last_seen: float
    snapshot: dict[str, Any] = field(default_factory=dict)
    pending: list[dict[str, Any]] = field(default_factory=list)


class PerfBrokerState:
    def __init__(self, *, token: str, network_profile: str = "realistic_mobile") -> None:
        self.token = token
        self.network_profile = network_profile
        self.lock = threading.Lock()
        self.pixiv = StressPixivState()
        self.clients: dict[str, _Client] = {}
        self.results: dict[str, dict[str, Any]] = {}
        self.result_events: dict[str, threading.Event] = {}
        self.gateway_stats: dict[str, int] = collections.Counter()

    def enqueue(self, client_id: str, cmd_type: str, args: dict[str, Any]) -> tuple[str, threading.Event]:
        cmd_id = uuid.uuid4().hex[:12]
        ev = threading.Event()
        with self.lock:
            client = self.clients.get(client_id)
            if client is None:
                raise KeyError(f"unknown perf client: {client_id}")
            self.result_events[cmd_id] = ev
            client.pending.append({"id": cmd_id, "type": cmd_type, "args": args})
        return cmd_id, ev

    def heartbeat(self, payload: dict[str, Any]) -> list[dict[str, Any]]:
        cid = str(payload.get("clientId", "")).strip()
        platform = str(payload.get("platform", "unknown"))
        snap = payload.get("snapshot")
        if not isinstance(snap, dict):
            snap = {}
        now = time.time()
        with self.lock:
            client = self.clients.get(cid)
            if client is None:
                client = _Client(client_id=cid, platform=platform, last_seen=now)
                self.clients[cid] = client
            client.last_seen = now
            client.snapshot = snap
            cmds = list(client.pending)
            client.pending.clear()
            return cmds

    def record_result(self, payload: dict[str, Any]) -> None:
        cmd_id = str(payload.get("id", ""))
        with self.lock:
            self.results[cmd_id] = payload
            ev = self.result_events.get(cmd_id)
            if ev is not None:
                ev.set()

    def wait_for_client(self, *, platform_prefix: str = "", timeout: float = 60.0) -> str:
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            with self.lock:
                for cid, client in self.clients.items():
                    if not platform_prefix or cid.startswith(platform_prefix):
                        return cid
            time.sleep(0.15)
        raise TimeoutError(f"Timed out waiting for perf client ({platform_prefix})")

    def send_command(
        self,
        client_id: str,
        cmd_type: str,
        args: dict[str, Any] | None = None,
        *,
        timeout: float = 60.0,
    ) -> dict[str, Any]:
        cmd_id, ev = self.enqueue(client_id, cmd_type, args or {})
        if not ev.wait(timeout):
            raise TimeoutError(f"Command {cmd_type} ({cmd_id}) timed out after {timeout}s")
        with self.lock:
            report = self.results.pop(cmd_id, {})
            self.result_events.pop(cmd_id, None)
        if not report.get("ok"):
            raise RuntimeError(f"Command {cmd_type} failed: {report.get('error')}")
        res = report.get("result")
        return res if isinstance(res, dict) else {}


class _PerfHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, format: str, *args: object) -> None:
        return

    @property
    def _broker(self) -> PerfBrokerState:
        return self.server.broker  # type: ignore[attr-defined]

    def _read_body(self) -> bytes:
        length = int(self.headers.get("Content-Length") or "0")
        if length <= 0:
            return b""
        return self.rfile.read(length)

    def _check_token(self) -> bool:
        tok = (self.headers.get("X-Parfait-Workbench-Token") or "").strip()
        if not tok or not hmac.compare_digest(tok, self._broker.token):
            self._send_json(HTTPStatus.UNAUTHORIZED, {"error": "unauthorized"})
            return False
        return True

    def _send_json(self, status: int, obj: object) -> None:
        raw = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(raw)

    def _gateway_target(self, raw_path: str) -> tuple[bool, str, str]:
        hdr_host = (self.headers.get("X-Parfait-Target-Host") or "").strip().lower()
        if raw_path.startswith("/__pixiv__/"):
            rest = raw_path[len("/__pixiv__/") :]
            if "/" in rest:
                host, sub = rest.split("/", 1)
                return True, hdr_host or host.lower(), "/" + sub
            return True, hdr_host or rest.lower(), "/"
        if hdr_host:
            return True, hdr_host, raw_path
        return False, "", raw_path

    def do_GET(self) -> None:
        split = urllib.parse.urlsplit(self.path)
        is_gw, target_host, gw_path = self._gateway_target(split.path)
        if is_gw:
            self._handle_gateway("GET", target_host, gw_path, split.query, b"")
            return
        self._send_json(404, {"error": "not found"})

    def do_POST(self) -> None:
        split = urllib.parse.urlsplit(self.path)
        is_gw, target_host, gw_path = self._gateway_target(split.path)
        if is_gw:
            self._handle_gateway("POST", target_host, gw_path, split.query, self._read_body())
            return
        if split.path not in ("/api/client/heartbeat", "/api/client/command-result"):
            self._send_json(404, {"error": "not found"})
            return
        if not self._check_token():
            return
        payload = json.loads(self._read_body().decode("utf-8") or "{}")
        if split.path == "/api/client/heartbeat":
            cmds = self._broker.heartbeat(payload)
            self._send_json(200, {"ok": True, "ackSeq": 0, "commands": cmds})
            return
        self._broker.record_result(payload)
        self._send_json(200, {"ok": True})

    def _handle_gateway(
        self,
        method: str,
        target_host: str,
        path: str,
        query: str,
        body: bytes,
    ) -> None:
        status, ctype, data = self._broker.pixiv.handle_request(
            method, target_host, path, query, body
        )
        is_media = ctype.startswith("image/") or ctype == "application/zip"
        with self._broker.lock:
            self._broker.gateway_stats["media" if is_media else "api"] += 1
            self._broker.gateway_stats["bytes"] += len(data)
            profile = self._broker.network_profile

        h = int(hashlib.blake2b(f"{path}?{query}".encode("utf-8"), digest_size=4).hexdigest(), 16)
        if profile == "realistic_mobile":
            if is_media:
                # Deterministic realistic mobile streaming: 40-120ms TTFB + 6 paced chunks
                # so watchProgress rings and concurrent decode arrivals happen mid-scroll.
                # ~3% of thumbnails experience a brief 650ms jitter stall.
                ttfb = 0.035 + (h % 75) / 1000.0
                if (h % 37) == 0 and "/img-original/" not in path:
                    ttfb += 0.55
                time.sleep(ttfb)
                self.send_response(status)
                self.send_header("Content-Type", ctype)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                if self.command == "HEAD":
                    return
                chunks = 8 if len(data) > 40_000 else 3
                step = max(1, (len(data) + chunks - 1) // chunks)
                chunk_pause = (0.018 if "/img-original/" not in path else 0.045)
                try:
                    for off in range(0, len(data), step):
                        self.wfile.write(data[off : off + step])
                        self.wfile.flush()
                        if off + step < len(data):
                            time.sleep(chunk_pause)
                except (BrokenPipeError, ConnectionResetError, OSError):
                    with self._broker.lock:
                        self._broker.gateway_stats["cancelled"] += 1
                return
            else:
                time.sleep(0.045 + (h % 95) / 1000.0)

        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if self.command != "HEAD":
            try:
                self.wfile.write(data)
            except (BrokenPipeError, ConnectionResetError, OSError):
                pass


class PerfBrokerServer:
    def __init__(
        self,
        *,
        port: int = 0,
        network_profile: str = "realistic_mobile",
        token: str | None = None,
    ) -> None:
        self.token = token or secrets.token_urlsafe(24)
        self.broker = PerfBrokerState(token=self.token, network_profile=network_profile)
        self._httpd = ThreadingHTTPServer(("127.0.0.1", port), _PerfHandler)
        self._httpd.allow_reuse_address = True
        self._httpd.daemon_threads = True
        self._httpd.broker = self.broker  # type: ignore[attr-defined]
        self.port = int(self._httpd.server_address[1])
        self._thread: threading.Thread | None = None

    def start(self) -> None:
        self._thread = threading.Thread(target=self._httpd.serve_forever, daemon=True)
        self._thread.start()

    def stop(self) -> None:
        self._httpd.shutdown()
        self._httpd.server_close()

    def __enter__(self) -> PerfBrokerServer:
        self.start()
        return self

    def __exit__(self, *_exc: object) -> None:
        self.stop()
