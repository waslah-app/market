# ── Input variables for WASLA infrastructure ──────────────────────────
# No secrets here — use TF_VAR_* environment variables or a secrets manager.
# See ADR-038 §2.2 and M2-03 (secrets/KMS/rotation).
# Provider-neutral (D-OWN-DEPLOY · CLM-0910): no hosting provider is declared here.

variable "environment" {
  description = "Deployment environment: development, staging, production"
  type        = string

  validation {
    condition     = contains(["development", "staging", "production"], var.environment)
    error_message = "environment must be one of: development, staging, production."
  }
}

variable "supabase_database_url" {
  description = "PostgreSQL connection string for Supabase managed database. Provided via TF_VAR_supabase_database_url — never committed."
  type        = string
  sensitive   = true
}

variable "supabase_service_role_key" {
  description = "Supabase service-role API key. Provided via TF_VAR_supabase_service_role_key — never committed."
  type        = string
  sensitive   = true
}

variable "wasla_service_auth_keys" {
  description = "Comma-separated kid:status:secret entries for service-to-service auth. Provided via TF_VAR_wasla_service_auth_keys — never committed."
  type        = string
  sensitive   = true
}

variable "wasla_service_auth_active_kid" {
  description = "Active key ID for service auth signing. Provided via TF_VAR_wasla_service_auth_active_kid."
  type        = string
  sensitive   = true
}
