#!/usr/bin/env python3
"""Status of this Linux machine as JSON, for the KOReader dashboard. Standard library only, read-only.

GET /status with header X-Dash-Token. Nothing is measured while nobody asks.

Environment:
  SERVERDASH_TOKEN_FILE  file holding the token (required)
  SERVERDASH_BIND        address to listen on (default 127.0.0.1)
  SERVERDASH_PORT        default 18090
  SERVERDASH_NAME        title of the page (default: host name)
  SERVERDASH_EXTRA       optional JSON file with your own tiles, sections and alarms (see README)
"""
from __future__ import annotations

import hmac
import json
import os
import shutil
import socket
import subprocess
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

SLOW_S = 15  # services and containers are read at most this often
CPU_WINDOW_S = 30  # an older CPU sample says nothing about now
THRESHOLDS = {"ram": [85, 95], "disk": [80, 90], "swap": [80, 95]}  # warning, critical (%)


def run(*cmd: str) -> list[str]:
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=8)
    if r.returncode != 0:
        raise RuntimeError(f"{cmd[0]}: {(r.stderr.strip() or 'failed')[:80]}")
    return r.stdout.splitlines()


def cpu_ticks() -> tuple[int, int]:
    v = [int(x) for x in Path("/proc/stat").read_text().split("\n", 1)[0].split()[1:9]]
    return sum(v), v[3] + v[4]


def memory() -> tuple[dict, dict]:
    m = {k: int(v.split()[0]) * 1024
         for k, v in (line.split(":") for line in Path("/proc/meminfo").read_text().splitlines())}
    return ({"used_b": m["MemTotal"] - m["MemAvailable"], "total_b": m["MemTotal"]},
            {"used_b": m["SwapTotal"] - m["SwapFree"], "total_b": m["SwapTotal"]})


def disk() -> dict:
    d = os.statvfs("/")
    used, free = (d.f_blocks - d.f_bfree) * d.f_frsize, d.f_bavail * d.f_frsize
    return {"free_b": free, "pct": round(100 * used / (used + free), 1)}  # same formula as df


def services() -> dict:
    def units(state: str) -> list[str]:
        lines = run("systemctl", "list-units", "--type=service", f"--state={state}",
                    "--plain", "--no-legend", "--no-pager")
        return [line.split()[0].removesuffix(".service") for line in lines if line.strip()]
    return {"running": len(units("running")), "failed": units("failed")}


def containers() -> dict:
    rows = [line.split("\t") for line in run("docker", "ps", "-a", "--format", "{{.Names}}\t{{.State}}\t{{.Status}}")]
    bad = [n for n, state, status in rows if state in ("restarting", "dead") or "(unhealthy)" in status]
    return {"running": sum(1 for r in rows if r[1] == "running"), "bad": bad}


def level(title: str, pct: float, limits: list[int]) -> list[dict]:
    if pct < limits[0]:
        return []
    return [{"title": f"{title} {pct:.0f}%", "critical": pct >= limits[1]}]


class Status:
    def __init__(self, name: str, extra: Path | None):
        self.name, self.extra = name, extra
        self.lock = threading.Lock()
        self.cpu: tuple[float, tuple[int, int]] | None = None
        self.cpu_pct = 0
        self.slow: dict = {}
        self.slow_at: float | None = None

    def read_cpu(self) -> int:
        if self.cpu is None or time.monotonic() - self.cpu[0] > CPU_WINDOW_S:
            self.cpu = (time.monotonic(), cpu_ticks())
            time.sleep(0.5)
        now = cpu_ticks()
        total, idle = now[0] - self.cpu[1][0], now[1] - self.cpu[1][1]
        if total > 0:
            self.cpu_pct = round(100 * (1 - idle / total))
        self.cpu = (time.monotonic(), now)
        return self.cpu_pct

    def read_slow(self) -> dict:
        if self.slow_at is None or time.monotonic() - self.slow_at >= SLOW_S:
            out: dict = {"problems": []}
            for name, tool, read in (("services", "systemctl", services), ("containers", "docker", containers)):
                if shutil.which(tool):
                    try:
                        out[name] = read()
                    except Exception as e:  # say it on the page, keep the rest
                        out["problems"].append(f"{name} not readable: {e}")
            self.slow, self.slow_at = out, time.monotonic()
        return self.slow

    def read_extra(self) -> tuple[dict, list[str]]:
        if not self.extra:
            return {}, []
        try:
            d = json.loads(self.extra.read_text())
            if not isinstance(d, dict):
                raise ValueError("not a JSON object")
            for key in ("tiles", "sections", "alarms"):
                if not all(isinstance(x, dict) for x in d.get(key, [])):
                    raise ValueError(f"{key} must be a list of objects")
            return d, []
        except Exception as e:
            return {}, [f"extra file not readable: {e}"]

    def snapshot(self) -> dict:
        with self.lock:
            cpu, slow = self.read_cpu(), self.read_slow()
        extra, extra_problems = self.read_extra()
        (ram, swap), dsk = memory(), disk()
        load, cores = [round(x, 1) for x in os.getloadavg()], os.cpu_count() or 1
        svc, ctr = slow.get("services"), slow.get("containers")

        alarms = [{"title": f"{n}: failed", "critical": True} for n in (svc["failed"] if svc else [])]
        alarms += [{"title": f"container {n}: down", "critical": True} for n in (ctr["bad"] if ctr else [])]
        alarms += level("Disk", dsk["pct"], THRESHOLDS["disk"])
        alarms += level("RAM", 100 * ram["used_b"] / ram["total_b"], THRESHOLDS["ram"])
        if swap["total_b"]:
            alarms += level("Swap", 100 * swap["used_b"] / swap["total_b"], THRESHOLDS["swap"])
        if load[1] > 2 * cores:
            alarms.append({"title": f"Load {load[1]} on {cores} cores", "critical": False})
        alarms += [{"title": p, "critical": False} for p in slow["problems"] + extra_problems]
        alarms += extra.get("alarms", [])
        alarms.sort(key=lambda a: not a.get("critical"))
        critical = sum(1 for a in alarms if a.get("critical"))

        tiles = list(extra.get("tiles", []))
        tiles.append({"name": "Alarms", "value": len(alarms), "note": f"{critical} critical", "alert": critical > 0})
        if svc:
            n = len(svc["failed"])
            tiles.append({"name": "Failed services", "value": n, "note": f"of {svc['running'] + n}", "alert": n > 0})
        if ctr:
            n = len(ctr["bad"])
            tiles.append({"name": "Containers", "value": ctr["running"], "note": f"{n} down", "alert": n > 0})
        days = float(Path("/proc/uptime").read_text().split()[0]) / 86400
        tiles.append({"name": "Uptime", "value": f"{days:.0f}" if days >= 1 else f"{days * 24:.0f}h",
                      "note": "days" if days >= 1 else "", "alert": False})

        return {"ok": True, "name": self.name, "cpu_pct": cpu, "cores": cores, "load": load,
                "ram": ram, "swap": swap, "disk": dsk, "thresholds": THRESHOLDS, "tiles": tiles[:4],
                "sections": extra.get("sections", []), "alarms": alarms,
                "machine": extra.get("machine", ""), "note": extra.get("note", "")}


def make_server(bind: str, port: int, token: str, status: Status) -> ThreadingHTTPServer:
    class Handler(BaseHTTPRequestHandler):
        timeout = 10

        def reply(self, code: int, body: dict) -> None:
            raw = json.dumps(body, ensure_ascii=False).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def do_GET(self) -> None:
            if not hmac.compare_digest(self.headers.get("X-Dash-Token", "").encode(), token.encode()):
                return self.reply(401, {"ok": False, "error": "unauthorized"})
            if self.path != "/status":
                return self.reply(404, {"ok": False, "error": "not found"})
            try:
                body = status.snapshot()
            except Exception as e:
                return self.reply(500, {"ok": False, "error": f"{type(e).__name__}: {e}"})
            self.reply(200, body)

        def log_message(self, *args) -> None:
            pass

    return ThreadingHTTPServer((bind, port), Handler)


def main() -> None:
    env = os.environ
    token = Path(env["SERVERDASH_TOKEN_FILE"]).read_text().strip() if env.get("SERVERDASH_TOKEN_FILE") else ""
    if len(token) < 16:
        raise SystemExit("SERVERDASH_TOKEN_FILE must name a file with a token of at least 16 characters")
    extra = Path(env["SERVERDASH_EXTRA"]) if env.get("SERVERDASH_EXTRA") else None
    status = Status(env.get("SERVERDASH_NAME") or socket.gethostname(), extra)
    make_server(env.get("SERVERDASH_BIND", "127.0.0.1"), int(env.get("SERVERDASH_PORT", "18090")), token, status).serve_forever()


if __name__ == "__main__":
    main()
