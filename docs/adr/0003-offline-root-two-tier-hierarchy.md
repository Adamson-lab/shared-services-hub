# ADR-0003: Offline HSM-backed root, online issuing tier
**Status:** Accepted
**Decision:** Root key never online; ceremony (3-of-5 quorum, witnessed, recorded) only to sign/renew issuing CAs. Separate issuing CAs per purpose (workload, device, code-signing) so compromise of one has bounded impact.
**Consequences:** + Root compromise requires physical compromise. - Ceremony overhead; mitigated by 5y issuing CA life and rehearsed runbook.
