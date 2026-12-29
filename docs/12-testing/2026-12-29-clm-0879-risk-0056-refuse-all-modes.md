# 2026-12-29 — CLM-0879 — risk-0056-apply refuses every mode: structural check

**Scope:** `.github/workflows/risk-0056-apply.yml` at `d449b67e5ff7bf9955de37da85d8e713b6ce6142` (branch `ops/clm-0879-risk-0056-refuse-all-modes`). Review finding F056-N1 (MEDIUM): `mode: preflight` on `main` connects read-only to the production database, which this handover forbids.

## Method
This is a static check, not an executed run. The workflow YAML was parsed with Python `yaml.safe_load` and its structure checked. The workflow was **not dispatched**, because any dispatch path could reach production.

## Output (verbatim)
```
jobs: ['guard', 'backup', 'apply']
guard step1 name: Refuse every mode — no production connection (CLM-0879 · F056-N1)
guard step1 has if: False | job guard if: False
guard step1 ends with exit 1: True
guard step1 uses env MODE, no ${{ }} in run: True
step1 before checkout: True
job backup needs: ['guard'] | depends on guard (direct or transitive): True
job apply needs: ['guard', 'backup'] | depends on guard (direct or transitive): True
```

## Result
| Property | Status |
|---|---|
| First `guard` step runs for every mode (no `if` on the step or the job) and ends with `exit 1` | PASS (static) |
| Mode reaches the shell through `env`, with no `${{ }}` interpolation in `run` | PASS (static) |
| The refusal runs before checkout and before any connection step | PASS (static) |
| `backup` and `apply` depend on `guard`, so neither starts | PASS (static) |
| Behaviour of a real dispatch | NOT RUN (by design) |

Re-enabling any mode needs a new owner decision.
