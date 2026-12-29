#!/usr/bin/env bash
# PGDG apt repository with a pinned key fingerprint (CLM-0883 · SC-PG-01).
#
# Used by every workflow that installs postgresql-client from apt.postgresql.org. Before this
# script, each one piped https://www.postgresql.org/media/keys/ACCC4CF8.asc into
# /etc/apt/trusted.gpg.d/ with no fingerprint check, so the downloaded key was trusted for
# ALL apt sources, in jobs whose environment holds production secrets.
#
# Now:
#   1. the key is downloaded to a file (https only);
#   2. it must contain exactly ONE primary key, whose fingerprint equals PGDG_FPR; otherwise exit 1;
#   3. it is installed in /usr/share/keyrings/ and used only by the PGDG source (signed-by=).
#
# PGDG_FPR source (checked 2026-12-29, three independent channels, same fingerprint):
#   - https://www.postgresql.org/media/keys/ACCC4CF8.asc
#   - https://keyserver.ubuntu.com (lookup by fingerprint)
#   - Debian postgresql-common pgdg/apt.postgresql.org.asc (salsa.debian.org) — byte-identical
#     to the postgresql.org file.
#
# Usage:
#   bash scripts/ops/db-backup/pgdg-apt.sh install        # download, verify, install key + source
#   bash scripts/ops/db-backup/pgdg-apt.sh verify FILE    # verify a key file only (no root)
# Self-test: bash scripts/ops/db-backup/pgdg-apt-selftest.sh
set -euo pipefail

PGDG_FPR="B97B0AFCAA1A47F044F244A07FCC7D46ACCC4CF8"
PGDG_KEY_URL="${PGDG_KEY_URL:-https://www.postgresql.org/media/keys/ACCC4CF8.asc}"
PGDG_KEYRING="${PGDG_KEYRING:-/usr/share/keyrings/pgdg-archive-keyring.gpg}"
PGDG_LIST="${PGDG_LIST:-/etc/apt/sources.list.d/pgdg.list}"

# pgdg_verify_key FILE → 0 only if FILE holds exactly one primary key with fingerprint PGDG_FPR.
pgdg_verify_key() {
	local f="$1" home out pubs fpr
	home=$(mktemp -d)
	out=$(GNUPGHOME="$home" gpg --batch --no-tty --show-keys --with-colons "$f" 2>/dev/null) || out=""
	rm -rf "$home"
	pubs=$(printf '%s\n' "$out" | grep -c '^pub:' || true)
	if [ "$pubs" != 1 ]; then
		echo "pgdg: expected exactly 1 primary key in $f, found $pubs" >&2
		return 1
	fi
	fpr=$(printf '%s\n' "$out" | awk -F: '$1=="pub"{p=1;next} p&&$1=="fpr"{print $10; exit}')
	if [ "$fpr" != "$PGDG_FPR" ]; then
		echo "pgdg: key fingerprint mismatch: got ${fpr:-none}, want $PGDG_FPR" >&2
		return 1
	fi
	echo "pgdg: key fingerprint verified: $PGDG_FPR"
}

pgdg_install() {
	local tmp codename
	tmp=$(mktemp -d)
	curl -fsSL --proto '=https' --tlsv1.2 -o "$tmp/key.asc" "$PGDG_KEY_URL"
	if ! pgdg_verify_key "$tmp/key.asc"; then
		rm -rf "$tmp"
		echo "::error::PGDG signing key fingerprint check failed — refusing to install (SC-PG-01)."
		exit 1
	fi
	GNUPGHOME="$tmp" gpg --batch --no-tty --dearmor -o "$tmp/key.gpg" "$tmp/key.asc"
	sudo install -D -m 0644 "$tmp/key.gpg" "$PGDG_KEYRING"
	rm -rf "$tmp"
	codename=$(lsb_release -cs)
	echo "deb [signed-by=$PGDG_KEYRING] https://apt.postgresql.org/pub/repos/apt ${codename}-pgdg main" |
		sudo tee "$PGDG_LIST" >/dev/null
	echo "pgdg: source ${codename}-pgdg signed-by $PGDG_KEYRING"
}

case "${1:-}" in
install) pgdg_install ;;
verify) pgdg_verify_key "${2:?verify needs a key file}" ;;
*)
	echo "usage: $0 install | verify FILE" >&2
	exit 2
	;;
esac
