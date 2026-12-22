"""Test names in scripts/checks/test-governance.sh must print as written.

Why: the harness takes each case name as the first argument of `t "<name>" …`.
Inside double quotes bash runs a backtick span as a command, so a name such as
"(`import type { AddressInfo }`)" printed `import: command not found` on stderr
and lost that text from the report (verify job, run 51026311132, lines 2734 and
2757 on main a6ad4a46). The case itself still ran; only its name was mangled.

Scope: only the `t "…"` names in test-governance.sh. A general scan of every
shell script for backticks inside double quotes was tried and dropped: embedded
Python (`python3 -c '…'`) and heredoc blocks flip the quote state of a
line-based scanner, so it reported many false positives (72 hits in 5 files,
most of them inside embedded Python). A name check on one known harness
function is exact; the general scan is not.

No network, no Docker; one `bash` process prints every static name.
"""
import pathlib
import re
import subprocess
import unittest

HERE = pathlib.Path(__file__).resolve().parent
HARNESS = HERE / "test-governance.sh"
T_CALL = re.compile(r'^\s*t\s+"')


def names(text):
    """Yield (line_number, raw_name) for every `t "<name>"` call. Raw keeps escapes."""
    for n, line in enumerate(text.split("\n"), 1):
        m = T_CALL.match(line)
        if not m:
            continue
        i, raw, esc = m.end(), "", False
        while i < len(line):
            c = line[i]
            if esc:
                raw += "\\" + c
                esc = False
            elif c == "\\":
                esc = True
            elif c == '"':
                break
            else:
                raw += c
            i += 1
        else:
            yield n, None  # unterminated on its line
            continue
        yield n, raw


def problems(text):
    out = []
    for n, raw in names(text):
        if raw is None:
            out.append((n, "name not closed on its line"))
        elif re.search(r"(?<!\\)`", raw):
            out.append((n, "unescaped backtick runs as a command inside double quotes"))
        elif re.search(r"(?<!\\)\$\(", raw):
            out.append((n, "unescaped $( runs as a command inside double quotes"))
    return out


def expected_literal(raw):
    # What bash prints for a static double-quoted string: \` \" \\ \$ lose the backslash.
    return re.sub(r'\\([`"\\$])', r"\1", raw)


class LiveHarness(unittest.TestCase):
    def setUp(self):
        self.text = HARNESS.read_text(encoding="utf-8")

    def test_names_are_found(self):
        self.assertGreater(len(list(names(self.text))), 300)

    def test_no_name_runs_a_command(self):
        self.assertEqual(problems(self.text), [])

    def test_bash_prints_every_static_name_unchanged(self):
        # Names without `$` are static: bash must print exactly the literal text.
        # Never hand bash a name that would run a command: that is the defect itself.
        bad = problems(self.text)
        self.assertEqual(bad, [], "refusing to evaluate names that run commands")
        static = [(n, raw) for n, raw in names(self.text) if raw is not None and "$" not in raw]
        self.assertGreater(len(static), 300)
        script = "".join('printf "%%s\\0" "%s"\n' % raw for _, raw in static)
        r = subprocess.run(["bash", "-c", script], capture_output=True)
        self.assertEqual(r.returncode, 0)
        self.assertEqual(r.stderr, b"", r.stderr.decode(errors="replace"))
        printed = r.stdout.decode("utf-8").split("\0")[:-1]
        self.assertEqual(len(printed), len(static))
        for (n, raw), got in zip(static, printed):
            self.assertEqual(got, expected_literal(raw), "line %d" % n)

    def test_the_two_fixed_names_keep_their_code_spans(self):
        printed = {expected_literal(raw) for _, raw in names(self.text) if raw}
        self.assertTrue(any("(`import type { AddressInfo }`)" in p for p in printed))
        self.assertTrue(any("`// import type`" in p for p in printed))


class Mutation(unittest.TestCase):
    # The exact line that was on main before the fix.
    BROKEN = 't "الاستيرادُ النوعيُّ (`import type { AddressInfo }`) لا يُحصى فيمرّ (G-S9.19 · CLM-0681)" pass _sac "$X"\n'

    def test_original_line_is_rejected(self):
        self.assertEqual(len(problems(self.BROKEN)), 1)

    def test_the_same_shape_really_runs_a_command_in_bash(self):
        # Same shape as BROKEN, but with a command name that cannot exist, so the
        # test never executes a real program. (BROKEN itself runs `import`; on a
        # host with ImageMagick that is a real binary, which is why it is not run.)
        raw = next(names('t "x (`wasla_no_such_cmd_0836 type { A }`) y" pass true\n'))[1]
        self.assertEqual(len(problems('t "%s" pass true\n' % raw)), 1)
        r = subprocess.run(["bash", "-c", 'printf "%%s" "%s"' % raw], capture_output=True)
        self.assertIn(b"wasla_no_such_cmd_0836", r.stderr)
        self.assertNotIn("type { A }", r.stdout.decode("utf-8"))

    def test_reverting_the_fix_in_a_copy_fails(self):
        text = HARNESS.read_text(encoding="utf-8").replace(
            "(\\`import type { AddressInfo }\\`)", "(`import type { AddressInfo }`)", 1)
        self.assertEqual(len(problems(text)), 1)

    def test_command_substitution_is_rejected(self):
        self.assertEqual(len(problems('t "x $(id) y" pass true\n')), 1)

    def test_escaped_forms_pass(self):
        self.assertEqual(problems('t "a \\`b\\` \\$(c) d" pass true\n'), [])

    def test_variable_names_pass(self):
        self.assertEqual(problems('  t "case $tag passes" pass true\n'), [])


if __name__ == "__main__":
    unittest.main()
