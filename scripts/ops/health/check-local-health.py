#!/usr/bin/env python3
"""#108 — read-only health probe for a locally hosted WASLA Market server (no Render).

Targets are passed explicitly, never inferred from a convention:

    check-local-health.py [--report FILE] [--timeout S] TARGET [TARGET ...]

    TARGET = NAME=BASE_URL[@health=PATH][,ready=PATH|none]

Defaults are `health=/health` and `ready=/ready`. Market services do not share
one route shape (measured on main 62201af9): `delivery` answers
`/delivery/health` and `/delivery/ready`; `audit`, `customers`, `identity`,
`marketplace` and others expose `/health` and no readiness route at all. So the
paths are per target, and `ready=none` declares that a service exposes no
readiness route.

Liveness and readiness are different answers and are reported separately:

  * liveness  — `GET <health>` must be HTTP 200 *and* its body must not deny
                health (see below). `marketplace` answers 200
                `{"status":"unavailable"}` and `customers` 200
                `{"status":"degraded"}`: a 200 status line alone is not health.
  * readiness — `GET <ready>` must be HTTP 200 and its body must not deny
                readiness. `delivery` answers 503 with
                `{"status":"unavailable","checks":[{"name":"database","ok":false,
                "detail":"schema_missing"}]}`; a 200 whose body says
                `schema_missing`/`unavailable` is also a failure (RISK-0056).

A body denies health/readiness when, read as JSON:
  * top-level `status` is present and is not one of ok/ready/healthy/up/pass, or
  * top-level `database` is present and is one of the failure words, or
  * any entry of top-level `checks` has `ok: false` or a failure-word `detail`.
`dependencies` entries are informational (`gates_readiness: false` in the
delivery contract) and are reported, never judged. A body that is not JSON is
judged by the status line alone and flagged `body_not_json` in the report.

A refused / timed-out connection is a failure (`status: null`).

Exit codes:
  0  every target is live and ready;
  1  at least one target failed liveness or readiness;
  2  bad usage;
  3  no failure, but at least one target declared `ready=none`: it is live, and
     nothing was measured that could call it ready. That is not success.

Only GET is issued, without credentials. A JSON report records, per target and
path, the status, elapsed time, verdict, reason and the first 400 bytes of body.
"""
import json
import sys
import time
import urllib.error
import urllib.request

FAILURE_WORDS = {
    "schema_missing", "unavailable", "error", "down", "failed", "degraded",
    "not_ready", "unreachable", "database_missing", "authentication_failed",
    "statement_timeout", "probe_timeout", "probe_not_wired",
}
POSITIVE_STATUS = {"ok", "ready", "healthy", "up", "pass"}

EXIT_OK, EXIT_FAIL, EXIT_USAGE, EXIT_NOT_CLAIMED = 0, 1, 2, 3


def _get(url, timeout):
    started = time.monotonic()
    try:
        with urllib.request.urlopen(url, timeout=timeout) as resp:
            body = resp.read(400)
            return resp.status, body, time.monotonic() - started
    except urllib.error.HTTPError as err:
        with err:
            return err.code, err.read(400), time.monotonic() - started
    except (urllib.error.URLError, OSError, TimeoutError) as err:
        return None, str(err).encode()[:400], time.monotonic() - started


def body_denial(body):
    """Return (denied, reason). Every denying field is named, so a 503 that says
    `status=unavailable` also carries the check detail (`schema_missing`) that explains it."""
    try:
        data = json.loads(body.decode("utf-8", "replace"))
    except ValueError:
        return False, "body_not_json"
    if not isinstance(data, dict):
        return False, "body_not_object"
    reasons = []
    status = data.get("status")
    if isinstance(status, str) and status.lower() not in POSITIVE_STATUS:
        reasons.append(f"status={status}")
    database = data.get("database")
    if isinstance(database, str) and database.lower() in FAILURE_WORDS:
        reasons.append(f"database={database}")
    checks = data.get("checks")
    if isinstance(checks, list):
        for check in checks:
            if not isinstance(check, dict):
                continue
            name = check.get("name", "?")
            detail = check.get("detail")
            if check.get("ok") is False:
                reasons.append(f"check {name} ok=false detail={detail}")
            elif isinstance(detail, str) and detail.lower() in FAILURE_WORDS:
                reasons.append(f"check {name} detail={detail}")
    return (True, "; ".join(reasons)) if reasons else (False, None)


def _judge(base, path, timeout):
    status, body, elapsed = _get(base + path, timeout)
    if status is None:
        ok, reason = False, "connection_failed"
    elif status != 200:
        denied, why = body_denial(body)
        ok, reason = False, f"http_{status}" + (f" ({why})" if denied else "")
    else:
        denied, why = body_denial(body)
        ok, reason = (not denied), why
    return {
        "path": path,
        "status": status,
        "ok": ok,
        "reason": reason,
        "elapsed_s": round(elapsed, 3),
        "body": body.decode("utf-8", "replace"),
    }


def parse_target(spec):
    """NAME=BASE_URL[@health=PATH][,ready=PATH|none] -> dict, or raise ValueError."""
    if "=" not in spec or spec.startswith("-"):
        raise ValueError(f"not a target: {spec!r}")
    name, rest = spec.split("=", 1)
    if not name:
        raise ValueError(f"empty target name: {spec!r}")
    base, _, opts = rest.partition("@")
    if not base.startswith(("http://", "https://")):
        raise ValueError(f"base URL must be http(s): {spec!r}")
    target = {"name": name, "base": base.rstrip("/"), "health": "/health", "ready": "/ready"}
    if opts:
        for opt in opts.split(","):
            key, sep, value = opt.partition("=")
            if not sep or key not in ("health", "ready") or not value:
                raise ValueError(f"bad option {opt!r} in {spec!r}")
            if value != "none" and not value.startswith("/"):
                raise ValueError(f"path must start with / in {spec!r}")
            if key == "health" and value == "none":
                raise ValueError(f"liveness cannot be declared absent: {spec!r}")
            target[key] = None if value == "none" else value
    return target


def probe(target, timeout=5.0):
    result = {"name": target["name"], "base": target["base"], "live": None, "ready": None}
    result["live"] = _judge(target["base"], target["health"], timeout)
    if target["ready"] is None:
        result["ready"] = {"path": None, "ok": None, "reason": "ready_not_exposed"}
        result["verdict"] = "live_only" if result["live"]["ok"] else "fail"
    else:
        result["ready"] = _judge(target["base"], target["ready"], timeout)
        result["verdict"] = "ready" if (result["live"]["ok"] and result["ready"]["ok"]) else "fail"
    return result


def main(argv):
    report, timeout, specs = "local-health-report.json", 5.0, []
    args = list(argv)
    while args:
        arg = args.pop(0)
        if arg == "--report" and args:
            report = args.pop(0)
        elif arg == "--timeout" and args:
            try:
                timeout = float(args.pop(0))
            except ValueError:
                print(__doc__, file=sys.stderr)
                return EXIT_USAGE
        else:
            specs.append(arg)
    if not specs:
        print("no targets given", file=sys.stderr)
        return EXIT_USAGE
    try:
        targets = [parse_target(s) for s in specs]
    except ValueError as err:
        print(f"usage error: {err}", file=sys.stderr)
        return EXIT_USAGE
    results = [probe(t, timeout) for t in targets]
    with open(report, "w", encoding="utf-8") as fh:
        json.dump(results, fh, ensure_ascii=False, indent=2)
    for r in results:
        why = r["live"]["reason"] if not r["live"]["ok"] else r["ready"]["reason"]
        print(f"{r['verdict'].upper():9} {r['name']}" + (f"  ({why})" if why else ""))
    verdicts = {r["verdict"] for r in results}
    if "fail" in verdicts:
        return EXIT_FAIL
    if "live_only" in verdicts:
        return EXIT_NOT_CLAIMED
    return EXIT_OK


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
