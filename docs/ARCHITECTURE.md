# Shared Services Hub: Architecture

Eight diagrams. Each answers a question an auditor, a CISO, or an outage bridge will ask.
All are Mermaid; GitHub renders them inline. `make diagrams` exports SVG.

---

## 1. Landscape: what the hub is and what trusts what

```mermaid
flowchart TB
  subgraph EXT["Outside the enterprise trust boundary"]
    HR["HR system of record"]
    INET["Internet and partners"]
    HSM["Offline Root CA<br/>HSM, quorum ceremony, vaulted"]
  end

  subgraph HUB["SHARED SERVICES HUB - dedicated accounts, no workloads, break-glass only"]
    direction TB
    subgraph ID["Identity"]
      IDP["Workforce IdP<br/>OIDC / SAML, phishing-resistant MFA"]
      WID["Workload identity<br/>SPIFFE / cloud IAM roles"]
    end
    subgraph DNSG["DNS"]
      RES["Recursive resolvers<br/>cache + DNSSEC validate"]
      AUTH["Authoritative private zones"]
      FW["DNS firewall<br/>threat-intel sinkhole"]
    end
    subgraph PKIG["PKI"]
      ISS["Issuing CAs<br/>online, short-lived certs"]
      OCSP["CRL / OCSP responders"]
    end
    subgraph LOGG["Logging and detection"]
      COL["Collectors"]
      BUS["Durable buffer"]
      SIEM["SIEM hot 90d"]
      WORM["WORM archive 7y<br/>Object Lock COMPLIANCE"]
    end
  end

  subgraph SPOKES["SPOKES - product, line-of-business, regulated enclaves"]
    S1["Retail banking VPC"]
    S2["Payments PCI enclave"]
    S3["Federal enclave"]
    S4["Partner-facing DMZ"]
  end

  HR -->|"joiner / mover / leaver"| IDP
  HSM -.->|"signs issuing CA, rare"| ISS
  INET --> FW
  SPOKES -->|"DNS queries"| RES
  SPOKES -->|"cert requests, attested"| ISS
  SPOKES -->|"OIDC / SAML"| IDP
  SPOKES -->|"logs, one-way"| COL
  WID --> ISS
  AUTH --- RES
  FW --- RES
  ISS --> OCSP
  COL --> BUS --> SIEM
  BUS --> WORM
  ISS -->|"audit events"| COL
  IDP -->|"auth events"| COL
  RES -->|"query logs"| COL
```

**Design rule:** spokes depend on the hub; the hub depends on nothing in spokes. Compromise of any spoke
must not grant write access to any hub control plane.

---

## 2. Network topology and segmentation

```mermaid
flowchart LR
  subgraph ONP["On-prem / colo"]
    DC["Data center"]
    ADDNS["Legacy AD DNS"]
  end
  subgraph REGA["Region A - primary"]
    TGWA(("Transit Gateway A"))
    subgraph HUBA["Hub VPC A"]
      INA["Resolver inbound"]
      OUTA["Resolver outbound"]
      CAA["Issuing CA A"]
      IDA["IdP node A"]
      COLA["Log collectors A"]
    end
    SPA1["Spoke: Payments - isolated RT"]
    SPA2["Spoke: Retail - prod RT"]
  end
  subgraph REGB["Region B - DR"]
    TGWB(("Transit Gateway B"))
    subgraph HUBB["Hub VPC B"]
      INB["Resolver inbound"]
      CAB["Issuing CA B"]
      IDB["IdP node B"]
      COLB["Log collectors B"]
    end
    SPB1["Spoke DR"]
  end
  DC ---|"Direct Connect + VPN"| TGWA
  DC ---|"Direct Connect + VPN"| TGWB
  TGWA <-->|"inter-region peering"| TGWB
  TGWA --- HUBA
  TGWA --- SPA1
  TGWA --- SPA2
  TGWB --- HUBB
  TGWB --- SPB1
  OUTA -->|"conditional forward"| ADDNS
  SPA1 -. "only 53, 443 to hub; no spoke-to-spoke" .-> HUBA
```

Segmentation is enforced by **separate TGW route tables per tier** with default association disabled
(see `terraform/aws-hub/main.tf`, rule enforced in `policy/hub.rego`).

---

## 3. DNS resolution paths (the part everyone gets wrong)

```mermaid
flowchart TD
  Q["Workload queries name"] --> L{"Local stub / VPC resolver"}
  L -->|"corp.internal"| A["Hub authoritative private zone"]
  L -->|"corp.example.com on-prem zone"| F["Outbound endpoint forwards to on-prem DNS over private link"]
  L -->|"everything else"| R["Hub recursive resolver"]
  R --> BL{"DNS firewall match?"}
  BL -->|"yes: threat intel"| N["NXDOMAIN + alert to SIEM"]
  BL -->|"no"| C{"Cache hit?"}
  C -->|"hit"| ANS["Answer, DNSSEC validated"]
  C -->|"miss"| UP["Recurse to internet, DoT upstream"]
  UP --> ANS
  A --> ANS
  F --> ANS
  ANS --> LOG["Query log to pipeline: who, what, when, verdict"]
  N --> LOG
```

**Failure mode this prevents:** split-horizon drift and forwarding loops. Every zone has exactly one owner
and one authoritative path; the lab Corefile uses the `loop` plugin to detect forwarding cycles.

---

## 4. PKI hierarchy and trust chain

```mermaid
flowchart TD
  ROOT["Root CA G1<br/>EC P-384, 20y<br/>OFFLINE in HSM, 3-of-5 quorum"]
  ROOT -->|"signs, ceremony only"| I1["Issuing CA G1 - Workloads<br/>EC P-256, 5y, online"]
  ROOT -->|"signs, ceremony only"| I2["Issuing CA G1 - Devices"]
  ROOT -->|"signs, ceremony only"| I3["Issuing CA G1 - Code signing<br/>isolated, HSM-backed"]
  I1 --> W1["Service mTLS certs<br/>TTL 24-72h"]
  I1 --> W2["Ingress / load balancer certs<br/>TTL 90d, ACME"]
  I2 --> D1["Laptop / mobile device certs<br/>MDM-delivered"]
  I3 --> CS["Release signing certs<br/>TTL 1y, approval-gated"]
  W1 -.->|"revocation by expiry"| EXP["No CRL dependency on hot path"]
  I1 -.->|"CRL + OCSP"| REV["Responders in both regions"]
```

**Why short-lived:** revocation infrastructure is the usual single point of failure. With 24h certs,
a compromised key is dead by tomorrow without any CRL propagating. Live proof: `make test` rejects
issuance outside `*.corp.internal`.

---

## 5. Workload certificate issuance: sequence

```mermaid
sequenceDiagram
  autonumber
  participant W as Workload in spoke
  participant ATT as Attestation (cloud IAM / SPIFFE)
  participant CA as Issuing CA in hub
  participant POL as Issuance policy
  participant LOG as Log pipeline
  participant P as Peer service
  W->>ATT: Request signed identity document
  ATT-->>W: Identity (account, role, instance)
  W->>CA: CSR + identity document
  CA->>POL: Is this identity allowed this name?
  POL-->>CA: Allow corp.internal subdomain, max 72h, EC only
  CA-->>W: Leaf cert + chain
  CA->>LOG: Audit event (who, name, serial, TTL)
  W->>P: mTLS handshake with leaf cert
  P->>P: Verify chain to Root, check expiry
  P-->>W: Authenticated session
```

---

## 6. Workforce SSO and federation: sequence

```mermaid
sequenceDiagram
  autonumber
  actor U as Employee
  participant APP as Spoke application
  participant IDP as Hub IdP
  participant MFA as Phishing-resistant MFA
  participant HR as HR source of truth
  participant LOG as Log pipeline
  HR->>IDP: Joiner event (SCIM): user, groups, manager
  U->>APP: Open app
  APP-->>U: Redirect to IdP (OIDC auth code + PKCE)
  U->>IDP: Authenticate
  IDP->>MFA: Challenge (FIDO2 / passkey)
  MFA-->>IDP: Assertion
  IDP-->>U: Auth code
  U->>APP: Auth code
  APP->>IDP: Exchange for tokens (back channel)
  IDP-->>APP: ID token + access token, short TTL
  IDP->>LOG: Auth event, risk score, device posture
  Note over HR,IDP: Leaver event revokes sessions within minutes
```

Lab proof: Grafana logs in through Keycloak at `http://localhost:3000`.

---

## 7. Logging pipeline: from event to evidence

```mermaid
flowchart LR
  subgraph SRC["Sources"]
    S1["DNS query logs"]
    S2["CA audit"]
    S3["IdP auth events"]
    S4["Cloud control plane"]
    S5["Spoke app and host logs"]
  end
  AG["Agents: parse, redact PII,<br/>add tenant + classification tags"]
  KAF[("Durable buffer<br/>replicated, 72h")]
  subgraph SINK["Sinks"]
    HOT["SIEM hot tier<br/>90d, detections"]
    WARM["Data lake warm<br/>13 months, hunting"]
    COLD[("WORM archive<br/>7y COMPLIANCE lock<br/>separate account, separate keys")]
  end
  DET["Detections: impossible travel,<br/>CA issuance spike, DNS tunneling"]
  SRC --> AG --> KAF
  KAF --> HOT
  KAF --> WARM
  KAF --> COLD
  HOT --> DET
  DET -->|"page"| SOC["SOC"]
  COLD -.->|"legal hold / audit export"| AUD["Auditors, regulators"]
```

**Tamper-evidence:** the archive account is write-only from the hub and readable only by Audit.
Even an org admin cannot shorten COMPLIANCE-mode retention.

---

## 8. Failure domains and DR

```mermaid
flowchart TB
  subgraph NORMAL["Normal"]
    GS["Global DNS: health-checked<br/>weighted routing"] --> PA["Region A active"]
    GS --> PB["Region B active-active"]
  end
  FAIL{{"Region A loss"}}
  PA -.-> FAIL
  FAIL --> D1["DNS: resolvers in B already serve all spokes, TTL 60s on service records"]
  FAIL --> D2["PKI: Issuing CA B has own key,<br/>both chain to same Root: zero re-trust"]
  FAIL --> D3["Identity: DB multi-region, session store replicated,<br/>RPO under 1 min"]
  FAIL --> D4["Logging: collectors buffer locally 4h,<br/>replay on recovery"]
  D1 --> RTO["Target RTO under 15 min, RPO under 1 min<br/>Quarterly game day: see runbooks"]
  D2 --> RTO
  D3 --> RTO
  D4 --> RTO
```

| Service | Tier | RTO | RPO | Blast radius if lost |
|---|---|---|---|---|
| DNS | 0 | 5 min | 0 | Everything |
| Identity | 0 | 15 min | 1 min | All human access, new sessions only (existing tokens live) |
| PKI issuance | 1 | 30 min | 0 | New certs only; existing valid until expiry (so TTL is your outage budget) |
| Logging | 1 | 4 h | 0 (buffered) | Visibility, not availability |
