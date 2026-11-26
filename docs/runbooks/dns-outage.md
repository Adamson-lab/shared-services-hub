# Runbook: Hub DNS degradation
1. Check resolver health dashboards; confirm scope (one region vs all).
2. If region A: shift weighted routing to B (`terraform apply -var active_region=b` or console failover).
3. Verify with `dig @<inbound-ip> app.corp.internal` from a spoke.
4. SERVFAIL spike with healthy resolvers => suspect forwarding loop; check `loop` plugin logs, recent zone changes.
5. Postmortem: was TTL tuned? Were stale caches the issue?
