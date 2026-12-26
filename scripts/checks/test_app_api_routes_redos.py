"""CodeQL py/redos #1 — LITERAL in scripts/checks/lib/app_api_routes.py.

The old pattern backtracked exponentially on an unterminated string of `\\x`
pairs (0.17 s at n=20, x4 per +2). The new one is linear and matches the same
literals on every JS/TS file in the repo.
"""
import glob
import importlib.util
import os
import re
import sys
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, os.path.join(HERE, "lib"))
spec = importlib.util.spec_from_file_location("aar", os.path.join(HERE, "lib", "app_api_routes.py"))
aar = importlib.util.module_from_spec(spec)
spec.loader.exec_module(aar)

OLD = re.compile(r"([\"'`])((?:\\.|(?!\1).)*)\1", re.S)


class LiteralRedos(unittest.TestCase):
    def test_linear_on_the_pathological_input(self):
        s = '"' + "\\a" * 20000
        t = time.perf_counter()
        self.assertIsNone(aar.LITERAL.search(s))
        self.assertLess(time.perf_counter() - t, 0.5)

    def test_literals(self):
        cases = {
            '"/api/v1/x"': "/api/v1/x",
            "'a\\'b'": "a\\'b",
            "`/p/${id}`": "/p/${id}",
            '"a\\\\"': "a\\\\",
            '"say \\"hi\\""': 'say \\"hi\\"',
        }
        for src, body in cases.items():
            m = aar.LITERAL.match(src)
            self.assertIsNotNone(m, src)
            self.assertEqual(m.group(2), body, src)

    def test_same_matches_as_the_old_pattern_on_scanned_apps(self):
        # LITERAL runs on apps/*/src (collect_calls); the old pattern is safe enough there.
        files = []
        for app in sorted(glob.glob(os.path.join(ROOT, "apps", "*", "src"))):
            files += aar.source_files(app)
        self.assertGreater(len(files), 50)
        for path in files:
            with open(path, encoding="utf-8") as fh:
                src = aar.strip_comments(fh.read())
            old = [(m.span(), m.group(2)) for m in OLD.finditer(src)]
            new = [(m.span(), m.group(2)) for m in aar.LITERAL.finditer(src)]
            self.assertEqual(old, new, path)

    def test_linear_on_a_repo_file_the_old_pattern_hangs_on(self):
        # Seen 2026-12-26: OLD.finditer did not finish on this file in 60 s.
        path = os.path.join(ROOT, "services/delivery/src/__tests__/schema-drift.test.ts")
        with open(path, encoding="utf-8") as fh:
            src = aar.strip_comments(fh.read())
        t = time.perf_counter()
        sum(1 for _ in aar.LITERAL.finditer(src))
        self.assertLess(time.perf_counter() - t, 1.0)

if __name__ == "__main__":
    unittest.main()
