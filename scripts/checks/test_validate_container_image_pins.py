"""Tests for validate-container-image-pins.py (no network, no Docker).

Each negative case is a real shape that existed on main before this change
(e.g. `docker pull -q postgres:17`, a continued `docker run … \\` line), so
the guard is measured against what it must catch, not against invented text.
"""
import importlib.util
import pathlib
import subprocess
import sys
import tempfile
import unittest

HERE = pathlib.Path(__file__).resolve().parent
SPEC = importlib.util.spec_from_file_location("pins", HERE / "validate-container-image-pins.py")
pins = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(pins)

D = "97fb53376be3e4fb1a8a61421daa69dcc3bf2fa39bda3259f5245f9a455af1a9"
E = "a" * 64
PINNED = "postgres:17@sha256:" + D


def scan(text):
    return pins.scan_text("x.yml", text)[0]


class Mutable(unittest.TestCase):
    def test_pull_by_tag_fails(self):
        self.assertEqual(len(scan("          docker pull -q postgres:17 >/dev/null\n")), 1)

    def test_run_by_tag_fails(self):
        self.assertEqual(len(scan('docker run -d --name s2-pg -p 127.0.0.1:55432:5432 postgres:17 >/dev/null\n')), 1)

    def test_bare_name_is_latest_and_fails(self):
        self.assertEqual(len(scan("docker run --rm postgres\n")), 1)

    def test_library_prefix_fails(self):
        self.assertEqual(len(scan("docker pull docker.io/library/postgres:17\n")), 1)

    def test_continued_line_fails(self):
        text = "docker run -d --name s2-pg-l1 -e POSTGRES_DB=x \\\n  -p 127.0.0.1:5432:5432 postgres:17 >/dev/null\n"
        self.assertEqual(len(scan(text)), 1)

    def test_quoted_fails(self):
        self.assertEqual(len(scan('docker run -d "postgres:17"\n')), 1)

    def test_container_subcommand_fails(self):
        self.assertEqual(len(scan("docker container create postgres:17-alpine\n")), 1)


class Allowed(unittest.TestCase):
    def test_pinned_passes(self):
        self.assertEqual(scan("docker pull -q %s >/dev/null\n" % PINNED), [])

    def test_continued_pinned_passes(self):
        self.assertEqual(scan("docker run -d \\\n  -p 1:2 %s >/dev/null\n" % PINNED), [])

    def test_comment_is_ignored(self):
        self.assertEqual(scan("# start a scratch postgres:17 with `docker run`\n"), [])

    def test_step_name_without_docker_is_ignored(self):
        self.assertEqual(scan("      - name: Throwaway postgres:17 with max_connections=40\n"), [])

    def test_env_var_names_are_not_images(self):
        self.assertEqual(scan("docker run -e POSTGRES_PASSWORD=x -e POSTGRES_DB=postgres_db %s\n" % PINNED), [])

    def test_local_image_tag_is_out_of_scope(self):
        self.assertEqual(scan('docker run --rm "$TAG"\n'), [])


class Drift(unittest.TestCase):
    def _repo(self, files):
        tmp = tempfile.TemporaryDirectory()
        root = pathlib.Path(tmp.name)
        for rel, body in files.items():
            p = root / rel
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text(body)
        return tmp, root

    def test_two_digests_for_one_tag_fail(self):
        tmp, root = self._repo({
            ".github/workflows/a.yml": "run: docker pull postgres:17@sha256:%s\n" % D,
            "scripts/b.sh": "docker run postgres:17@sha256:%s\n" % E,
        })
        with tmp:
            problems, _ = pins.check(root)
        self.assertEqual(len(problems), 1)
        self.assertIn("2 different digests", problems[0])

    def test_compose_digest_counts(self):
        tmp, root = self._repo({
            ".github/workflows/a.yml": "run: docker pull postgres:17@sha256:%s\n" % D,
            "infra/compose/compose.yaml": "    image: postgres:17@sha256:%s\n" % E,
        })
        with tmp:
            problems, _ = pins.check(root)
        self.assertEqual(len(problems), 1)

    def test_different_tags_may_differ(self):
        tmp, root = self._repo({
            ".github/workflows/a.yml": "run: docker pull postgres:17@sha256:%s\n" % D,
            "infra/compose/compose.yaml": "    image: postgres:17.12-alpine@sha256:%s\n" % E,
        })
        with tmp:
            problems, _ = pins.check(root)
        self.assertEqual(problems, [])


class LiveTree(unittest.TestCase):
    def test_repository_passes(self):
        root = HERE.parent.parent
        r = subprocess.run([sys.executable, str(HERE / "validate-container-image-pins.py"), str(root)],
                           capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertIn("PASS", r.stdout)


if __name__ == "__main__":
    unittest.main()
