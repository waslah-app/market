#!/usr/bin/env python3
"""download-hash-check.py — no file is downloaded in a workflow without verifying it (F007-G).

Rule (every `run:` block in .github/**/*.yml / *.yaml):
  A download is
    - curl with -o FILE / --output FILE / -O (also combined, e.g. -fsSLo FILE),
    - wget (any form),
    - Invoke-WebRequest / iwr with -OutFile FILE,
    - curl or wget piped into a shell, gpg, tar, python or node (used without ever being a file).
  It passes only if a LATER line of the same `run:` block verifies the same file (its basename
  appears on that line) with one of: sha256sum -c, shasum -a 256 -c, Get-FileHash, gpg --verify,
  cosign verify-blob, minisign -V. A piped download can never be verified, so it always fails.

Exceptions:
  - `-o /dev/null` (status-code probes) is not a download.
  - A line ending in `# download-hash-exempt: <reason>` (reason >= 10 characters) is accepted and
    printed. Without a reason it is a failure.

Usage:
  python3 <path>/download-hash-check.py [ROOT]      # default ROOT = git top level of this file
  python3 <path>/download-hash-check.py --self-test
  (market: scripts/checks/, move-pro: scripts/)
Exit: 0 = clean, 1 = unverified download, 2 = usage error.
Identical file in wasla-market and wasla-move-pro (F007-G, skyosv10-art round 9).
"""
import os
import re
import sys
import tempfile

VERIFY = re.compile(
    r"sha256sum\s+(-\S*\s+)*-c|sha256sum\s+--check|shasum\s+-a\s*256\s+(-\S*\s+)*-c|Get-FileHash|gpg\s+(--\S+\s+)*--verify|cosign\s+verify-blob|minisign\s+-V",
    re.I,
)
EXEMPT = re.compile(r"#\s*download-hash-exempt:\s*(.*)$")
PIPE_USE = re.compile(r"\b(curl|wget)\b[^|#]*\|\s*(sudo\s+(-\S+\s+)*)?(ba|z|da)?sh\b|\b(curl|wget)\b[^|#]*\|\s*(sudo\s+(-\S+\s+)*)?(gpg|tar|python3?|node|bun)\b")
RUN_KEY = re.compile(r"^(\s*)(-\s+)?run:\s*(.*)$")


def run_blocks(text):
    """Yield (first_line_number, [lines]) for every run: block (block or plain scalar)."""
    lines = text.split("\n")
    i = 0
    while i < len(lines):
        m = RUN_KEY.match(lines[i])
        if not m:
            i += 1
            continue
        key_indent = len(m.group(1)) + (len(m.group(2)) if m.group(2) else 0)
        rest = m.group(3).strip()
        start = i + 1
        if rest[:1] in ("|", ">"):
            body = []
            j = i + 1
            while j < len(lines):
                ln = lines[j]
                if ln.strip() == "" or (len(ln) - len(ln.lstrip(" "))) > key_indent:
                    body.append(ln)
                    j += 1
                else:
                    break
            yield start + 1, body
            i = j
        else:
            yield start, [rest]
            i += 1


def logical_lines(body, first):
    """Join backslash / backtick continuations; keep the first physical line number."""
    out, buf, at = [], "", None
    for k, ln in enumerate(body):
        s = ln.rstrip()
        if at is None:
            at = first + k
        if s.endswith("\\") or s.endswith("`"):
            buf += s[:-1] + " "
            continue
        out.append((at, buf + s))
        buf, at = "", None
    if buf:
        out.append((at, buf))
    return out


def output_file(line):
    """Return the output file of a download on this line, '' if not a download, None for -o /dev/null."""
    code = EXEMPT.sub("", line)
    code = re.sub(r"(^|\s)#.*$", "", code)
    m = re.search(r"\bcurl\b(.*)", code)
    if m:
        args = m.group(1)
        o = re.search(r"(?:\s-[A-Za-z]*o\s*|\s--output[=\s]+)(\"[^\"]+\"|'[^']+'|\S+)", args)
        if o:
            f = o.group(1).strip("\"'")
            return None if f == "/dev/null" else f
        if re.search(r"\s-[A-Za-z]*O\b|\s--remote-name\b", args):
            u = re.findall(r"https?://\S+", args)
            return u[-1].rstrip("\"'").split("/")[-1] if u else "?"
    m = re.search(r"\bwget\b(.*)", code)
    if m:
        args = m.group(1)
        o = re.search(r"(?:\s-O\s*|\s--output-document[=\s]+)(\"[^\"]+\"|'[^']+'|\S+)", args)
        if o:
            f = o.group(1).strip("\"'")
            return None if f == "/dev/null" else f
        u = re.findall(r"https?://\S+", args)
        return u[-1].rstrip("\"'").split("/")[-1] if u else "?"
    m = re.search(r"\b(Invoke-WebRequest|iwr)\b(.*)", code, re.I)
    if m:
        o = re.search(r"-OutFile\s+(\"[^\"]+\"|'[^']+'|\S+)", m.group(2), re.I)
        if o:
            f = o.group(1).strip("\"'")
            return None if f in ("/dev/null", "$null", "NUL") else f
    return ""


def base(f):
    f = re.sub(r"\$\{?\w+\}?", "", f)  # drop variables: "$RUNNER_TEMP/shfmt" -> "/shfmt"
    return f.replace("\\", "/").rstrip("/").split("/")[-1]


def check_text(name, text):
    bad, exempt, ok = [], [], 0
    for first, body in run_blocks(text):
        ll = logical_lines(body, first)
        for idx, (no, line) in enumerate(ll):
            ex = EXEMPT.search(line)
            is_pipe = bool(PIPE_USE.search(re.sub(r"(^|\s)#.*$", "", line)))
            out = output_file(line)
            if not is_pipe and not out:
                continue
            if ex:
                reason = ex.group(1).strip()
                if len(reason) >= 10:
                    exempt.append(f"{name}:{no}: exempt — {reason}")
                    continue
                bad.append(f"{name}:{no}: download-hash-exempt without a reason (>= 10 chars)")
                continue
            if is_pipe:
                bad.append(f"{name}:{no}: download piped into an interpreter/extractor — never verifiable: {line.strip()[:120]}")
                continue
            b = base(out)
            later = [l for _, l in ll[idx + 1:]]
            if b and any(VERIFY.search(l) and b in l for l in later):
                ok += 1
            else:
                bad.append(f"{name}:{no}: '{out}' is downloaded but never verified later in the same run block (sha256sum -c / Get-FileHash / gpg --verify)")
    return bad, exempt, ok


def check_tree(root):
    bad, exempt, ok, files = [], [], 0, 0
    gh = os.path.join(root, ".github")
    for d, _, fs in os.walk(gh):
        for f in sorted(fs):
            if f.endswith((".yml", ".yaml")):
                p = os.path.join(d, f)
                files += 1
                b, e, o = check_text(os.path.relpath(p, root), open(p, encoding="utf-8").read())
                bad += b
                exempt += e
                ok += o
    return bad, exempt, ok, files


def self_test():
    W = "jobs:\n  a:\n    runs-on: ubuntu-24.04\n    steps:\n"
    cases = [
        ("curl -o without a hash", 1, W + "      - run: |\n          curl -fsSL -o age.tgz https://x/age.tgz\n          tar -xzf age.tgz\n"),
        ("curl -o then sha256sum -c of the same file", 0, W + "      - run: |\n          curl -fsSL -o age.tgz https://x/age.tgz\n          echo \"abc  age.tgz\" | sha256sum -c\n"),
        ("hash checked BEFORE the download", 1, W + "      - run: |\n          echo \"abc  age.tgz\" | sha256sum -c\n          curl -fsSL -o age.tgz https://x/age.tgz\n"),
        ("hash of another file", 1, W + "      - run: |\n          curl -fsSL -o age.tgz https://x/age.tgz\n          echo \"abc  rclone.zip\" | sha256sum -c\n"),
        ("hash in a different step", 1, W + "      - run: curl -fsSL -o age.tgz https://x/age.tgz\n      - run: echo \"abc  age.tgz\" | sha256sum -c\n"),
        ("combined flags -fsSLo", 1, W + "      - run: curl -fsSLo tool https://x/tool\n"),
        ("--output= form", 1, W + "      - run: curl --output=tool https://x/tool\n"),
        ("curl -O (remote name)", 1, W + "      - run: curl -fsSLO https://x/tool.tgz\n"),
        ("curl -O then sha256sum -c", 0, W + "      - run: |\n          curl -fsSLO https://x/tool.tgz\n          sha256sum -c tool.tgz.sha256\n"),
        ("continuation line, verified", 0, W + "      - run: |\n          sudo curl -fsSL -o /usr/share/k/key.asc \\\n            https://x/key.asc\n          gpg --verify key.asc.sig /usr/share/k/key.asc\n"),
        ("continuation line, unverified (old move-pro ci.yml:1356)", 1, W + "      - run: |\n          sudo curl -fsSL -o /usr/share/postgresql-common/pgdg/apt.postgresql.org.asc \\\n            https://www.postgresql.org/media/keys/ACCC4CF8.asc\n"),
        ("variable path verified (market shfmt)", 0, W + "      - run: |\n          curl -fsSL -o \"$RUNNER_TEMP/shfmt\" \"https://x/shfmt\"\n          echo \"${SHFMT_SHA256}  $RUNNER_TEMP/shfmt\" | sha256sum -c -\n"),
        ("wget without a hash", 1, W + "      - run: wget https://x/tool.tgz\n"),
        ("wget -O then sha256sum -c", 0, W + "      - run: |\n          wget -q -O tool.tgz https://x/tool.tgz\n          echo \"abc  tool.tgz\" | sha256sum -c\n"),
        ("Invoke-WebRequest without a hash", 1, W + "      - shell: pwsh\n        run: |\n          Invoke-WebRequest https://x/age.zip -OutFile age.zip\n"),
        ("Invoke-WebRequest then Get-FileHash", 0, W + "      - shell: pwsh\n        run: |\n          Invoke-WebRequest https://x/age.zip -OutFile age.zip\n          if ((Get-FileHash age.zip).Hash -ne \"AB\") { throw \"x\" }\n"),
        ("curl | sudo gpg --dearmor (old market PGDG)", 1, W + "      - run: |\n          curl -fsSL https://x/ACCC4CF8.asc | sudo gpg --dearmor -o /etc/apt/trusted.gpg.d/p.gpg\n"),
        ("curl | bash", 1, W + "      - run: curl -fsSL https://x/install.sh | bash\n"),
        ("curl | sudo -E sh", 1, W + "      - run: curl -fsSL https://x/install.sh | sudo -E sh\n"),
        ("-o /dev/null status probe", 0, W + "      - run: curl -s -o /dev/null -w '%{http_code}' https://x/health\n"),
        ("API call to stdout (no file)", 0, W + "      - run: curl -fsS https://api.github.com/x | jq .\n"),
        ("exempt with a reason", 0, W + "      - run: curl -fsSL -o page.html https://x/ # download-hash-exempt: HTML page parsed as data, never executed\n"),
        ("exempt without a reason", 1, W + "      - run: curl -fsSL -o tool https://x/tool # download-hash-exempt:\n"),
        ("commented-out download", 0, W + "      - run: |\n          # curl -fsSL -o tool https://x/tool\n          echo hi\n"),
        ("-o only on a continuation line", 1, W + "      - run: |\n          curl -fsSL \\\n            -o tool https://x/tool\n          chmod +x tool\n"),
        ("plain scalar run with a later block verifying", 1, W + "      - run: curl -fsSL -o t.tgz https://x/t.tgz\n      - run: |\n          echo \"a  t.tgz\" | sha256sum -c\n"),
    ]
    fails = 0
    for name, want, text in cases:
        bad, _, _ = check_text("fixture.yml", text)
        got = 1 if bad else 0
        print(("PASS  " if got == want else "FAIL  ") + name + ("" if got == want else f" (got {got}, want {want}: {bad})"))
        fails += got != want
    # a tree with one bad file fails as a whole
    with tempfile.TemporaryDirectory() as t:
        os.makedirs(os.path.join(t, ".github", "workflows"))
        open(os.path.join(t, ".github", "workflows", "bad.yml"), "w").write(cases[0][2])
        b, _, _, n = check_tree(t)
        ok = bool(b) and n == 1
        print(("PASS  " if ok else "FAIL  ") + "tree check finds the bad workflow")
        fails += not ok
        rc = main(["x", t])
        print(("PASS  " if rc == 1 else "FAIL  ") + f"CLI exits 1 on a bad tree (got {rc})")
        fails += rc != 1
        os.remove(os.path.join(t, ".github", "workflows", "bad.yml"))
        open(os.path.join(t, ".github", "workflows", "good.yml"), "w").write(cases[1][2])
        rc = main(["x", t])
        print(("PASS  " if rc == 0 else "FAIL  ") + f"CLI exits 0 on a clean tree (got {rc})")
        fails += rc != 0
    print(f"download-hash-check self-test: {len(cases) + 3 - fails} PASS / {fails} FAIL")
    return 1 if fails else 0


def repo_root():
    """The git top level of this file (same file at different paths in market and move-pro)."""
    import subprocess
    here = os.path.dirname(os.path.abspath(__file__))
    try:
        return subprocess.check_output(["git", "-C", here, "rev-parse", "--show-toplevel"], text=True).strip()
    except (OSError, subprocess.CalledProcessError):
        return os.getcwd()


def main(argv):
    if argv[1:2] == ["--self-test"]:
        return self_test()
    root = argv[1] if len(argv) > 1 else repo_root()
    if not os.path.isdir(os.path.join(root, ".github")):
        print(f"download-hash-check: no .github under {root}", file=sys.stderr)
        return 2
    bad, exempt, ok, files = check_tree(root)
    for e in exempt:
        print("  exempt  " + e)
    for b in bad:
        print("  ✗ " + b)
    print(f"download-hash-check: {files} files · {ok} verified downloads · {len(exempt)} exempt · {len(bad)} unverified")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
