"""Real-service run of check-local-health.py (#108 criterion 3 · CLM-0838).

No stubs: the three default-profile Market services of infra/compose/compose.yaml
(marketplace, search, delivery) are started from source (`node --import tsx
src/http/server.ts`, the same entry as their `start` script) against a real
PostgreSQL, after their own migrations (`src/db/migrate-cli.ts`). The probe reads
the committed infra/compose/health-targets.txt; `--base` swaps only the compose host
name for a local port, the declared paths are probed as committed.

Three cases, each with its measured exit code:
  1. healthy      — all three up on a migrated database  -> exit 3 (delivery `ready`;
                    marketplace/search `live_only`: no anonymous readiness route), and
                    delivery alone -> exit 0;
  2. stopped      — marketplace killed                     -> exit 1, connection refused;
  3. no database  — delivery on an empty database          -> exit 1, `schema_missing`;
                    search on an unreachable database      -> exit 1, health 503.

Requires MARKET_HEALTH_REAL_DATABASE_URL (a superuser URL on a disposable server; the
test creates and drops its own databases). Without it the test is skipped, unless
MARKET_HEALTH_REAL_REQUIRE=1 (CI) — then a missing database is a failure, not a skip.
Synthetic only: no production URL, no hosting provider, no Supabase, no secrets (a random key
per run for WASLA_SERVICE_AUTH_KEYS).
"""
import importlib.util
import json
import os
import pathlib
import secrets
import socket
import subprocess
import tempfile
import time
import unittest
import urllib.error
import urllib.parse
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parents[3]
TARGETS = ROOT / "infra/compose/health-targets.txt"
PROBE = pathlib.Path(__file__).with_name("check-local-health.py")
ADMIN_URL = os.environ.get("MARKET_HEALTH_REAL_DATABASE_URL", "")
REQUIRE = os.environ.get("MARKET_HEALTH_REAL_REQUIRE") == "1"
SERVICES = ("marketplace", "search", "delivery")
BOOT_SECONDS = 90

_spec = importlib.util.spec_from_file_location("clh", PROBE)
clh = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(clh)


def _with_db(url, name):
    parts = urllib.parse.urlsplit(url)
    return urllib.parse.urlunsplit(parts._replace(path="/" + name))


def _psql(sql):
    subprocess.run(["psql", ADMIN_URL, "-v", "ON_ERROR_STOP=1", "-qc", sql],
                   check=True, capture_output=True, text=True, timeout=60)


def _free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def _closed_port():
    return _free_port()  # bound then released: nothing listens there


def _get(url):
    try:
        with urllib.request.urlopen(url, timeout=3) as r:
            return r.status, r.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()
    except OSError:
        return None, b""


class Service:
    def __init__(self, name, database_url, log_dir, env_extra):
        self.name, self.port = name, _free_port()
        env = dict(os.environ, DATABASE_URL=database_url, PORT=str(self.port),
                   NODE_ENV="development", **env_extra)
        self.log = open(pathlib.Path(log_dir) / f"{name}-{self.port}.log", "w+", encoding="utf-8")
        self.proc = subprocess.Popen(["node", "--import", "tsx", "src/http/server.ts"],
                                     cwd=ROOT / "services" / name, env=env,
                                     stdout=self.log, stderr=subprocess.STDOUT)

    @property
    def base(self):
        return f"http://127.0.0.1:{self.port}"

    def wait_listening(self):
        deadline = time.monotonic() + BOOT_SECONDS
        while time.monotonic() < deadline:
            if self.proc.poll() is not None:
                break
            if _get(self.base + "/health")[0] is not None:
                return
            time.sleep(0.5)
        self.log.seek(0)
        raise AssertionError(f"{self.name} did not listen (rc={self.proc.poll()}):\n{self.log.read()[-3000:]}")

    def stop(self):
        if self.proc.poll() is None:
            self.proc.terminate()
            try:
                self.proc.wait(timeout=15)
            except subprocess.TimeoutExpired:
                self.proc.kill()
                self.proc.wait(timeout=5)
        self.log.close()


def _run_probe(args):
    with tempfile.TemporaryDirectory() as d:
        report = pathlib.Path(d) / "r.json"
        proc = subprocess.run(["python3", str(PROBE), "--report", str(report), *args],
                              capture_output=True, text=True, timeout=60)
        results = json.loads(report.read_text(encoding="utf-8")) if report.exists() else None
    return proc.returncode, {r["name"]: r for r in results or []}, proc.stdout + proc.stderr


@unittest.skipUnless(ADMIN_URL or REQUIRE, "MARKET_HEALTH_REAL_DATABASE_URL not set")
class RealServices(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if not ADMIN_URL:
            raise AssertionError("MARKET_HEALTH_REAL_REQUIRE=1 but MARKET_HEALTH_REAL_DATABASE_URL is empty")
        tag = f"{os.getpid()}_{secrets.token_hex(3)}"
        cls.migrated_db, cls.empty_db = f"wasla_health_real_{tag}", f"wasla_health_empty_{tag}"
        _psql(f"CREATE DATABASE {cls.migrated_db}")
        _psql(f"CREATE DATABASE {cls.empty_db}")
        cls.migrated_url = _with_db(ADMIN_URL, cls.migrated_db)
        cls.empty_url = _with_db(ADMIN_URL, cls.empty_db)
        for name in SERVICES:
            subprocess.run(["node", "--import", "tsx", "src/db/migrate-cli.ts"],
                           cwd=ROOT / "services" / name, env=dict(os.environ, DATABASE_URL=cls.migrated_url),
                           check=True, capture_output=True, text=True, timeout=180)
        cls.log_dir = tempfile.mkdtemp(prefix="market-health-real-")
        cls.env = {"WASLA_SERVICE_AUTH_KEYS": f"ci-probe:active:{secrets.token_urlsafe(48)}",
                   "WASLA_SERVICE_AUTH_ACTIVE_KID": "ci-probe"}
        cls.running = {n: Service(n, cls.migrated_url, cls.log_dir, cls.env) for n in SERVICES}
        for svc in cls.running.values():
            svc.wait_listening()

    @classmethod
    def tearDownClass(cls):
        for svc in getattr(cls, "running", {}).values():
            svc.stop()
        for db in (getattr(cls, "migrated_db", None), getattr(cls, "empty_db", None)):
            if db:
                _psql(f"DROP DATABASE IF EXISTS {db} WITH (FORCE)")

    def _targets_args(self, bases):
        args = ["--targets-file", str(TARGETS)]
        for name, base in bases.items():
            args += ["--base", f"{name}={base}"]
        return args

    def _committed_line(self, name):
        return next(s for s in clh.read_targets_file(TARGETS) if s.startswith(name + "="))

    # Test order is alphabetical; case 2 stops marketplace, so it runs last (test_3_...).
    def test_1_healthy_stack(self):
        rc, by, out = _run_probe(self._targets_args({n: s.base for n, s in self.running.items()}))
        self.assertEqual(rc, clh.EXIT_NOT_CLAIMED, out)
        self.assertEqual(by["delivery"]["verdict"], "ready", out)
        self.assertEqual(by["delivery"]["ready"]["status"], 200)
        for name in ("marketplace", "search"):
            self.assertEqual(by[name]["verdict"], "live_only", out)
            self.assertEqual(by[name]["live"]["status"], 200)
        # delivery alone, from its committed line: every claim measured -> success.
        with tempfile.NamedTemporaryFile("w", suffix=".txt", delete=False, encoding="utf-8") as fh:
            fh.write(self._committed_line("delivery") + "\n")
        rc, by, out = _run_probe(["--targets-file", fh.name, "--base", f"delivery={self.running['delivery'].base}"])
        self.assertEqual(rc, clh.EXIT_OK, out)

    def test_1b_search_ready_is_auth_gated(self):
        # Why search is declared ready=none: anonymous GET is refused, not answered.
        status, _ = _get(self.running["search"].base + "/search/ready")
        self.assertEqual(status, 401)

    def test_2_no_database(self):
        empty = Service("delivery", self.empty_url, self.log_dir, self.env)
        unreachable = Service("search", f"postgresql://postgres:x@127.0.0.1:{_closed_port()}/none",
                              self.log_dir, self.env)
        try:
            empty.wait_listening()
            unreachable.wait_listening()
            rc, by, out = _run_probe(self._targets_args({"delivery": empty.base, "search": unreachable.base,
                                                         "marketplace": self.running["marketplace"].base}))
            self.assertEqual(rc, clh.EXIT_FAIL, out)
            d = by["delivery"]
            self.assertEqual(d["verdict"], "fail", out)
            self.assertEqual(d["ready"]["status"], 503)
            self.assertIn("schema_missing", d["ready"]["body"])
            s = by["search"]
            self.assertEqual(s["verdict"], "fail", out)
            self.assertEqual(s["live"]["status"], 503)
            self.assertIn("unavailable", s["live"]["body"])
        finally:
            empty.stop()
            unreachable.stop()

    def test_3_stopped_service(self):
        self.running["marketplace"].stop()
        rc, by, out = _run_probe(self._targets_args({n: s.base for n, s in self.running.items()}))
        self.assertEqual(rc, clh.EXIT_FAIL, out)
        m = by["marketplace"]
        self.assertEqual(m["verdict"], "fail", out)
        self.assertIsNone(m["live"]["status"])
        self.assertEqual(by["delivery"]["verdict"], "ready", out)


if __name__ == "__main__":
    unittest.main()
