"""Guard for infra/local/health-targets.txt (#108 criterion 1 · CLM-0838).

The committed targets must be *derived*, not hand-kept:

  * from infra/local/compose.yaml — exactly one target per runtime service of the
    default profile (a service with `command: ["@wasla/<x>-service"]` and no
    `profiles:`), addressed as http://<name>:8080 (the compose network name and
    the shared PORT=8080);
  * from each service's source — every declared path is a literal in
    services/<name>/src/http/*.ts, and a target declared `ready=none` must not
    have a readiness route there (otherwise the probe would under-claim).

A new default service without a target, a profile-gated service in the file, a
renamed route, or a readiness route nobody declared fails this test in `verify`.
Also covers the two probe options added with the file: `--targets-file`, `--base`.
"""
import importlib.util
import pathlib
import re
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[3]
COMPOSE = ROOT / "infra/local/compose.yaml"
TARGETS = ROOT / "infra/local/health-targets.txt"

_spec = importlib.util.spec_from_file_location(
    "clh", pathlib.Path(__file__).with_name("check-local-health.py"))
clh = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(clh)


def compose_services(text):
    """{name: {"command": str|None, "profiles": bool}} for top-level `services:` entries.

    A deliberately small reader for this one file's layout (2-space service keys,
    4-space attributes); it fails loudly rather than guessing if the layout moves.
    """
    lines = text.splitlines()
    try:
        start = lines.index("services:")
    except ValueError as err:
        raise AssertionError("compose.yaml: no top-level `services:`") from err
    services, current = {}, None
    for line in lines[start + 1:]:
        if line and not line.startswith(" ") and not line.startswith("#"):
            break  # next top-level key (volumes:, networks:, ...)
        m = re.match(r"^  ([a-z][a-z0-9-]*):\s*$", line)
        if m:
            current = services.setdefault(m.group(1), {"command": None, "profiles": False})
            continue
        if current is None:
            continue
        if re.match(r"^    profiles:", line):
            current["profiles"] = True
        m = re.match(r'^    command: \["(@wasla/[a-z-]+-service)"\]\s*$', line)
        if m:
            current["command"] = m.group(1)
    if not services:
        raise AssertionError("compose.yaml: no services parsed")
    return services


def service_http_source(name):
    files = sorted((ROOT / "services" / name / "src/http").glob("*.ts"))
    if not files:
        raise AssertionError(f"services/{name}/src/http has no .ts source")
    return "\n".join(f.read_text(encoding="utf-8") for f in files)


# Readiness routes that exist but require a service token (the probe is anonymous by
# design, #108). Measured: search `/search/ready` is internalScoped(search:ready:read)
# in services/search/src/http/app.ts and answers 401 without a token.
AUTH_GATED_READY = {"search": "/search/ready"}


class DerivedTargets(unittest.TestCase):
    def setUp(self):
        self.services = compose_services(COMPOSE.read_text(encoding="utf-8"))
        self.targets = [clh.parse_target(s) for s in clh.read_targets_file(TARGETS)]

    def test_one_target_per_default_runtime_service(self):
        default = {n for n, s in self.services.items() if s["command"] and not s["profiles"]}
        names = [t["name"] for t in self.targets]
        self.assertEqual(len(names), len(set(names)), "duplicate target name")
        self.assertEqual(set(names), default)
        # sanity: the reader really saw the gated and non-Market services
        self.assertTrue(self.services["customers"]["profiles"])
        self.assertIsNone(self.services["postgres"]["command"])

    def test_command_matches_service_name(self):
        for t in self.targets:
            self.assertEqual(self.services[t["name"]]["command"], f"@wasla/{t['name']}-service")

    def test_base_is_compose_network_name_on_port_8080(self):
        self.assertIn('PORT: "8080"', COMPOSE.read_text(encoding="utf-8"))
        for t in self.targets:
            self.assertEqual(t["base"], f"http://{t['name']}:8080")

    def test_declared_paths_exist_in_service_source(self):
        for t in self.targets:
            src = service_http_source(t["name"])
            for key in ("health", "ready"):
                path = t[key]
                if path is not None:
                    self.assertRegex(src, r'["\']' + re.escape(path) + r'["\']',
                                     f"{t['name']} {key}={path} not in source")

    def test_ready_none_means_no_open_readiness_route_in_source(self):
        for t in self.targets:
            if t["ready"] is None:
                src = service_http_source(t["name"])
                routes = set(re.findall(r'app\.get\(\s*"((?:/[a-z-]+)?/ready)"', src))
                gated = AUTH_GATED_READY.get(t["name"])
                if gated is None:
                    self.assertEqual(routes, set(), f"{t['name']} has a readiness route; declare it")
                    continue
                self.assertEqual(routes, {gated})
                # The exception holds only while the route demands a service identity:
                # an anonymous probe cannot measure it. If it becomes OPEN, declare it.
                m = re.search(r'app\.get\(\s*"' + re.escape(gated) + r'",\s*\{\s*config:\s*([A-Za-z]+)', src)
                self.assertIsNotNone(m, f"{gated}: route config not found")
                self.assertNotEqual(m.group(1), "OPEN", f"{gated} is now open; declare ready={gated}")


class GuardCatchesDrift(unittest.TestCase):
    """Negative controls: the reader must see what the guard depends on."""

    def test_new_default_service_is_seen(self):
        text = COMPOSE.read_text(encoding="utf-8").replace(
            "  edge:\n", '  audit:\n    command: ["@wasla/audit-service"]\n  edge:\n', 1)
        services = compose_services(text)
        self.assertEqual(services["audit"], {"command": "@wasla/audit-service", "profiles": False})

    def test_profile_gating_is_seen(self):
        services = compose_services(COMPOSE.read_text(encoding="utf-8"))
        self.assertTrue(services["customers"]["profiles"])
        self.assertFalse(services["delivery"]["profiles"])


class ProbeOptions(unittest.TestCase):
    def _file(self, body):
        fh = tempfile.NamedTemporaryFile("w", suffix=".txt", delete=False, encoding="utf-8")
        fh.write(body)
        fh.close()
        return fh.name

    def test_targets_file_ignores_comments_and_blanks(self):
        path = self._file("# c\n\n  a=http://a:1@health=/h,ready=none\n")
        self.assertEqual(clh.read_targets_file(path), ["a=http://a:1@health=/h,ready=none"])

    def test_base_override_keeps_paths(self):
        t = [clh.parse_target("d=http://d:8080@health=/delivery/health,ready=/delivery/ready")]
        clh.apply_base_overrides(t, ["d=http://127.0.0.1:1/"])
        self.assertEqual(t[0], {"name": "d", "base": "http://127.0.0.1:1",
                                "health": "/delivery/health", "ready": "/delivery/ready"})

    def test_base_override_for_unknown_name_is_usage_error(self):
        path = self._file("a=http://a:1@ready=none\n")
        with tempfile.TemporaryDirectory() as d:
            rc = clh.main(["--report", f"{d}/r.json", "--targets-file", path, "--base", "b=http://x:1"])
        self.assertEqual(rc, clh.EXIT_USAGE)

    def test_bad_base_override_is_usage_error(self):
        path = self._file("a=http://a:1@ready=none\n")
        with tempfile.TemporaryDirectory() as d:
            rc = clh.main(["--report", f"{d}/r.json", "--targets-file", path, "--base", "a=ftp://x"])
        self.assertEqual(rc, clh.EXIT_USAGE)

    def test_missing_targets_file_is_usage_error(self):
        self.assertEqual(clh.main(["--targets-file", "/nonexistent/targets.txt"]), clh.EXIT_USAGE)

    def test_empty_targets_file_is_usage_error(self):
        self.assertEqual(clh.main(["--targets-file", self._file("# only comments\n")]), clh.EXIT_USAGE)


_spec_ch = importlib.util.spec_from_file_location(
    "ch", pathlib.Path(__file__).with_name("check-health.py"))


def _load_check_health():
    mod = importlib.util.module_from_spec(_spec_ch)
    _spec_ch.loader.exec_module(mod)
    return mod


class RetiredEnvironmentRefused(unittest.TestCase):
    """138-L1: check-health.py must refuse a `status retired` environment before any connection."""

    def _run_main(self, ch, env):
        from unittest import mock
        import socket
        ch.ENVIRONMENT = env
        with mock.patch.object(ch.urllib.request, "urlopen") as urlopen, \
             mock.patch.object(socket, "socket", side_effect=AssertionError("socket opened")) as sock, \
             mock.patch.object(socket, "create_connection", side_effect=AssertionError("connection attempted")) as conn, \
             tempfile.TemporaryDirectory() as d, \
             mock.patch.object(ch.sys, "argv", ["check-health.py", f"{d}/r.json"]):
            with self.assertRaises(SystemExit) as cm:
                ch.main()
            self.assertFalse(urlopen.called, "urlopen called for a refused environment")
            self.assertFalse(sock.called or conn.called, "a socket was opened")
            self.assertFalse(pathlib.Path(f"{d}/r.json").exists(), "a report was written")
        return str(cm.exception)

    def test_render_oregon_legacy_is_refused_without_network(self):
        ch = _load_check_health()
        self.assertIn("retired", self._run_main(ch, "render-oregon-legacy"))

    def _with_targets(self, body):
        ch = _load_check_health()
        d = tempfile.mkdtemp()
        pathlib.Path(d, "x-env.targets").write_text(body, encoding="utf-8")
        ch.TARGETS_DIR = d
        return ch

    def test_unknown_status_fails_closed(self):
        ch = self._with_targets("environment x-env\nstatus paused\nalertmanager none\nservice wasla-a https://a.invalid\n")
        self.assertIn("active or retired", self._run_main(ch, "x-env"))

    def test_duplicate_or_malformed_status_fails_closed(self):
        for extra in ("status active\nstatus retired\n", "status\n", "status retired now\n"):
            ch = self._with_targets(f"environment x-env\n{extra}alertmanager none\nservice wasla-a https://a.invalid\n")
            self.assertIn("status", self._run_main(ch, "x-env"))

    def test_active_environment_still_loads(self):
        ch = self._with_targets("environment x-env\nstatus active\nalertmanager none\nservice wasla-a https://a.invalid\n")
        self.assertEqual(ch.load_targets("x-env"), [("a", "https://a.invalid")])


if __name__ == "__main__":
    unittest.main()
