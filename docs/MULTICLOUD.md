# Multi-cloud and sovereign architecture

Nine platforms, **one operating model**: a global control plane, one **cloud hub per platform**, and one
**sovereign boundary** for mainland China. Live proof in the lab: `make up-multicloud && make test-multicloud`.

## 1. Global topology: hub of hubs

```mermaid
flowchart TB
  subgraph GLOBAL["GLOBAL CONTROL PLANE - policy, trust anchors, evidence"]
    ROOTG["Global Root CA<br/>offline HSM ceremony"]
    IDPG["Enterprise IdP<br/>single source of workforce identity"]
    LAKE[("Global log lake<br/>WORM, metadata and alerts")]
    POL["Policy as code<br/>OPA in CI, same rules every cloud"]
  end

  subgraph WEST["GLOBAL CLOUD HUBS"]
    AWS["AWS hub<br/>TGW, Route 53 Resolver, ACM PCA"]
    AZ["Azure hub<br/>vWAN, DNS Resolver, Key Vault HSM"]
    GCP["GCP hub<br/>NCC, Cloud DNS, CA Service"]
    OCI["OCI hub<br/>DRG, DNS resolver, Certificates"]
    IBM["IBM Cloud hub<br/>Transit GW, DNS Svcs, Secrets Mgr CA"]
  end

  subgraph SAAS["SAAS SPOKES"]
    SF["Salesforce<br/>SSO, SCIM, Event Monitoring"]
  end

  subgraph CN["SOVEREIGN BOUNDARY: mainland China - own root, own logs, own keys"]
    ROOTC["CN Root CA"]
    ALI["Alibaba hub<br/>CEN, PrivateZone, SLS"]
    TEN["Tencent hub<br/>CCN, Private DNS, CLS"]
    HW["Huawei hub<br/>Enterprise Router, DNS, LTS, CCM CA"]
    IDPC["In-China IdP<br/>federated, not shared"]
  end

  ROOTG -->|"signs issuing CAs"| AWS
  ROOTG -->|"signs issuing CAs"| AZ
  ROOTG -->|"signs issuing CAs"| GCP
  ROOTG -->|"signs issuing CAs"| OCI
  ROOTG -->|"signs issuing CAs"| IBM
  ROOTC -->|"signs issuing CAs"| ALI
  ROOTC --> TEN
  ROOTC --> HW
  IDPG -->|"OIDC / SAML federation"| AWS
  IDPG --> AZ
  IDPG --> GCP
  IDPG --> OCI
  IDPG --> IBM
  IDPG -->|"SAML + SCIM"| SF
  IDPG -.->|"federation, attribute-minimized"| IDPC
  IDPC --> ALI
  IDPC --> TEN
  IDPC --> HW
  AWS & AZ & GCP & OCI & IBM -->|"logs"| LAKE
  SF -->|"Event Monitoring via JWT cert"| LAKE
  CN -.->|"alerts and metadata only, per data-export review"| LAKE
  POL -.-> WEST
  POL -.-> CN
```

**Why two roots:** Chinese regulation (Data Security Law, PIPL, MLPS 2.0) and operational reality mean the
China estate must be operable and auditable on its own. A shared root would make a global incident a China
incident and vice versa. The two roots are **federated by explicit trust bundle**, a deliberate, logged decision,
not by default. The lab proves it (below).

## 2. Cross-cloud DNS delegation

```mermaid
sequenceDiagram
  autonumber
  participant W as Workload in Cloud A
  participant HA as Hub DNS A (owns corp.internal)
  participant HB as Hub DNS B (owns cn.corp.internal)
  participant LOG as Log pipeline
  W->>HA: app.cn.corp.internal?
  Note over HA: Longest-match zone: cn.corp.internal is delegated, not hosted here
  HA->>HB: Forward over private backbone (TGW / CEN / DRG / CCN)
  HB-->>HA: A 172.30.1.40 (authoritative)
  HA-->>W: Answer (cached, TTL 30s)
  HA->>LOG: Query log: who, name, verdict
  HB->>LOG: Query log in sovereign store
```

Rule: **one authoritative owner per zone**; neighbours forward, never copy.
The lab Corefiles implement exactly this; `multicloud-test.sh` asserts both directions.

## 3. Trust-domain separation and federation (live-tested)

```mermaid
flowchart LR
  subgraph TD1["Trust domain: GLOBAL"]
    R1["Global Root"] --> I1["Issuing G1"] --> L1["pay.corp.internal"]
  end
  subgraph TD2["Trust domain: CN SOVEREIGN"]
    R2["CN Root"] --> I2["CN Issuing G1"] --> L2["pay.cn.corp.internal"]
  end
  L2 -.->|"verify with Global root only"| X1["REJECT"]
  L1 -.->|"verify with CN root only"| X2["REJECT"]
  B["Federated trust bundle<br/>Global Root + CN Root<br/>distributed ONLY to named cross-boundary services"]
  L1 --> B
  L2 --> B
  B --> OK["ACCEPT both"]
```

Tests: `CN cert is REJECTED by hub root alone`, `federated bundle trusts BOTH`.

## 4. Workforce identity: one IdP, native federation per platform

```mermaid
flowchart TD
  HR["HR system"] -->|"SCIM joiner/mover/leaver"| IDP["Enterprise IdP<br/>FIDO2 MFA, device posture"]
  IDP --> A1["AWS IAM Identity Center"]
  IDP --> A2["Entra ID, Conditional Access"]
  IDP --> A3["GCP Workforce Identity Federation"]
  IDP --> A4["OCI Identity Domains"]
  IDP --> A5["IBM IAM via access groups, App ID"]
  IDP --> A6["Salesforce SAML SSO + SCIM"]
  IDP -.-> CNIDP["In-China IdP"]
  CNIDP --> A7["Alibaba RAM SAML provider"]
  CNIDP --> A8["Tencent CAM SAML provider"]
  CNIDP --> A9["Huawei IAM SAML provider"]
```

No long-lived cloud user keys anywhere. Group-to-role mapping is the only per-cloud logic.

## 5. Evidence flow with data-sovereignty gate

```mermaid
flowchart LR
  subgraph G["Global clouds"]
    G1["AWS, Azure, GCP, OCI, IBM logs"]
  end
  subgraph C["China boundary"]
    C1["Alibaba SLS"] --> CS[("In-region store")]
    C2["Tencent CLS"] --> CS
    C3["Huawei LTS"] --> CS
    CS --> GATE{"Export gate<br/>legal-reviewed schema"}
  end
  G1 --> GL[("Global WORM lake")]
  GATE -->|"detections, counts, hashes"| GL
  GATE -.->|"raw PII or important data: blocked"| BLOCK["Stays in region"]
  SF["Salesforce events"] --> GL
  GL --> SOC["Global SOC"]
  CS --> CSOC["China SOC or approved MSSP"]
```

## 6. Capability matrix (honest)

| Capability | AWS | Azure | GCP | OCI | IBM | Alibaba | Tencent | Huawei |
|---|---|---|---|---|---|---|---|---|
| Hub network | TGW | vWAN | NCC | DRG | Transit GW | CEN | CCN | Enterprise Router |
| Hybrid DNS forwarding | Resolver endpoints | DNS Private Resolver | Forwarding zones | Resolver endpoints | Custom resolver | PrivateZone endpoint | **Console/API** | DNS endpoint + rule |
| DNS firewall | Resolver DNS Firewall | Firewall DNS proxy + TI | Response policy | Network Firewall (not in TF) | Not native | Not native | Not native | Not native |
| Managed private CA | ACM PCA | **None (CA on VM + HSM key)** | CA Service | Certificates svc | Secrets Manager | **None (CA on ECS + KMS HSM)** | **None (CA on CVM + KMS)** | CCM Private CA |
| HSM-backed key | KMS/CloudHSM | Key Vault Premium | Cloud HSM | Vault HSM | Key Protect/HPCS | KMS HSM | KMS | DEW |
| WORM archive in IaC | Object Lock | Immutability policy | Retention policy + lock | Retention rules (verify) | COS retention | **ossutil/API** | **Out-of-band** | **Out-of-band** |
| Workforce federation | Identity Center | Entra | Workforce pool | Identity Domains | Access groups/App ID | RAM SAML | CAM SAML | IAM SAML |

**Bold = real platform gap handled by a documented workaround.** We would rather show you the gaps than hide them in a slide.
Gaps matter more in regulated settings; a gap you named has an owner, one you hid has an incident.

## 7. Operating the China boundary: checklist

1. Entity and ICP/MLPS 2.0 filing owner named (legal, not IT).
2. Data classification: what is "important data" per DSL; export gate schema reviewed by counsel.
3. Cross-border link is a **licensed carrier circuit**, not an ad-hoc VPN.
4. CN root ceremony performed in-country with local witnesses; keys never leave.
5. In-China SOC or approved MSSP has read access to the in-region store; global SOC receives gated exports only.
6. Quarterly review of the federated trust bundle membership.
