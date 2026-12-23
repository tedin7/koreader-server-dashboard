"""python3 -m unittest discover tests  (needs Linux: it reads this machine)"""
import json
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "server"))
import serverdash  # noqa: E402

TOKEN = "test-token-0123456789"


class ServerTest(unittest.TestCase):
    def serve(self, extra):
        srv = serverdash.make_server("127.0.0.1", 0, TOKEN, serverdash.Status("Test", extra))
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        self.addCleanup(srv.server_close)
        self.addCleanup(srv.shutdown)
        return f"http://127.0.0.1:{srv.server_port}"

    def get(self, url, token=TOKEN):
        req = urllib.request.Request(url, headers={"X-Dash-Token": token} if token is not None else {})
        try:
            with urllib.request.urlopen(req, timeout=20) as r:
                return r.status, json.load(r)
        except urllib.error.HTTPError as e:
            return e.code, json.load(e)

    def test_token(self):
        base = self.serve(None)
        for token in (None, "", "wrong"):
            code, body = self.get(base + "/status", token)
            self.assertEqual((code, body), (401, {"ok": False, "error": "unauthorized"}))
        self.assertEqual(self.get(base + "/other")[0], 404)

    def test_example_extra(self):
        base = self.serve(ROOT / "server/extra.example.json")
        for _ in range(2):
            code, d = self.get(base + "/status")
            self.assertEqual(code, 200)
            self.assertTrue(0 <= d["cpu_pct"] <= 100 and 0 < d["disk"]["pct"] <= 100)
            self.assertTrue(0 < d["ram"]["used_b"] < d["ram"]["total_b"])
            self.assertEqual(d["tiles"][0]["name"], "Open tasks")
            self.assertLessEqual(len(d["tiles"]), 4)
            self.assertEqual(d["sections"][0]["title"], "Jobs")
            self.assertIn({"title": "nightly-report: late", "critical": False}, d["alarms"])

    def test_broken_extra_is_an_alarm(self):
        with tempfile.TemporaryDirectory() as t:
            for text in ("{", "[]", '{"alarms": ["x"]}'):
                p = Path(t) / "extra.json"
                p.write_text(text)
                code, d = self.get(self.serve(p) + "/status")
                self.assertEqual(code, 200)
                self.assertTrue(any(a["title"].startswith("extra file not readable") for a in d["alarms"]), text)

    def test_levels(self):
        self.assertEqual(serverdash.level("Disk", 79.9, [80, 90]), [])
        self.assertEqual(serverdash.level("Disk", 80, [80, 90]), [{"title": "Disk 80%", "critical": False}])
        self.assertEqual(serverdash.level("Disk", 90, [80, 90]), [{"title": "Disk 90%", "critical": True}])


if __name__ == "__main__":
    unittest.main()
