# Runbook: Issuing CA key compromise suspected
**Severity:** SEV-1. **Owner:** PKI on-call + CISO delegate.
1. Declare incident; freeze issuance: `vault secrets disable pki_int` (or disable CA in ACM PCA).
2. Pull issuance audit from WORM archive for last 30d; list serials issued by the CA.
3. Convene root ceremony quorum; revoke the compromised issuing CA, publish CRL.
4. Stand up Issuing CA G2 (pre-staged in DR region), sign at ceremony.
5. Update trust distribution (MDM, trust bundles). Short-lived workload certs re-issue automatically within TTL.
6. Review: how did key leave HSM boundary? File ADR.
**Why it's survivable:** workload certs expire in <=72h, so G1 trust self-drains.
