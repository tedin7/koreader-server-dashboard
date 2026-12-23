"""Serves invented data, to try the plugin without a server:  python3 tests/demo_server.py [port] [--stress]"""
import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

GB = 1 << 30
DEMO = {
    "ok": True, "name": "My server", "note": "jobs checked 2 min ago", "machine": "12 containers · 6/6 sites up",
    "cpu_pct": 23, "cores": 8, "load": [1.9, 1.7, 1.5],
    "ram": {"used_b": 11 * GB, "total_b": 32 * GB}, "swap": {"used_b": GB, "total_b": 8 * GB},
    "disk": {"free_b": 87 * GB, "pct": 82.4}, "thresholds": {"ram": [85, 95], "disk": [80, 90], "swap": [80, 95]},
    "tiles": [
        {"name": "Open tasks", "value": 42, "note": "7 closed today"},
        {"name": "Open errors", "value": 5, "note": "2 new", "alert": True},
        {"name": "Failed services", "value": 1, "note": "of 64", "alert": True},
        {"name": "Alarms", "value": 5, "note": "2 critical", "alert": True}],
    "sections": [
        {"title": "Tasks", "detail": "118 in all", "cells": [
            {"name": "Running", "value": 3}, {"name": "Queued", "value": 11}, {"name": "Ready", "value": 19},
            {"name": "Blocked", "value": 6, "alert": True}, {"name": "Waiting", "value": 3, "alert": True}],
         "lines": ["Next backup tonight at 03:00"]},
        {"title": "Errors", "detail": "shop 3 · blog 1 · api 1"}],
    "alarms": [
        {"title": "photo-backup: failed", "critical": True}, {"title": "container search: down", "critical": True},
        {"title": "Disk 82%", "critical": False}, {"title": "nightly-report: late", "critical": False},
        {"title": "certificate expires in 9 days", "critical": False}],
}
if "--stress" in sys.argv:
    DEMO.update(cpu_pct=100, load=[123.4, 99, 80], note="a very long note " * 8, machine="many things " * 12)
    DEMO["disk"] = {"free_b": 0, "pct": 100}
    DEMO["swap"] = {"used_b": 0, "total_b": 0}
    for t in DEMO["tiles"]:
        t.update(value=123456, note="a note that is too long to fit")
    DEMO["alarms"] = [{"title": f"service-with-a-very-long-name-to-test-the-cut-{i}: failed", "critical": i % 2 == 0}
                      for i in range(108)]


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        raw = json.dumps(DEMO).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def log_message(self, *args):
        pass


port = next((int(a) for a in sys.argv[1:] if a.isdigit()), 18090)
HTTPServer(("127.0.0.1", port), Handler).serve_forever()
