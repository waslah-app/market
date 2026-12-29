#!/usr/bin/env bash
# Self-test for pgdg-apt.sh (CLM-0883 · SC-PG-01). No network, no root: curl, sudo and
# lsb_release are replaced by fakes on PATH. Runs in `verify` (ci.yml).
#   bash scripts/ops/db-backup/pgdg-apt-selftest.sh [path/to/pgdg-apt.sh]
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(git -C "$HERE" rev-parse --show-toplevel)
S="${1:-$HERE/pgdg-apt.sh}"
REAL="$HERE/fixtures/pgdg-ACCC4CF8.asc"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
pass=0 fail=0
ok() {
	echo "PASS  $1"
	pass=$((pass + 1))
}
ko() {
	echo "FAIL  $1"
	fail=$((fail + 1))
}
expect() { # expect 0|1 "name" cmd...
	local want="$1" name="$2"
	shift 2
	if "$@" >"$T/out" 2>&1; then got=0; else got=1; fi
	[ "$got" = "$want" ] && ok "$name" || {
		ko "$name (exit $got, want $want)"
		sed 's/^/      /' "$T/out"
	}
}

# fake keys: a different key, and one whose user id carries the PGDG fingerprint as text
export GNUPGHOME="$T/gnupg"
mkdir -m 700 "$GNUPGHOME"
gpg --batch --no-tty --passphrase '' --quick-gen-key 'fake pgdg <fake@example.invalid>' ed25519 sign never 2>/dev/null
gpg --batch --no-tty --armor --export fake@example.invalid >"$T/fake.asc"
gpg --batch --no-tty --passphrase '' --quick-gen-key 'B97B0AFCAA1A47F044F244A07FCC7D46ACCC4CF8 <uid@example.invalid>' ed25519 sign never 2>/dev/null
gpg --batch --no-tty --armor --export uid@example.invalid >"$T/uid.asc"
unset GNUPGHOME
cat "$REAL" "$T/fake.asc" >"$T/two.asc"
: >"$T/empty.asc"
printf '<html>not a key</html>\n' >"$T/html.asc"

expect 0 "real PGDG key verifies" bash "$S" verify "$REAL"
expect 1 "fake key with another fingerprint is refused" bash "$S" verify "$T/fake.asc"
expect 1 "PGDG fingerprint only in the user id is refused" bash "$S" verify "$T/uid.asc"
expect 1 "real key plus an extra key in one file is refused" bash "$S" verify "$T/two.asc"
expect 1 "empty file is refused" bash "$S" verify "$T/empty.asc"
expect 1 "non-key content (HTML error page) is refused" bash "$S" verify "$T/html.asc"
expect 1 "missing file is refused" bash "$S" verify "$T/nope.asc"

# install with fakes: curl copies $FAKE_KEY to -o; sudo runs the command; lsb_release says noble
mkdir "$T/bin"
cat >"$T/bin/curl" <<'F'
#!/usr/bin/env bash
o=""; while [ $# -gt 0 ]; do [ "$1" = -o ] && o="$2"; shift; done; cp "$FAKE_KEY" "$o"
F
printf '#!/usr/bin/env bash\n"$@"\n' >"$T/bin/sudo"
printf '#!/usr/bin/env bash\necho noble\n' >"$T/bin/lsb_release"
chmod +x "$T/bin/"*
inst() { # inst KEYFILE TAG
	PATH="$T/bin:$PATH" FAKE_KEY="$1" PGDG_KEYRING="$T/$2/keyring.gpg" PGDG_LIST="$T/$2/pgdg.list" bash "$S" install
}
mkdir "$T/good" "$T/bad"
expect 0 "install with the real key succeeds" inst "$REAL" good
if [ -s "$T/good/keyring.gpg" ] && grep -qx "deb \[signed-by=$T/good/keyring.gpg\] https://apt.postgresql.org/pub/repos/apt noble-pgdg main" "$T/good/pgdg.list"; then
	ok "install writes the keyring and a signed-by https source"
else ko "install output (keyring/source) wrong"; fi
expect 1 "install with a fake key exits non-zero" inst "$T/fake.asc" bad
[ ! -e "$T/bad/keyring.gpg" ] && [ ! -e "$T/bad/pgdg.list" ] && ok "install with a fake key writes nothing" || ko "install with a fake key wrote files"
grep -q "fingerprint check failed — refusing to install" "$T/out" && ok "install with a fake key says why it refused" || ko "install with a fake key: no explicit refusal"

# static: no workflow may trust a downloaded key globally or fetch a key without this script
static() { # static DIR → 1 if a violation exists
	local d="$1" bad
	bad=$(grep -rnE 'trusted\.gpg\.d|apt-key add|curl[^|]*\.asc|\.asc[^|]*\|[[:space:]]*(sudo[[:space:]]+)?gpg' "$d" 2>/dev/null || true)
	[ -z "$bad" ] || {
		printf '%s\n' "$bad"
		return 1
	}
}
expect 0 "repository workflows: no trusted.gpg.d and no unverified key download" static "$ROOT/.github/workflows"
mkdir "$T/wf"
printf '      - run: |\n          curl -fsSL https://www.postgresql.org/media/keys/ACCC4CF8.asc | sudo gpg --dearmor -o /etc/apt/trusted.gpg.d/postgresql.gpg\n' >"$T/wf/old.yml"
expect 1 "static check rejects the old pattern (fixture)" static "$T/wf"

echo "pgdg-apt self-test: $pass PASS / $fail FAIL"
[ "$fail" = 0 ]
