terraform {
  required_version = ">= 1.5.0"

  # Provider-neutral scaffold (owner decision D-OWN-DEPLOY · CLM-0910 · ADR-082).
  # No hosting provider is declared. A target-specific module is added only
  # by a reviewed PR with its own ADR; credentials always come from the
  # environment, never from this repository.
}
