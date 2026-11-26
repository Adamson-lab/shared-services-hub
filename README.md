# Shared Services Hub: DNS, PKI, Identity, Logging

A reference implementation of the enterprise **shared services hub** that every regulated organization
(banks, insurers, federal agencies, parastatals, Fortune 500) ends up needing, with a **live lab you can run in
one command** and **production-shaped Terraform** for the same architecture.

> The executive problem: four foundational services (naming, trust, identity, evidence) are usually built
> separately by different teams, fail in correlated ways, and are the first things auditors and attackers probe.
> This repo treats them as **one product with one blast-radius model**.

## Run the live lab (about 3 minutes, needs Docker)

```bash
make up      # DNS + PKI + Identity + Logging + a mTLS spoke app
make test    # 13 end-to-end assertions (see below)
make down
```

| Capability | Live in lab | Prod-shaped in `terraform/` |
|---|---|---|
| **DNS** | CoreDNS: authoritative zone, DNS-firewall sinkhole, conditional forwarder, loop detection | Route 53 Resolver inbound/outbound, shared rules via RAM, DNS Firewall |
| **PKI** | Vault two-tier CA (root, issuing), policy-restricted 72h EC certs, CRL/AIA URLs, audit device | ACM Private CA root/subordinate, CRL in S3 |
| **Identity** | Keycloak realm, OIDC, **Grafana SSO through it**, groups | (IdP is deployed per org standard; interface identical) |
| **Logging** | Vector -> Loki -> Grafana; DNS, Vault audit, Keycloak logs classified and queryable | KMS-encrypted S3 **Object Lock COMPLIANCE** 7y archive |
| **Network** | Isolated compose network | Transit Gateway, no default association, RAM-shared |

`make test` proves: name resolves; malware domain is sinkholed; chain verifies to root; **mTLS succeeds with a
hub-issued cert**; **CA refuses to issue for `evil.example.com`**; OIDC JWT issued; bad password rejected;
and DNS, CA-audit and IdP events **all arrive in the central log store**.

## Nine platforms

| Platform | Directory | Notes |
|---|---|---|
| AWS | `terraform/aws-hub` | TGW, Resolver + DNS Firewall, ACM PCA, Object Lock |
| Azure | `terraform/azure-hub` | vWAN, DNS Private Resolver, Key Vault HSM, Entra Conditional Access |
| GCP | `terraform/gcp-hub` | NCC, Cloud DNS, CA Service, locked retention, Workforce Federation |
| OCI | `terraform/oci-hub` | DRG, DNS resolver, Certificates, Service Connector |
| IBM Cloud | `terraform/ibm-hub` | Transit GW, DNS Services, Secrets Manager CA, COS retention |
| Alibaba | `terraform/alibaba-hub` | **Sovereign boundary**: CEN, PrivateZone, SLS |
| Tencent | `terraform/tencent-hub` | **Sovereign boundary**: CCN, Private DNS, CLS |
| Huawei | `terraform/huawei-hub` | **Sovereign boundary**: Enterprise Router, DNS, CCM CA, LTS |
| Salesforce | `integrations/salesforce` | SaaS spoke: SSO/SCIM, cert-based API auth, Event Monitoring to hub |

Multi-cloud proof in the lab (second "cloud" with its own DNS authority and sovereign CA):

```bash
make up-multicloud && make test-multicloud
```
asserts DNS delegation both ways, **separate trust domains reject each other's certs**, an explicit federated
bundle accepts both, and Salesforce-shaped events reach the central log store.
See **[docs/MULTICLOUD.md](docs/MULTICLOUD.md)** for 5 more diagrams and the honest capability-gap matrix.

## The diagrams

Full set in **[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)**:
1. Landscape and trust boundaries 2. Network and segmentation 3. DNS resolution paths 4. PKI hierarchy
5. Cert issuance sequence 6. SSO/federation sequence 7. Logging to evidence pipeline 8. Failure domains and DR

```mermaid
flowchart LR
  SP["Spokes: Retail, Payments PCI, Federal"] -->|"DNS"| D["DNS hub"]
  SP -->|"mTLS certs"| P["PKI hub"]
  SP -->|"OIDC"| I["Identity hub"]
  SP -->|"logs one-way"| L["Logging hub"]
  P -->|"audit"| L
  I -->|"auth events"| L
  D -->|"query logs"| L
  L --> W[("WORM archive 7y")]
```

## Executive lens

| Question a C-suite asks | Answer in this repo |
|---|---|
| What happens if a region dies? | RTO/RPO table, diagram 8, active-active hub |
| What if a CA key leaks? | Runbook; 72h certs make trust self-draining |
| Can we prove logs weren't altered? | COMPLIANCE-mode Object Lock, enforced by policy-as-code |
| What maps to our audit scope? | [docs/CONTROLS.md](docs/CONTROLS.md) |
| Why these choices? | [docs/adr/](docs/adr/) |

## Repo map

```
lab/            runnable stack (docker compose) + smoke-test.sh
terraform/      8 cloud hubs (aws azure gcp oci ibm alibaba tencent huawei), same shape
integrations/   Salesforce (SSO/SCIM, JWT-cert auth, Event Monitoring feed)
policy/         OPA/Rego guardrails run in CI (conftest) against terraform plans
docs/           ARCHITECTURE.md (8 diagrams), ADRs, CONTROLS.md, runbooks
.github/        CI: lint, validate, and run the live lab end to end
```

## Honest limits

- **Lab is not production**: Vault/Keycloak dev modes, plain HTTP, no HSM, single node. Production hardening
  (auto-unseal with HSM/KMS, HA Raft, TLS everywhere, WAF, rate limits) is called out per ADR.
- Terraform for all eight clouds is **unvalidated and unapplied**. I could not run `terraform validate` here, and
  I'm least certain of argument names on OCI retention rules, Huawei CCM/DNS endpoints, Tencent, and Alibaba. The CI matrix
  runs `terraform validate` per cloud; expect to fix a few attributes on the first run.
  Subordinate CA activation (CSR signed by the root) is a deliberate manual ceremony step.
- Control mapping is a starting point, not an attestation.

## Roadmap
Vault OIDC auth via Keycloak, SPIFFE/SPIRE attestation, Azure and GCP equivalents, Sigma detections for
CA-issuance anomalies, chaos game-day scripts.

License: Apache-2.0
