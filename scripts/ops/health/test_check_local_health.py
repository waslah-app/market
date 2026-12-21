"""Real-socket tests for check-local-health.py (#108): no mocks of the probe."""
import importlib.util
import json
import pathlib
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer

_spec = importlib.util.spec_from_file_location(
    "clh", pathlib.Path(__file__).with_name("check-local-health.py"))
clh = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(clh)


def _serve(routes):
    class H(BaseHTTPRequestHandler):
        def do_GET(self):
            code, body = routes.get(self.path, (404, {}))
            raw = json.dumps(body).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def log_message(self, *a):
            pass

    srv = HTTPServer(("127.0.0.1", 0), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv


class Probe(unittest.TestCase):
    def _run(self, routes):
        srv = _serve(routes)
        try:
            return clh.probe("t", f"http://127.0.0.1:{srv.server_port}", 2)
        finally:
            srv.shutdown()

    def test_healthy(self):
        r = self._run({"/health": (200, {"status": "ok"}),
                       "/ready": (200, {"status": "ready", "database": "ok"})})
        self.assertTrue(r["healthy"])

    def test_ready_503_is_failure(self):
        r = self._run({"/health": (200, {"status": "ok"}),
                       "/ready": (503, {"database": "unavailable"})})
        self.assertFalse(r["healthy"])

    def test_200_with_schema_missing_is_failure(self):
        r = self._run({"/health": (200, {"status": "ok"}),
                       "/ready": (200, {"database": "schema_missing"})})
        self.assertFalse(r["healthy"])
        self.assertEqual(r["checks"]["/ready"]["status"], 200)

    def test_stopped_server_is_failure(self):
        srv = _serve({})
        port = srv.server_port
        srv.shutdown()
        srv.server_close()
        r = clh.probe("t", f"http://127.0.0.1:{port}", 1)
        self.assertFalse(r["healthy"])
        self.assertIsNone(r["checks"]["/health"]["status"])

    def test_exit_codes(self):
        self.assertEqual(clh.main([]), 2)
        srv = _serve({"/health": (200, {}), "/ready": (200, {"database": "ok"})})
        try:
            rc = clh.main(["--report", "/tmp/clh-report.json",
                           f"a=http://127.0.0.1:{srv.server_port}"])
        finally:
            srv.shutdown()
        self.assertEqual(rc, 0)


if __name__ == "__main__":
    unittest.main()
