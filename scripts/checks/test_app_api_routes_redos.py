"""CodeQL py/redos #1 — LITERAL in scripts/checks/lib/app_api_routes.py.

The old pattern backtracked exponentially on an unterminated string of `\\x`
pairs (0.17 s at n=20, x4 per +2). The new one is linear. Its matches are
checked against `reference_literals`, a regex-free scanner, on every file the
guard reads (the old pattern is not kept here: CodeQL flags it too).
"""
import glob
import importlib.util
import os
import sys
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, os.path.join(HERE, "lib"))
spec = importlib.util.spec_from_file_location("aar", os.path.join(HERE, "lib", "app_api_routes.py"))
aar = importlib.util.module_from_spec(spec)
spec.loader.exec_module(aar)



def reference_literals(src):
    """Regex-free scanner with the same semantics as `finditer`: a literal opens at
    a quote, a backslash escapes the next character, and an unterminated opening is
    skipped (the search resumes at the next character)."""
    out, i, n = [], 0, len(src)
    while i < n:
        q = src[i]
        if q in "\"'`":
            j = i + 1
            while j < n and src[j] != q:
                j += 2 if src[j] == "\\" else 1
            if j < n:
                out.append(((i, j + 1), src[i + 1 : j]))
                i = j + 1
                continue
        i += 1
    return out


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

    def test_same_matches_as_the_reference_scanner_on_scanned_apps(self):
        # LITERAL runs on apps/*/src (collect_calls).
        files = []
        for app in sorted(glob.glob(os.path.join(ROOT, "apps", "*", "src"))):
            files += aar.source_files(app)
        self.assertGreater(len(files), 50)
        for path in files:
            with open(path, encoding="utf-8") as fh:
                src = aar.strip_comments(fh.read())
            ref = reference_literals(src)
            new = [(m.span(), m.group(2)) for m in aar.LITERAL.finditer(src)]
            self.assertEqual(ref, new, path)

    def test_reference_scanner_edge_cases(self):
        for src in ['"a\\"', "'x' \"y\\\"z\" `w`", '"\\', "''", '"a\nb"', "'\\\\'"]:
            ref = reference_literals(src)
            new = [(m.span(), m.group(2)) for m in aar.LITERAL.finditer(src)]
            self.assertEqual(ref, new, repr(src))
        m = aar.LITERAL.match("x'q'", 1)
        self.assertEqual((m.group(1), m.group(2), m.start(), m.end()), ("'", "q", 1, 4))
        self.assertEqual(aar.LITERAL.sub("", "a + 'x\\'y' + `z` + b"), "a +  +  + b")

    def test_linear_on_a_repo_file_the_old_pattern_hangs_on(self):
        # Seen 2026-12-26: OLD.finditer did not finish on this file in 60 s.
        path = os.path.join(ROOT, "services/delivery/src/__tests__/schema-drift.test.ts")
        with open(path, encoding="utf-8") as fh:
            src = aar.strip_comments(fh.read())
        t = time.perf_counter()
        new = [(m.span(), m.group(2)) for m in aar.LITERAL.finditer(src)]
        self.assertLess(time.perf_counter() - t, 1.0)
        self.assertEqual(reference_literals(src), new)

if __name__ == "__main__":
    unittest.main()
