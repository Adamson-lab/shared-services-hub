# ADR-0005: One authoritative owner per zone; hybrid via conditional forwarders
**Status:** Accepted
**Decision:** Hub owns corp.internal and shared private zones; on-prem AD zones are forwarded, never duplicated. Spokes get resolver rules via RAM share; spokes cannot create competing zones for corp.internal.
**Consequences:** + No split-horizon drift. - Hub DNS is Tier 0; hence active-active across regions and 5 min RTO.
