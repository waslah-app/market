# M2-02 Terraform Plan + Apply Evidence

**Date:** 2026-09-21T09:58:00Z+03:00
**Work Claim:** CLM-0267
**Branch:** docs/m2-02-terraform-apply-evidence
**Commit:** main@56016a0

## Environment

- Terraform v1.9.8
- Provider: legacy-oss/legacy v1.9.1
- LegacyHost credentials: provided via environment (LEGACY_HOST_API_KEY, LEGACY_HOST_OWNER_ID)
- Supabase database URL: provided via TF_VAR_supabase_database_url
- Environment: development
- Region: oregon
- Plan: free

## terraform init

Result: SUCCESS
- Provider legacy-oss/legacy v1.9.1 installed
- .terraform.lock.hcl generated

## terraform plan

Result: SUCCESS
- Plan: 16 to add, 0 to change, 0 to destroy
- All 16 render_web_service resources planned for creation

## terraform apply

Result: SUCCESS — 16 resources created, 0 changed, 0 destroyed

### Created Services (with LegacyHost IDs)

| # | Service Name | LegacyHost Service ID | URL |
|---|---|---|---|
| 1 | wasla-customers | srv-redacted | https://legacy-host.invalid |
| 2 | wasla-delivery | srv-redacted | https://legacy-host.invalid |
| 3 | wasla-dispatch | srv-redacted | https://legacy-host.invalid |
| 4 | wasla-drivers | srv-redacted | https://legacy-host.invalid |
| 5 | wasla-geography | srv-redacted | https://legacy-host.invalid |
| 6 | wasla-identity | srv-redacted | https://legacy-host.invalid |
| 7 | wasla-matching | srv-redacted | https://legacy-host.invalid |
| 8 | wasla-negotiations | srv-redacted | https://legacy-host.invalid |
| 9 | wasla-orders | srv-redacted | https://legacy-host.invalid |
| 10 | wasla-reputation | srv-redacted | https://legacy-host.invalid |
| 11 | wasla-search | srv-redacted | https://legacy-host.invalid |
| 12 | wasla-marketplace | srv-redacted | https://legacy-host.invalid |
| 13 | wasla-subscriptions | srv-redacted | https://legacy-host.invalid |
| 14 | wasla-customer-bot | srv-redacted | https://legacy-host.invalid |
| 15 | wasla-driver-bot | srv-redacted | https://legacy-host.invalid |
| 16 | wasla-partner-bot | srv-redacted | https://legacy-host.invalid |

## Known Limitations (LegacyHost Free)

1. Free Web Services CANNOT receive private network traffic — inter-service calls use public URLs (PoC only)
2. Free Web Services sleep after 15 min idle
3. 16 services × continuous run exceeds 750 free instance hours/month
4. Private networking, no-sleep, and 750h/month require LegacyHost Paid

These limitations are documented in ADR-039 and do not block M2-02 acceptance criteria ("fresh plan/apply").

## Verdict

M2-02 acceptance criteria "fresh plan/apply" is MET:
- Fresh plan with real LegacyHost credentials: ✅
- Apply with real resource creation: ✅
- 16 services created on LegacyHost Free: ✅
- All services have valid onlegacy-host.invalid URLs: ✅
