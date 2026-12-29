#!/usr/bin/env python3
"""download-hash-check.py — no file is downloaded in a workflow without verifying it (F007-G, DHC-01).

Rule (every `run:` block in .github/**/*.yml / *.yaml; backslash/backtick continuations joined):
  A download is
    - curl with -o FILE / --output FILE / -O (also combined, e.g. -fsSLo FILE),
    - curl or wget without -o but with `> FILE`, `>> FILE`, `&> FILE`, `| tee [-a] FILE`, `| sudo tee FILE`,
    - wget (any form),
    - Invoke-WebRequest / iwr with -OutFile FILE.
  Always a failure (never verifiable):
    - curl or wget piped into an interpreter or extractor: sh, bash, zsh, dash, ksh, perl, ruby, php,
      python, node, bun, deno, pwsh, gpg, tar, eval, "$SHELL", `source` or `.` (dot), ash, hsh; also through an
      absolute path (`| /bin/bash`), `env [-i] [VAR=x] <x>`, `sudo [-u USER]`, `busybox <sh>` (DHC-03), or `xargs … sh|bash` (DHC-02);
    - curl or wget inside `<( )`, `$( )` or backticks (process or command substitution, DHC-02).
  A download passes only if a LATER line of the same `run:` block
    - names the same file as a whole word (not a substring), and
    - runs one of: sha256sum -c, shasum -a 256 -c, Get-FileHash, gpg --verify, cosign verify-blob, minisign -V, and
    - cannot be neutralised (DHC-02/03): no `||` and no `&&` of any kind (`… -c && exit 0` skips the
      failure, `[ "$X" ] && sha256sum -c …` can skip the check), no trailing `; true`, not sent to the
      background with a trailing `&`, not negated
      (`if ! …`, `! …`), and errexit is not off at that point (`set +e` / `set +o errexit` earlier in the
      block and not turned back on with `set -e` / `set -o errexit`).
    Note: `if ! sha256sum -c …; then exit 1; fi` is a correct shell check but is rejected on purpose;
    write the verification as a plain line (the default bash shell runs with -e).
  A download also fails if the file is USED before the verification line (DHC-02): run by path
  (`./tool`, `$RUNNER_TEMP/tool`), `[busybox] bash|sh|ash|source|. FILE`, `chmod +x`, `tar`, `unzip`, `Expand-Archive`,
  `install`, on the download line itself after `&&`
  or `;`, on a line in between, or on the verification line before the verification.
  A download also fails if the same block writes a checksum FROM that file
  (`sha256sum FILE > X`, `sha256sum FILE | tee X`, `Get-FileHash FILE | Out-File X`): a self-generated checksum.

Exceptions:
  - `-o /dev/null`, `> /dev/null`, `| tee /dev/null` (status-code probes) are not downloads.
  - A logical line ending in `# download-hash-exempt: <reason>` (reason >= 10 characters) is accepted and
    printed. Without a reason it is a failure.

Limits (not covered; documented, some kept as self-test cases so a change is visible):
  - `gh release download`, `actions/download-artifact`, and downloads written in python, node or any
    other language (urlretrieve, fetch, requests) are not detected.
  - Only `run:` blocks under `.github/` are read. Scripts under `scripts/` that workflows call are not scanned.
  - `gpg --verify` is accepted as verification, but this check does not prove the signing key is pinned.
  - Where the expected digest comes from is not checked: a digest copied from the same server as the file
    passes this check. Its provenance is a review question.
  - A text scan by indentation, not a full YAML parse, and not a shell parser. Known bypasses (round 9c):
    the command name in a variable (`C=curl; $C -o f`), `curl -K config`, a verification inside a
    function that is never called, and a copy to another path that is then run (`cp f /usr/local/bin/`).
    Round 9d (DHC-03) is the last patch round for this file: a bypass found after it is added here as a
    documented limit (with a fixed self-test case), not chased with a new rule.

Usage:
  python3 <path>/download-hash-check.py [ROOT]      # default ROOT = git top level of this file
  python3 <path>/download-hash-check.py --self-test
  (market: scripts/checks/, move-pro: scripts/)
Exit: 0 = clean, 1 = unverified download, 2 = usage error.
Byte-identical file in wasla-market and wasla-move-pro (F007-G / DHC-01, skyosv10-art rounds 9, 9b, 9c and 9d).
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
# a pipe into an interpreter/extractor, optionally through sudo, env, an absolute path or xargs (DHC-02)
_PREFIX = r"(sudo\s+((-[ugCDhprtTU]\s+[^\s|-]\S*|-\S+)\s+)*)?(((/[\w.-]+)*/)?env\s+(-\S+\s+)*(\w+=\S*\s+)*)?"
_INTERP = r"((/[\w.-]+)*/)?(busybox\s+(-\S+\s+)*)?((ba|z|da|k|a|h)?sh|perl|ruby|php|python3?|node|bun|deno|pwsh|gpg|tar|source|eval)\b|\.(\s|$)|\x22?\$\{?SHELL\b"
PIPE_USE = re.compile(r"\b(curl|wget)\b[^|#]*\|(?!\|)\s*" + _PREFIX + r"(" + _INTERP + r"|xargs\b[^|]*?\b(ba|z|da)?sh\b)")
SUBST_USE = re.compile(r"([<$]\(|`)\s*(sudo\s+(-\S+\s+)*)?(curl|wget)\b")
# (b) a verification that cannot fail: any || or && (DHC-03), a trailing ; true, or negated (DHC-02)
NEUTERED = re.compile(r"\|\||&&|;\s*true\s*$|(?<!&)&\s*$")
NEGATED = re.compile(r"(^\s*|[;&|(]\s*|\bif\s+|\bthen\s+)!\s")
ERREXIT_OFF = re.compile(r"\bset\s+(\+[a-z]*e[a-z]*\b|\+o\s+errexit\b)")
ERREXIT_ON = re.compile(r"\bset\s+(-[a-z]*e[a-z]*\b|-o\s+errexit\b)")
# a use of the file: run by path, chmod +x, tar, install (DHC-02)
USE = r"(^\s*|[;&|(]\s*|\bsudo\s+|\bthen\s+)(\S*/)NAME(\s|$|;|&|\))|\bchmod\b[^;&|]*\+x\b[^;&|]*?WORD|\btar\b[^;&|]*?WORD|\binstall\b[^;&|]*?WORD|\b(unzip|Expand-Archive)\b[^;&|]*?WORD|(^\s*|[;&|(]\s*|\bsudo\s+)(busybox\s+)?((ba|z|da|k|a|h)?sh|source|\.)\s+(-\S+\s+)*\S*?WORD"
# (d) a checksum written from the downloaded file (sha256sum FILE > X, shasum … FILE | tee X, Get-FileHash … | Out-File)
SELF_SUM = re.compile(r"(sha\d*sum|shasum)\b(?![^|>]*\s(-c|--check)\b)[^|>]*(>|\|\s*(sudo\s+)?tee\b)|Get-FileHash\b[^|]*\|\s*(Out-File|Set-Content|Add-Content)", re.I)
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


def redirect_target(args):
    """(a) `curl URL > FILE`, `>> FILE`, `&> FILE`, `| tee [-a] FILE`, `| sudo tee FILE`.
    Returns the file, None if there is no such target, '' for /dev/null."""
    t = re.search(r"\|\s*(sudo\s+(-\S+\s+)*)?tee\s+(-\S+\s+)*(\"[^\"]+\"|'[^']+'|[^\s|;&)]+)", args)
    if t:
        f = t.group(4).strip("\"'")
        return "" if f == "/dev/null" else f
    r = re.search(r"(?<![0-9>&])(?:&>|>>?)\s*(\"[^\"]+\"|'[^']+'|[^\s|;&)]+)", args)
    if r:
        f = r.group(1).strip("\"'")
        return "" if f == "/dev/null" else f
    return None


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
        r = redirect_target(args)
        if r is not None:
            return r
    m = re.search(r"\bwget\b(.*)", code)
    if m:
        args = m.group(1)
        o = re.search(r"(?:\s-[A-Za-z]*O\s*|\s--output-document[=\s]+)(\"[^\"]+\"|'[^']+'|\S+)", args)
        if o:
            f = o.group(1).strip("\"'")
            if f == "-":  # wget -O- : stdout; a file only through > or tee
                r = redirect_target(args)
                return r if r else ""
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


def errexit_off(ll, k):
    """True if `set +e` / `set +o errexit` is in effect before logical line k of the block (DHC-02)."""
    off = False
    for _, l in ll[:k]:
        c = re.sub(r"(^|\s)#.*$", "", l)
        for m in re.finditer(r"\bset\s+[-+]\S*(\s+errexit)?", c):
            if ERREXIT_OFF.match(m.group(0)):
                off = True
            elif ERREXIT_ON.match(m.group(0)):
                off = False
    return off


def check_text(name, text):
    bad, exempt, ok = [], [], 0
    for first, body in run_blocks(text):
        ll = logical_lines(body, first)
        for idx, (no, line) in enumerate(ll):
            ex = EXEMPT.search(line)
            code = re.sub(r"(^|\s)#.*$", "", line)
            is_pipe = bool(PIPE_USE.search(code))
            is_subst = bool(SUBST_USE.search(code))
            out = output_file(line)
            if not is_pipe and not is_subst and not out:
                continue
            if ex:
                reason = ex.group(1).strip()
                if len(reason) >= 10:
                    exempt.append(f"{name}:{no}: exempt — {reason}")
                    continue
                bad.append(f"{name}:{no}: download-hash-exempt without a reason (>= 10 chars)")
                continue
            if is_subst:
                bad.append(f"{name}:{no}: download inside <( ) or $( ) — never verifiable: {line.strip()[:120]}")
                continue
            if is_pipe:
                bad.append(f"{name}:{no}: download piped into an interpreter/extractor — never verifiable: {line.strip()[:120]}")
                continue
            b = base(out)
            later = [l for _, l in ll[idx + 1:]]
            word = re.compile(r"(?<![\w.-])" + re.escape(b) + r"(?![\w.-])") if b else None  # (c)
            selfgen = word and any(SELF_SUM.search(l) and word.search(l) for _, l in ll)  # (d)
            vat = None  # index of the first verification line that cannot be neutralised (b, DHC-02)
            for k in range(idx + 1, len(ll)):
                l = ll[k][1]
                if VERIFY.search(l) and word.search(l) and not NEUTERED.search(l) and not NEGATED.search(l) and not errexit_off(ll, k):
                    vat = k
                    break
            used = None  # a use of the file before that verification (DHC-02)
            if word and vat is not None:
                use = re.compile(USE.replace("NAME", re.escape(b)).replace("WORD", word.pattern))
                after_dl = re.split(r"&&|;|\|\|", code)
                seg = next((i for i, x in enumerate(after_dl) if re.search(r"\b(curl|wget|Invoke-WebRequest|iwr)\b", x, re.I)), 0)
                before_v = ll[vat][1][: VERIFY.search(ll[vat][1]).start()]
                spans = [(no, "&&".join(after_dl[seg + 1:]))] + [(n2, l2) for n2, l2 in ll[idx + 1:vat]] + [(ll[vat][0], before_v)]
                used = next((n2 for n2, l2 in spans if use.search(re.sub(r"(^|\s)#.*$", "", l2))), None)
            if selfgen:
                bad.append(f"{name}:{no}: '{out}' is checked against a checksum generated from the file itself in the same run block")
            elif used is not None:
                bad.append(f"{name}:{no}: '{out}' is used at line {used} before it is verified")
            elif vat is not None:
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
        ("curl -O then sha256sum -c naming only a sums file (c: not the file as a word)", 1, W + "      - run: |\n          curl -fsSLO https://x/tool.tgz\n          sha256sum -c tool.tgz.sha256\n"),
        ("curl -O then sha256sum -c of the same file", 0, W + "      - run: |\n          curl -fsSLO https://x/tool.tgz\n          echo \"abc  tool.tgz\" | sha256sum -c\n"),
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
        # DHC-01 (skyosv10-art round 9b): each of these was accepted by f1460218
        ("(a) curl > FILE without a hash", 1, W + "      - run: |\n          curl -fsSL https://x/tool > tool\n          chmod +x tool\n"),
        ("(a) curl >> FILE without a hash", 1, W + "      - run: curl -fsSL https://x/tool >> tool\n"),
        ("(a) curl > FILE then sha256sum -c", 0, W + "      - run: |\n          curl -fsSL https://x/tool > tool\n          echo \"abc  tool\" | sha256sum -c\n"),
        ("(a) curl | tee FILE", 1, W + "      - run: curl -fsSL https://x/tool | tee tool > /dev/null\n"),
        ("(a) curl | sudo tee -a FILE", 1, W + "      - run: curl -fsSL https://x/i | sudo tee -a /usr/local/bin/i\n"),
        ("(a) wget -qO- > FILE", 1, W + "      - run: wget -qO- https://x/tool > tool\n"),
        ("(a) curl 2>/dev/null is not a download", 0, W + "      - run: curl -fsS https://api/x 2>/dev/null | jq .\n"),
        ("(a) curl > /dev/null is not a download", 0, W + "      - run: curl -fsS https://x/health > /dev/null\n"),
        ("(a) curl | tee /dev/null is not a download", 0, W + "      - run: curl -fsS https://x/health | tee /dev/null\n"),
        ("(a) curl >&2 is not a download", 0, W + "      - run: curl -fsS https://api/x >&2\n"),
        ("(a) bash <(curl)", 1, W + "      - run: bash <(curl -fsSL https://x/install.sh)\n"),
        ("(a) sh -c \"$(curl)\"", 1, W + "      - run: sh -c \"$(curl -fsSL https://x/install.sh)\"\n"),
        ("(a) var=$(wget -qO- …)", 1, W + "      - run: v=$(wget -qO- https://x/v)\n"),
        ("(a) $(curl localhost) with a reasoned exemption", 0, W + "      - run: |\n          body=$(curl -fsS -X POST http://localhost:8079 \\\n            -d '[\"PING\"]' 2>/dev/null || true) # download-hash-exempt: readiness probe to a local service, reply only compared to PONG\n"),
        ("(b) sha256sum -c … || true", 1, W + "      - run: |\n          curl -fsSL -o age.tgz https://x/age.tgz\n          echo \"0000  age.tgz\" | sha256sum -c || true\n"),
        ("(b) sha256sum -c … || :", 1, W + "      - run: |\n          curl -fsSL -o age.tgz https://x/age.tgz\n          echo \"0000  age.tgz\" | sha256sum -c || :\n"),
        ("(b) sha256sum -c …; true", 1, W + "      - run: |\n          curl -fsSL -o age.tgz https://x/age.tgz\n          echo \"0000  age.tgz\" | sha256sum -c; true\n"),
        ("(c) short basename -o t is not matched by any 't'", 1, W + "      - run: |\n          curl -fsSL -o t https://x/t\n          echo \"abc  tool\" | sha256sum -c\n"),
        ("(c) basename as a prefix of another name", 1, W + "      - run: |\n          curl -fsSL -o age https://x/age\n          echo \"abc  age.tgz\" | sha256sum -c\n"),
        ("(d) self-generated checksum, one line", 1, W + "      - run: |\n          curl -fsSL -o age.tgz https://x/age.tgz\n          sha256sum age.tgz > s; sha256sum -c s && echo age.tgz\n"),
        ("(d) self-generated checksum, two lines", 1, W + "      - run: |\n          curl -fsSL -o age.tgz https://x/age.tgz\n          sha256sum age.tgz | tee age.sum\n          echo \"$(cat age.sum)\" | sha256sum -c && ls age.tgz\n"),
        ("(d) Get-FileHash | Out-File", 1, W + "      - shell: pwsh\n        run: |\n          Invoke-WebRequest https://x/age.zip -OutFile age.zip\n          Get-FileHash age.zip | Out-File h.txt\n          if ((Get-FileHash age.zip).Hash -ne (Get-Content h.txt)) { throw \"x\" }\n"),
        # DHC-02 (skyosv10-art round 9c): each of these was accepted by 77d0147e
        ("(1) curl | /bin/bash", 1, W + "      - run: curl -fsSL https://x/i.sh | /bin/bash\n"),
        ("(1) curl | /usr/bin/env bash", 1, W + "      - run: curl -fsSL https://x/i.sh | /usr/bin/env bash\n"),
        ("(1) curl | env bash", 1, W + "      - run: curl -fsSL https://x/i.sh | env bash\n"),
        ("(1) curl | sudo env -i PATH=/usr/bin sh", 1, W + "      - run: curl -fsSL https://x/i.sh | sudo env -i PATH=/usr/bin sh\n"),
        ("(1) curl | xargs -0 sh -c", 1, W + "      - run: curl -fsSL https://x/cmd | xargs -0 sh -c\n"),
        ("(1) curl | xargs -I{} bash -c '{}'", 1, W + "      - run: curl -fsSL https://x/cmd | xargs -I{} bash -c '{}'\n"),
        ("(1) curl | perl", 1, W + "      - run: curl -fsSL https://x/i.pl | perl\n"),
        ("(1) curl | ruby", 1, W + "      - run: curl -fsSL https://x/i.rb | ruby\n"),
        ("(1) curl | php", 1, W + "      - run: curl -fsSL https://x/i.php | php\n"),
        ("(1) curl | source /dev/stdin", 1, W + "      - run: curl -fsSL https://x/env | source /dev/stdin\n"),
        ("(1) curl | . /dev/stdin", 1, W + "      - run: curl -fsSL https://x/env | . /dev/stdin\n"),
        ("(1) curl | jq . is not a pipe into an interpreter", 0, W + "      - run: curl -fsS https://api/x | jq -r .tag\n"),
        ("(1) curl … || echo is not a pipe", 0, W + "      - run: curl -fsS https://x/health > /dev/null || echo down\n"),
        ("(2) backtick `curl`", 1, W + "      - run: v=`curl -fsSL https://x/v`\n"),
        ("(2) backtick `sudo wget -qO-`", 1, W + "      - run: echo `sudo wget -qO- https://x/v`\n"),
        ("(3) sha256sum -c … || echo", 1, W + "      - run: |\n          curl -fsSL -o age.tgz https://x/age.tgz\n          echo \"0000  age.tgz\" | sha256sum -c || echo mismatch\n"),
        ("(3) sha256sum -c … || exit 1 (rejected by rule: any ||)", 1, W + "      - run: |\n          curl -fsSL -o age.tgz https://x/age.tgz\n          echo \"0000  age.tgz\" | sha256sum -c || exit 1\n"),
        ("(3) if ! sha256sum -c; then echo; fi", 1, W + "      - run: |\n          curl -fsSL -o age.tgz https://x/age.tgz\n          if ! echo \"0000  age.tgz\" | sha256sum -c; then echo mismatch; fi\n"),
        ("(3) ! sha256sum -c", 1, W + "      - run: |\n          curl -fsSL -o age.tgz https://x/age.tgz\n          ! echo \"0000  age.tgz\" | sha256sum -c\n"),
        ("(3) set +e before the verification", 1, W + "      - run: |\n          set +e\n          curl -fsSL -o age.tgz https://x/age.tgz\n          echo \"0000  age.tgz\" | sha256sum -c\n"),
        ("(3) set +o errexit before the verification", 1, W + "      - run: |\n          curl -fsSL -o age.tgz https://x/age.tgz\n          set +o errexit\n          echo \"0000  age.tgz\" | sha256sum -c\n"),
        ("(3) set +ex before the verification", 1, W + "      - run: |\n          set +ex\n          curl -fsSL -o age.tgz https://x/age.tgz\n          echo \"0000  age.tgz\" | sha256sum -c\n"),
        ("(3) set +e then set -e before the verification", 0, W + "      - run: |\n          set +e\n          curl -fsSL -o age.tgz https://x/age.tgz\n          set -e\n          echo \"0000  age.tgz\" | sha256sum -c\n"),
        ("(3) set +e after the verification", 0, W + "      - run: |\n          curl -fsSL -o age.tgz https://x/age.tgz\n          echo \"0000  age.tgz\" | sha256sum -c\n          set +e\n"),
        ("(9d) sha256sum -c … && exit 0, then use", 1, W + "      - run: |\n          curl -fsSL -o age.tgz https://x/age.tgz\n          echo \"0000  age.tgz\" | sha256sum -c && exit 0\n          tar -xzf age.tgz\n"),
        ("(9d) [ -n \"$X\" ] && sha256sum -c … (check can be skipped)", 1, W + "      - run: |\n          curl -fsSL -o age.tgz https://x/age.tgz\n          [ -n \"$X\" ] && echo \"0000  age.tgz\" | sha256sum -c\n"),
        ("(9d) cd on its own line, then a plain verification (control)", 0, W + "      - run: |\n          curl -fsSL -o age.tgz https://x/age.tgz\n          cd .\n          echo \"0000  age.tgz\" | sha256sum -c\n"),
        ("(9d) use on the verification line before it, with ; (no &&)", 1, W + "      - run: |\n          curl -fsSL -o age.tgz https://x/age.tgz\n          tar -xzf age.tgz; echo \"0000  age.tgz\" | sha256sum -c\n"),
        ("(9d) curl | busybox sh", 1, W + "      - run: curl -fsSL https://x/i.sh | busybox sh\n"),
        ("(9d) curl | busybox ash", 1, W + "      - run: curl -fsSL https://x/i.sh | busybox ash\n"),
        ("(9d) curl | /bin/busybox sh", 1, W + "      - run: curl -fsSL https://x/i.sh | /bin/busybox sh\n"),
        ("(9d) curl | sudo busybox sh", 1, W + "      - run: curl -fsSL https://x/i.sh | sudo busybox sh\n"),
        ("(9d) curl | busybox tar", 1, W + "      - run: curl -fsSL https://x/a.tgz | busybox tar -xz\n"),
        ("(9d) busybox sh FILE before the verification", 1, W + "      - run: |\n          curl -fsSL -o i.sh https://x/i.sh\n          busybox sh i.sh\n          echo \"0000  i.sh\" | sha256sum -c\n"),
        ("(9d) curl | busybox sha256sum is not a download (control)", 0, W + "      - run: curl -fsSL https://x/a.tgz | busybox sha256sum\n"),
        ("(9d) curl | ssh is not an interpreter here (control)", 0, W + "      - run: curl -fsS https://x/health | ssh host cat\n"),
        ("(4) ./tool run before the verification", 1, W + "      - run: |\n          curl -fsSL -o tool https://x/tool\n          ./tool --version\n          echo \"0000  tool\" | sha256sum -c\n"),
        ("(4) $RUNNER_TEMP/tool run before the verification", 1, W + "      - run: |\n          curl -fsSL -o \"$RUNNER_TEMP/tool\" https://x/tool\n          \"$RUNNER_TEMP\"/tool --version\n          echo \"0000  $RUNNER_TEMP/tool\" | sha256sum -c\n"),
        ("(4) chmod +x before the verification", 1, W + "      - run: |\n          curl -fsSL -o tool https://x/tool\n          chmod +x tool\n          echo \"0000  tool\" | sha256sum -c\n"),
        ("(4) tar before the verification", 1, W + "      - run: |\n          curl -fsSL -o t.tgz https://x/t.tgz\n          tar -xzf t.tgz\n          echo \"0000  t.tgz\" | sha256sum -c\n"),
        ("(4) install before the verification", 1, W + "      - run: |\n          curl -fsSL -o tool https://x/tool\n          sudo install -m 0755 tool /usr/local/bin/tool\n          echo \"0000  tool\" | sha256sum -c\n"),
        ("(4) use on the download line itself", 1, W + "      - run: |\n          curl -fsSL -o tool https://x/tool && chmod +x tool\n          echo \"0000  tool\" | sha256sum -c\n"),
        ("(4) use on the verification line, before it", 1, W + "      - run: |\n          curl -fsSL -o t.tgz https://x/t.tgz\n          tar -xzf t.tgz && echo \"0000  t.tgz\" | sha256sum -c\n"),
        ("(4) chmod +x, tar and install after the verification", 0, W + "      - run: |\n          curl -fsSL -o t.tgz https://x/t.tgz\n          echo \"0000  t.tgz\" | sha256sum -c\n          tar -xzf t.tgz\n          chmod +x tool\n          sudo install -m 0755 tool /usr/local/bin/tool\n"),
        ("(1) curl | sudo -u root bash", 1, W + "      - run: curl -fsSL https://x/i.sh | sudo -u root bash\n"),
        ("(1) curl | \"$SHELL\"", 1, W + "      - run: curl -fsSL https://x/i.sh | \"$SHELL\"\n"),
        ("(1) curl | eval \"$(cat)\"", 1, W + "      - run: curl -fsSL https://x/i.sh | eval \"$(cat)\"\n"),
        ("(3) sha256sum -c … & (background)", 1, W + "      - run: |\n          curl -fsSL -o age.tgz https://x/age.tgz\n          echo \"0000  age.tgz\" | sha256sum -c &\n"),
        ("(3) sha256sum -c … && echo ok (rejected since DHC-03: && neutralises)", 1, W + "      - run: |\n          curl -fsSL -o age.tgz https://x/age.tgz\n          echo \"0000  age.tgz\" | sha256sum -c && echo ok\n"),
        ("(4) unzip before the verification", 1, W + "      - run: |\n          curl -fsSL -o t.zip https://x/t.zip\n          unzip t.zip\n          echo \"0000  t.zip\" | sha256sum -c\n"),
        ("(4) Expand-Archive before the verification", 1, W + "      - shell: pwsh\n        run: |\n          Invoke-WebRequest https://x/age.zip -OutFile age.zip\n          Expand-Archive age.zip -DestinationPath a\n          if ((Get-FileHash age.zip).Hash -ne \"AB\") { throw \"x\" }\n"),
        ("(4) bash FILE before the verification", 1, W + "      - run: |\n          curl -fsSL -o t.sh https://x/t.sh\n          bash t.sh\n          echo \"0000  t.sh\" | sha256sum -c\n"),
        ("(4) source FILE before the verification", 1, W + "      - run: |\n          curl -fsSL -o env.sh https://x/env.sh\n          source ./env.sh\n          echo \"0000  env.sh\" | sha256sum -c\n"),
        ("(4) another file used before the verification is not this file", 0, W + "      - run: |\n          curl -fsSL -o t.tgz https://x/t.tgz\n          chmod +x other.sh\n          echo \"0000  t.tgz\" | sha256sum -c\n"),
        # documented limits (e): NOT detected, kept as tests so a change in behaviour is visible
        ("(e) limit: gh release download is not covered", 0, W + "      - run: gh release download v1 -p tool.tgz\n"),
        ("(e) limit: python urlretrieve is not covered", 0, W + "      - run: python3 -c \"import urllib.request as u; u.urlretrieve('https://x/t', 't')\"\n"),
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
