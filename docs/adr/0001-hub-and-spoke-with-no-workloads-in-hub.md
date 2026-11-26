# ADR-0001: Hub hosts only shared control-plane services; no business workloads
**Status:** Accepted
**Context:** Hubs become dumping grounds. Every extra workload expands blast radius of the services everything depends on.
**Decision:** Dedicated accounts/subscriptions per hub service tier (identity, PKI, DNS/network, logging archive). Access via break-glass with session recording. Changes only through pipeline.
**Consequences:** + Smaller attack surface, clean audit scope (one PCI/FedRAMP boundary to defend). - More accounts to operate; mitigated by Terraform modules.
