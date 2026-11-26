# ADR-0004: WORM log archive in a separate account with separate keys
**Status:** Accepted
**Context:** After an intrusion the first thing an attacker does is alter logs. Regulators (SEC 17a-4, FFIEC, FedRAMP AU-9) expect integrity.
**Decision:** S3 Object Lock COMPLIANCE, 7y, KMS CMK owned by the archive account, write-only role from pipeline, read only by Audit. Enforced in policy/hub.rego.
**Consequences:** + Defensible evidence. - Cannot delete mistakenly-logged PII; mitigated by redaction at the agent before the buffer.
