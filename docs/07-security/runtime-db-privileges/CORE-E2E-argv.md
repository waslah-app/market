# core-e2e: no credential in process arguments

**Claim:** CLM-0811 · **Work item:** M8-04 · **Status:** fixed on branch `fix/core-e2e-db-url-not-in-argv`

## Finding

`scripts/ci/core-e2e/up.sh` lines 111-114 on `main` `221d658f` started CORE like this:

```
start core-api env -C "$CORE_DIR" NODE_ENV=production DATABASE_URL="$CORE_DB" … node dist/server.js
start core-relay env -C "$CORE_DIR" … DATABASE_URL="$CORE_DB" … TELEGRAM_BOT_TOKEN="$TELEGRAM_SIM_TOKEN" … node dist/relay.js
```

The database URL (with its credential) and the simulated bot token were arguments of the `env` process. They were readable from `/proc/<pid>/cmdline` and `ps` by any local user until `env` exec'd node. The window is short, but the brief's rule is that no password goes in process arguments.

## Fix

`run_core_api` and `run_core_relay` each `cd` into `CORE_DIR`, `export` the variables, then `exec node`. The values live only in the environment. Because of the `exec`, the recorded pid is now node's own.

## Guard

`scripts/checks/validate-no-secret-argv.sh` rejects `env NAME=value` in tracked `scripts/**.sh` when `NAME` looks like a credential: `*DATABASE_URL`, `*DB_URL`, `*TOKEN`, `*SECRET`, `*PASSWORD`, `*PASSPHRASE`, `*PRIVATE_KEY` or `*API_KEY`. An empty value, such as `GH_TOKEN=` used to unset a token, passes. The output prints `file:line` and the variable name, never the value.

`scripts/checks/test-governance.sh` has six cases for the guard:
- the current tree;
- `env -C … DATABASE_URL=…`;
- a line-continued `TOKEN`;
- a prefix assignment;
- `export` then `exec`;
- an empty `GH_TOKEN=`.

On `main` the guard flags `up.sh:111` and `up.sh:113`. With the fix, all six cases pass.
