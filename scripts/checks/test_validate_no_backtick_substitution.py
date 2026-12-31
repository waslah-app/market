"""CLM-0837 — tests for validate-no-backtick-substitution.py.

Needs SHFMT=<path to shfmt>. Missing shfmt is a failure, not a skip: a skipped
guard would read as green.
"""
import importlib.util
import os
import subprocess
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
spec = importlib.util.spec_from_file_location("nb", os.path.join(HERE, "validate-no-backtick-substitution.py"))
nb = importlib.util.module_from_spec(spec)
spec.loader.exec_module(nb)
SHFMT = os.environ.get("SHFMT", "")


def repo(files):
    d = tempfile.mkdtemp()
    for rel, body in files.items():
        p = os.path.join(d, rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "w", encoding="utf-8") as fh:
            fh.write(body)
    subprocess.run(["git", "init", "-q", d], check=True)
    subprocess.run(["git", "-C", d, "add", "-A"], check=True)
    return d


def problems(files):
    items, probs = nb.units(repo(files))
    return probs + nb.scan(SHFMT, items)


class Shfmt(unittest.TestCase):
    def test_shfmt_is_provided(self):
        self.assertTrue(SHFMT and os.access(SHFMT, os.X_OK), "set SHFMT to the pinned shfmt binary")


class Detects(unittest.TestCase):
    def test_backtick_in_double_quotes(self):
        self.assertEqual(len(problems({"a.sh": 'echo "x `date` y"\n'})), 1)

    def test_the_clm_0836_line_itself(self):
        line = 't "G-S9.19 (`import type { AddressInfo }`) x" pass true\n'
        out = problems({"a.sh": line})
        self.assertEqual(len(out), 1)
        self.assertIn("import type", out[0])

    def test_backtick_in_unquoted_heredoc(self):
        self.assertEqual(len(problems({"a.sh": "cat <<E\nnow `date`\nE\n"})), 1)

    def test_bare_backtick(self):
        self.assertEqual(len(problems({"a.sh": "x=`date`\n"})), 1)

    def test_shebang_script_without_extension(self):
        self.assertEqual(len(problems({"bin/tool": "#!/usr/bin/env bash\necho `id`\n"})), 1)

    def test_workflow_run_step(self):
        wf = "on: push\njobs:\n  j:\n    runs-on: x\n    steps:\n      - run: echo \"`id`\"\n"
        self.assertEqual(len(problems({".github/workflows/w.yml": wf})), 1)

    def test_backtick_inside_gha_expression(self):
        wf = "on: push\njobs:\n  j:\n    runs-on: x\n    steps:\n      - run: echo ${{ format('`{0}`', 'a') }}\n"
        self.assertTrue(any("backtick inside" in p for p in problems({".github/workflows/w.yml": wf})))

    def test_unparseable_is_failure_not_skip(self):
        self.assertTrue(any("cannot parse" in p for p in problems({"a.sh": "if then fi (\n"})))


class Allows(unittest.TestCase):
    def test_safe_forms(self):
        body = (
            "echo \"a \\`b\\` c\"\n"          # escaped in double quotes
            "echo 'a `b` c'\n"                 # single quotes
            "# comment with `code`\n"
            "cat <<'E'\nquoted `heredoc`\nE\n"  # quoted heredoc delimiter
            "python3 -c 'print(\"`x`\")'\n"    # embedded Python in single quotes
            "echo \"$(date)\"\n"               # $(…) is the intended form
        )
        self.assertEqual(problems({"a.sh": body}), [])

    def test_gha_expression_is_not_a_parse_failure(self):
        wf = "on: push\njobs:\n  j:\n    runs-on: x\n    steps:\n      - run: echo \"${{ github.sha }}\"\n"
        self.assertEqual(problems({".github/workflows/w.yml": wf}), [])

    def test_non_shell_steps_ignored(self):
        wf = "on: push\njobs:\n  j:\n    runs-on: x\n    steps:\n      - shell: python\n        run: print('`x`')\n"
        self.assertEqual(problems({".github/workflows/w.yml": wf}), [])


class LiveTree(unittest.TestCase):
    def test_repository_is_clean(self):
        items, probs = nb.units(ROOT)
        # أرضيّةٌ تكشفُ ماسحًا لا يجدُ شيئًا، لا عددًا مستهدَفًا. كانت 250 على 343 وحدة؛ وحذفُ سيرِ النسخِ
        # والاستضافةِ القديمةِ بقرارَي المالك D-OWN-BKP-SCOPE وD-OWN-DEPLOY (CLM-0908 · CLM-0910) أنزلَ
        # العددَ إلى 245 ثمّ 244، فصارت 200: ما زالت تُسقِطُ ماسحًا معطوبًا يعودُ بصفرٍ أو بقليل.
        self.assertGreater(len(items), 200)
        self.assertEqual(probs + nb.scan(SHFMT, items), [])


if __name__ == "__main__":
    unittest.main()
