#!/usr/bin/env python3
"""Reject mutable PostgreSQL image references in `docker run|pull|create` commands.

Why: on 2026-12-16 the scheduled backup (run 49899259476) dumped, encrypted and
decrypted successfully, then `docker pull postgres:17` failed with
`unauthorized`, so the restore verification never ran. A tag is mutable: the
image that verifies a backup could change under the same name. Service
containers (`image:` keys) are already digest-pinned and guarded by
tools/doc-gate/action-pins.mjs; this guard covers the shell commands that
action-pins does not read.

Rules (read-only, no network, no Docker):
  1. In every logical shell line (backslash continuations joined, `#` comments
     dropped) that runs `docker run|pull|create`, a token naming the postgres
     image must carry `@sha256:<64 hex>`. A bare `postgres` (implicit `latest`)
     and `postgres:<tag>` both fail.
  2. Every `postgres:<tag>@sha256:<digest>` in the scanned files and in
     infra/compose/compose.yaml must use one digest per tag (no silent drift).

Scope: .github/workflows/*.yml|*.yaml and scripts/**/*.sh. Not covered: an image
passed through a shell variable (`docker run "$IMAGE"`), and images in other
languages' sources. Those limits are stated here, not hidden.

Usage: validate-container-image-pins.py [ROOT]   (exit 0 = pass, 1 = violations)
"""
from __future__ import annotations

import pathlib
import re
import sys

IMAGE_TOKEN = re.compile(
    r"^(?:(?:docker\.io/)?(?:library/)?)postgres(?::(?P<tag>[A-Za-z0-9_.-]+))?(?:@sha256:(?P<digest>[0-9a-f]{64}))?$"
)
PINNED_ANY = re.compile(r"\bpostgres:(?P<tag>[A-Za-z0-9_.-]+)@sha256:(?P<digest>[0-9a-f]{64})")
DOCKER_CMD = re.compile(r"\bdocker\s+(?:container\s+)?(?:run|pull|create)\b")


def _strip_comment(line: str) -> str:
    # A `#` starts a comment at line start or after whitespace (shell and YAML).
    m = re.search(r"(?:^|\s)#", line)
    return line[: m.start()] if m else line


def logical_lines(text: str):
    """Yield (first_line_number, joined_text) with backslash continuations joined."""
    buf, start = [], None
    for n, raw in enumerate(text.split("\n"), 1):
        line = _strip_comment(raw).rstrip()
        if start is None:
            start = n
        if line.endswith("\\"):
            buf.append(line[:-1])
            continue
        buf.append(line)
        yield start, " ".join(buf)
        buf, start = [], None
    if buf:
        yield start, " ".join(buf)


def _tokens(cmd: str):
    for tok in cmd.split():
        yield tok.strip("\"'();|&>")


def scan_text(path: str, text: str):
    problems, pins = [], []
    for n, line in logical_lines(text):
        for m in PINNED_ANY.finditer(line):
            pins.append((path, n, m.group("tag"), m.group("digest")))
        if not DOCKER_CMD.search(line):
            continue
        for tok in _tokens(line):
            m = IMAGE_TOKEN.match(tok)
            if m and not m.group("digest"):
                problems.append(
                    "%s:%d: mutable image `%s` in a docker command — pin it as postgres:<tag>@sha256:<digest>"
                    % (path, n, tok)
                )
    return problems, pins


def files(root: pathlib.Path):
    wf = root / ".github" / "workflows"
    out = sorted(list(wf.glob("*.yml")) + list(wf.glob("*.yaml")))
    out += sorted((root / "scripts").rglob("*.sh"))
    return out


def check(root: pathlib.Path):
    problems, pins = [], []
    for f in files(root):
        p, k = scan_text(str(f.relative_to(root)), f.read_text(encoding="utf-8"))
        problems += p
        pins += k
    compose = root / "infra" / "compose" / "compose.yaml"
    if compose.exists():
        for n, line in logical_lines(compose.read_text(encoding="utf-8")):
            for m in PINNED_ANY.finditer(line):
                pins.append(("infra/compose/compose.yaml", n, m.group("tag"), m.group("digest")))
    by_tag: dict[str, set[str]] = {}
    for _, _, tag, digest in pins:
        by_tag.setdefault(tag, set()).add(digest)
    for tag, digests in sorted(by_tag.items()):
        if len(digests) > 1:
            where = sorted("%s:%d" % (p, n) for p, n, t, _ in pins if t == tag)
            problems.append(
                "postgres:%s is pinned to %d different digests (%s) — one tag, one digest"
                % (tag, len(digests), ", ".join(where))
            )
    return problems, pins


def main(argv):
    root = pathlib.Path(argv[1] if len(argv) > 1 else ".").resolve()
    problems, pins = check(root)
    for p in problems:
        print("FAIL " + p)
    if problems:
        print("container-image-pins: %d violation(s)" % len(problems))
        return 1
    tags = sorted({t for _, _, t, _ in pins})
    print("container-image-pins: PASS · %d pinned postgres reference(s) · tags %s" % (len(pins), ", ".join(tags) or "-"))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
