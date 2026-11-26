# ADR-0002: Workload certs live 24-72h; revocation is by expiry
**Status:** Accepted
**Context:** CRL/OCSP availability becomes a hidden hard dependency; fail-open defeats security, fail-closed causes outages.
**Decision:** Workload leaf TTL <= 72h, renewed at 50% lifetime. CRL/OCSP kept for CAs and long-lived device/code-signing certs only.
**Consequences:** + No revocation on the hot path. - Issuance CA availability matters: sized as Tier 1, multi-region, TTL is the outage budget (a 72h cert survives a 72h CA outage).
