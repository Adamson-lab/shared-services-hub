# Control mapping

| Hub capability | NIST 800-53 r5 | FFIEC / banking | PCI DSS 4.0 | Evidence in this repo |
|---|---|---|---|---|
| Central authN, MFA | IA-2, IA-5 | Authentication guidance | 8.4, 8.5 | `lab/identity/realm-corp.json`, sequence diagram 6 |
| Short-lived workload creds | IA-5(2), SC-12 | - | 4.2.1 | `lab/pki/vault-pki-init.sh` role max_ttl=72h |
| Key management, offline root | SC-12, SC-13 | Cryptographic controls | 3.6, 3.7 | ADR-0003, diagram 4 |
| Audit generation | AU-2, AU-3, AU-12 | Audit | 10.2 | Vault audit device -> pipeline, `vector.yaml` |
| Audit protection | AU-9, AU-11 | Record retention | 10.3, 10.5 | ADR-0004, Object Lock in `main.tf`, `hub.rego` |
| DNS integrity and filtering | SC-20, SC-21, SI-4 | Threat monitoring | 11.5 | `Corefile` sinkhole, Route 53 firewall |
| Segmentation | SC-7, AC-4 | Network segmentation | 1.3, 1.4 | TGW route tables, diagram 2 |
| Resilience | CP-2, CP-10, SC-36 | Business continuity | 12.10 | diagram 8, runbook DR |

> Mapping is a starting point for your GRC team, not an attestation.
