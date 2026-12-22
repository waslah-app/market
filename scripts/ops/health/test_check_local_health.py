"""Real-socket tests for check-local-health.py (#108): no mocks of the probe.

Every server here is a real HTTP listener on 127.0.0.1. The bodies are the shapes
Market services answer on main 62201af9 (cited per case), not invented ones, so a
probe that passes here has been measured against the contracts it will meet:

  * delivery  /delivery/ready   200 {"status":"ready","checks":[{"name":"database","ok":true}]}
                                503 {"status":"unavailable","checks":[{... "ok":false,"detail":"schema_missing"}]}
                                (services/delivery/src/http/readiness.ts buildReadinessResponse)
  * marketplace /health         200 {"status":"unavailable","mode":...}
                                (services/marketplace/src/http/app.ts)
  * customers /health           200 {"status":"degraded"}  (services/customers/src/http/app.ts)

This is NOT a run against a real Market service; that remains NOT VERIFIED.
"""
import importlib.util
import json
import pathlib
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer

_spec = importlib.util.spec_from_file_location(
    "clh", pathlib.Path(__file__).with_name("check-local-health.py"))
clh = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(clh)

DB_OK = {"name": "database", "ok": True}
READY = {"status": "ready", "checks": [DB_OK], "not_claimed": [], "dependencies": []}


def _serve(routes):
    class H(BaseHTTPRequestHandler):
        def do_GET(self):
            code, body = routes.get(self.path, (404, {"error": "not_found"}))
            raw = body if isinstance(body, bytes) else json.dumps(body).encode()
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
    def _run(self, routes, opts=""):
        srv = _serve(routes)
        try:
            spec = f"t=http://127.0.0.1:{srv.server_port}" + (f"@{opts}" if opts else "")
            return clh.probe(clh.parse_target(spec), 2)
        finally:
            srv.shutdown()
            srv.server_close()

    # ── healthy ─────────────────────────────────────────────────────────────
    def test_healthy_default_paths(self):
        r = self._run({"/health": (200, {"status": "ok"}), "/ready": (200, READY)})
        self.assertEqual(r["verdict"], "ready")

    def test_healthy_delivery_paths(self):
        r = self._run({"/delivery/health": (200, {"status": "ok"}),
                       "/delivery/ready": (200, READY)},
                      "health=/delivery/health,ready=/delivery/ready")
        self.assertEqual(r["verdict"], "ready")
        self.assertEqual(r["ready"]["path"], "/delivery/ready")

    def test_informational_dependency_does_not_gate(self):
        body = dict(READY, dependencies=[{"name": "marketplace", "ok": False,
                                          "detail": "unavailable", "gates_readiness": False}])
        r = self._run({"/health": (200, {"status": "ok"}), "/ready": (200, body)})
        self.assertEqual(r["verdict"], "ready")

    # ── DB / schema unavailable ─────────────────────────────────────────────
    def test_delivery_503_schema_missing(self):
        body = {"status": "unavailable",
                "checks": [{"name": "database", "ok": False, "detail": "schema_missing"}]}
        r = self._run({"/health": (200, {"status": "ok"}), "/ready": (503, body)})
        self.assertEqual(r["verdict"], "fail")
        self.assertTrue(r["live"]["ok"], "liveness and readiness are separate answers")
        self.assertIn("http_503", r["ready"]["reason"])
        self.assertIn("schema_missing", r["ready"]["reason"])

    def test_200_with_schema_missing_is_failure(self):
        r = self._run({"/health": (200, {"status": "ok"}),
                       "/ready": (200, {"database": "schema_missing"})})
        self.assertEqual(r["verdict"], "fail")
        self.assertEqual(r["ready"]["status"], 200)

    def test_200_with_failed_check_is_failure(self):
        body = {"status": "ready", "checks": [{"name": "database", "ok": False}]}
        r = self._run({"/health": (200, {"status": "ok"}), "/ready": (200, body)})
        self.assertEqual(r["verdict"], "fail")
        self.assertIn("ok=false", r["ready"]["reason"])

    def test_200_with_failure_detail_is_failure(self):
        body = {"status": "ready", "checks": [{"name": "database", "detail": "unreachable"}]}
        r = self._run({"/health": (200, {"status": "ok"}), "/ready": (200, body)})
        self.assertEqual(r["verdict"], "fail")

    # ── liveness that a 200 does not prove ──────────────────────────────────
    def test_marketplace_200_unavailable_is_not_live(self):
        r = self._run({"/health": (200, {"status": "unavailable", "mode": "postgres"})},
                      "ready=none")
        self.assertEqual(r["verdict"], "fail")
        self.assertEqual(r["live"]["reason"], "status=unavailable")

    def test_customers_200_degraded_is_not_live(self):
        r = self._run({"/health": (200, {"status": "degraded"})}, "ready=none")
        self.assertEqual(r["verdict"], "fail")

    def test_missing_ready_route_is_failure_not_skip(self):
        r = self._run({"/health": (200, {"status": "ok"})})
        self.assertEqual(r["verdict"], "fail")
        self.assertEqual(r["ready"]["status"], 404)

    def test_non_json_200_liveness_is_judged_by_status_and_flagged(self):
        r = self._run({"/health": (200, b"OK"), "/ready": (200, READY)})
        self.assertEqual(r["verdict"], "ready")
        self.assertEqual(r["live"]["reason"], "body_not_json")

    # ── R110-3: readiness must be a JSON object ─────────────────────────────
    def test_ready_200_html_is_failure(self):
        html = b"<html><body><h1>502 Bad Gateway</h1></body></html>"
        r = self._run({"/health": (200, {"status": "ok"}), "/ready": (200, html)})
        self.assertEqual(r["verdict"], "fail")
        self.assertFalse(r["ready"]["ok"])
        self.assertEqual(r["ready"]["reason"], "body_not_json")

    def test_ready_200_malformed_json_is_failure(self):
        r = self._run({"/health": (200, {"status": "ok"}),
                       "/ready": (200, b'{"status": "ready", "checks": [')})
        self.assertEqual(r["verdict"], "fail")
        self.assertEqual(r["ready"]["reason"], "body_not_json")

    def test_ready_200_json_array_is_failure(self):
        r = self._run({"/health": (200, {"status": "ok"}), "/ready": (200, b'["ready"]')})
        self.assertEqual(r["verdict"], "fail")
        self.assertEqual(r["ready"]["reason"], "body_not_object")

    def test_ready_200_valid_json_is_ready(self):
        r = self._run({"/health": (200, {"status": "ok"}), "/ready": (200, READY)})
        self.assertEqual(r["verdict"], "ready")
        self.assertIsNone(r["ready"]["reason"])

    # ── R110-2: the verdict reads the whole body, bounded ───────────────────
    @staticmethod
    def _late_failure_body(min_len):
        # A failing check placed after long informational fields, as reproduced in
        # review (543 bytes): a 400-byte read cut it off and judged the 200 healthy.
        pad = [{"name": f"dep{i}", "ok": True, "detail": "x" * 40} for i in range(64)]
        body = {"status": "ready", "dependencies": pad,
                "checks": [DB_OK, {"name": "schema", "ok": False, "detail": "schema_missing"}]}
        raw = json.dumps(body).encode()
        assert len(raw) > min_len and raw.index(b"schema_missing") > min_len
        return raw

    def test_ready_late_failure_beyond_400_bytes_is_failure(self):
        raw = self._late_failure_body(400)
        r = self._run({"/health": (200, {"status": "ok"}), "/ready": (200, raw)})
        self.assertEqual(r["verdict"], "fail")
        self.assertIn("schema_missing", r["ready"]["reason"])
        self.assertEqual(r["ready"]["body_bytes"], len(raw))
        self.assertEqual(len(r["ready"]["body"].encode()), clh.REPORT_EXCERPT_BYTES,
                         "the report keeps an excerpt; the verdict used the full body")

    def test_liveness_late_failure_beyond_400_bytes_is_failure(self):
        raw = json.dumps({"mode": "postgres", "note": "y" * 600,
                          "status": "unavailable"}).encode()
        r = self._run({"/health": (200, raw)}, "ready=none")
        self.assertEqual(r["verdict"], "fail")
        self.assertEqual(r["live"]["reason"], "status=unavailable")

    def test_ready_body_over_cap_is_failure(self):
        raw = json.dumps({"status": "ready", "pad": "z" * (clh.MAX_BODY_BYTES + 10)}).encode()
        r = self._run({"/health": (200, {"status": "ok"}), "/ready": (200, raw)})
        self.assertEqual(r["verdict"], "fail")
        self.assertTrue(r["ready"]["body_too_large"])
        self.assertTrue(r["ready"]["reason"].startswith("body_too_large"))

    def test_health_body_over_cap_is_failure(self):
        raw = json.dumps({"status": "ok", "pad": "z" * (clh.MAX_BODY_BYTES + 10)}).encode()
        r = self._run({"/health": (200, raw)}, "ready=none")
        self.assertEqual(r["verdict"], "fail")
        self.assertTrue(r["live"]["reason"].startswith("body_too_large"))

    def test_ready_body_exactly_at_cap_is_judged(self):
        skeleton = json.dumps({"status": "ready", "pad": ""}).encode()
        raw = json.dumps({"status": "ready",
                          "pad": "a" * (clh.MAX_BODY_BYTES - len(skeleton))}).encode()
        self.assertEqual(len(raw), clh.MAX_BODY_BYTES)
        r = self._run({"/health": (200, {"status": "ok"}), "/ready": (200, raw)})
        self.assertEqual(r["verdict"], "ready")
        self.assertFalse(r["ready"]["body_too_large"])

    def test_503_body_over_cap_is_failure(self):
        raw = json.dumps({"status": "unavailable", "pad": "q" * (clh.MAX_BODY_BYTES + 1)}).encode()
        r = self._run({"/health": (200, {"status": "ok"}), "/ready": (503, raw)})
        self.assertEqual(r["verdict"], "fail")
        self.assertTrue(r["ready"]["body_too_large"])

    # ── stopped service ─────────────────────────────────────────────────────
    def test_stopped_server_is_failure(self):
        srv = _serve({})
        port = srv.server_port
        srv.shutdown()
        srv.server_close()
        r = clh.probe(clh.parse_target(f"t=http://127.0.0.1:{port}"), 1)
        self.assertEqual(r["verdict"], "fail")
        self.assertIsNone(r["live"]["status"])
        self.assertEqual(r["live"]["reason"], "connection_failed")

    # ── declared absence of readiness ───────────────────────────────────────
    def test_ready_none_is_live_only(self):
        r = self._run({"/health": (200, {"status": "ok"})}, "ready=none")
        self.assertEqual(r["verdict"], "live_only")
        self.assertEqual(r["ready"]["reason"], "ready_not_exposed")


class Cli(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.report = str(pathlib.Path(self.tmp.name) / "r.json")

    def tearDown(self):
        self.tmp.cleanup()

    def _main(self, *specs):
        return clh.main(["--report", self.report, *specs])

    def test_usage_errors(self):
        self.assertEqual(clh.main([]), clh.EXIT_USAGE)
        for bad in ("noequals", "t=ftp://x", "t=http://x@ready=rel", "t=http://x@bogus=/a",
                    "t=http://x@health=none", "=http://x"):
            self.assertEqual(self._main(bad), clh.EXIT_USAGE, bad)

    def test_exit_codes_and_report(self):
        good = _serve({"/health": (200, {"status": "ok"}), "/ready": (200, READY)})
        live = _serve({"/health": (200, {"status": "ok"})})
        dead = _serve({"/health": (200, {"status": "ok"}),
                       "/ready": (503, {"status": "unavailable"})})
        try:
            g = f"g=http://127.0.0.1:{good.server_port}"
            l = f"l=http://127.0.0.1:{live.server_port}@ready=none"
            d = f"d=http://127.0.0.1:{dead.server_port}"
            self.assertEqual(self._main(g), clh.EXIT_OK)
            self.assertEqual(self._main(g, l), clh.EXIT_NOT_CLAIMED)
            self.assertEqual(self._main(g, l, d), clh.EXIT_FAIL)
            report = json.loads(pathlib.Path(self.report).read_text(encoding="utf-8"))
            self.assertEqual([r["verdict"] for r in report], ["ready", "live_only", "fail"])
        finally:
            for s in (good, live, dead):
                s.shutdown()
                s.server_close()


if __name__ == "__main__":
    unittest.main()
