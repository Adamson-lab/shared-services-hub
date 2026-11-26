# Runbook: Log pipeline backpressure
1. Buffer lag alert > 15 min. Confirm hot-tier ingest vs archive path (archive must never drop).
2. Scale consumers; if SIEM license-throttled, route non-security class logs to warm tier only.
3. Never disable audit-class (DNS, CA, IdP) sources. Agents buffer 4h on disk.
4. After recovery verify no gaps: compare per-source sequence counters.
