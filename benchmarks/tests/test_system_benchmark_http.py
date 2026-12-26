"""Exercise the shipped command, including actual urllib request handling."""
import json
import os
import subprocess
import sys
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
DEMO_KEY = "ephemeral-benchmark-fixture"


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.rfile.read(int(self.headers.get("Content-Length", "0")))
        self.server.calls.append((self.path, self.headers.get("Authorization")))
        code, body = self.server.reply
        self.send_response(code)
        if code == 302:
            self.send_header("Location", "/login")
        self.end_headers()
        self.wfile.write(body)

    do_POST = do_GET


class BenchmarkCommandTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        thread.start()
        cls.addClassCleanup(cls.server.server_close)
        cls.addClassCleanup(cls.server.shutdown)

    def setUp(self):
        self.server.calls = []
        self.server.reply = (200, b'{"results":[],"envelope":{}}')

    def bench(self, *args, key=DEMO_KEY, status=0):
        env = dict(os.environ, OPTIMAL_BENCH_KEY=key)
        proc = subprocess.run(
            [sys.executable, "-B", "benchmarks/scripts/system_benchmark.py",
             "--engine-url", f"http://127.0.0.1:{self.server.server_port}",
             "--endpoints", "search", "--requests", "1", "--warmup", "0", *args],
            cwd=ROOT, env=env, capture_output=True, text=True, timeout=10,
        )
        self.assertNotIn(DEMO_KEY, proc.stdout + proc.stderr)
        self.assertEqual(proc.returncode, status, proc.stderr)
        if proc.stdout:
            return json.loads(proc.stdout)
        self.assertIn("error:", proc.stderr)
        self.assertNotIn("Traceback", proc.stderr)
        return None

    def test_authenticated_get_post_and_warmup(self):
        result = self.bench("--authenticated", "--endpoints", "search,rag", "--warmup", "1")
        self.assertTrue(result["passed"])
        self.assertEqual([a for _, a in self.server.calls], ["Bearer " + DEMO_KEY] * 4)
        self.assertEqual([e["requests"] for e in result["endpoints"]], [1, 1])

    def test_key_requires_opt_in(self):
        self.assertTrue(self.bench()["passed"])
        self.assertIsNone(self.server.calls[0][1])

    def test_no_following_redirects_or_counting_errors_as_success(self):
        for code, body in [(302, b""), (401, b""), (429, b""), (200, b"<html>login</html>"),
                           (200, b'{"error":"denied"}'), (200, b"{}")]:
            with self.subTest(code=code, body=body):
                self.server.calls.clear()
                self.server.reply = code, body
                result = self.bench("--authenticated", status=2)
                self.assertEqual(len(self.server.calls), 1)
                self.assertIsNotNone(result)
                metrics = result["endpoints"][0]
                self.assertEqual(metrics["status_counts"], {str(code): 1})
                self.assertEqual(metrics["successes"], 0)
                self.assertFalse(metrics["passed"])

    def test_refuses_unsafe_or_empty_runs_before_network_io(self):
        cases = [
            (["--authenticated"], ""),
            (["--authenticated"], DEMO_KEY + "\ninvalid"),
            (["--authenticated", "--engine-url", "http://example.invalid"], DEMO_KEY),
            (["--engine-url", "https://unsafe:password@example.invalid"], DEMO_KEY),
            (["--engine-url", "http://127.0.0.1/?secret=example"], DEMO_KEY),
            (["--endpoints", " , "], ""),
            (["--requests", "0"], ""),
            (["--concurrency", "-1"], ""),
            (["--warmup", "-1"], ""),
            (["--timeout", "nan"], ""),
            (["--request-rate", "inf"], ""),
            (["--profile", "soak", "--endpoints", "assemble"], ""),
        ]
        for args, key in cases:
            with self.subTest(args=args):
                self.assertIsNone(self.bench(*args, key=key, status=2))
        self.assertEqual(self.server.calls, [])


if __name__ == "__main__":
    unittest.main()
