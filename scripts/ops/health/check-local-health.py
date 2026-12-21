#!/usr/bin/env python3
"""#108 — read-only health probe for a locally hosted WASLA server (no Render).

Targets are passed explicitly, never inferred from a convention:

    check-local-health.py [--report FILE] [--timeout S] NAME=BASE_URL [NAME=BASE_URL ...]

For each target the probe issues GET only, no credentials:
  * `<BASE_URL>/health`  must answer HTTP 200 (liveness);
  * `<BASE_URL>/ready`   is also asked; HTTP 200 is required and a body whose
    `database`/`status` field says `schema_missing`, `unavailable`, `error` or
    `down` is a failure even if the status line is 200 (RISK-0056: a 200 that
    says `schema_missing` is not healthy).
A refused/timed-out connection is a failure. Exit 0 only if every target is
healthy, 1 otherwise, 2 for bad usage. A JSON report records status, elapsed
time and the first 400 bytes of each body.
"""
import json
import sys
import time
import urllib.error
import urllib.request

BAD_WORDS = {"schema_missing", "unavailable", "error", "down", "failed"}


def _get(url, timeout):
    started = time.monotonic()
    try:
        with urllib.request.urlopen(url, timeout=timeout) as resp:
            body = resp.read(400)
            return resp.status, body, time.monotonic() - started
    except urllib.error.HTTPError as err:
        return err.code, err.read(400), time.monotonic() - started
    except (urllib.error.URLError, OSError, TimeoutError) as err:
        return None, str(err).encode()[:400], time.monotonic() - started


def _body_bad(body):
    try:
        data = json.loads(body.decode("utf-8", "replace"))
    except ValueError:
        return False
    if not isinstance(data, dict):
        return False
    for key in ("database", "status"):
        value = data.get(key)
        if isinstance(value, str) and value.lower() in BAD_WORDS:
            return True
    return False


def probe(name, base, timeout=5.0):
    base = base.rstrip("/")
    result = {"name": name, "base": base, "checks": {}, "healthy": True}
    for path in ("/health", "/ready"):
        status, body, elapsed = _get(base + path, timeout)
        ok = status == 200 and not _body_bad(body)
        result["checks"][path] = {
            "status": status,
            "ok": ok,
            "elapsed_s": round(elapsed, 3),
            "body": body.decode("utf-8", "replace"),
        }
        result["healthy"] = result["healthy"] and ok
    return result


def main(argv):
    report, timeout, targets = "local-health-report.json", 5.0, []
    args = list(argv)
    while args:
        arg = args.pop(0)
        if arg == "--report" and args:
            report = args.pop(0)
        elif arg == "--timeout" and args:
            timeout = float(args.pop(0))
        elif "=" in arg and not arg.startswith("-"):
            targets.append(tuple(arg.split("=", 1)))
        else:
            print(__doc__, file=sys.stderr)
            return 2
    if not targets:
        print("no targets given", file=sys.stderr)
        return 2
    results = [probe(n, u, timeout) for n, u in targets]
    with open(report, "w", encoding="utf-8") as fh:
        json.dump(results, fh, ensure_ascii=False, indent=2)
    bad = [r["name"] for r in results if not r["healthy"]]
    for r in results:
        print(("OK   " if r["healthy"] else "FAIL ") + r["name"])
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
