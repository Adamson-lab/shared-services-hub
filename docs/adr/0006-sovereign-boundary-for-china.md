# ADR-0006: Separate sovereign trust, log and key domain for mainland China
**Status:** Accepted
**Context:** DSL, PIPL and MLPS 2.0 constrain data export and require locally operable controls. A shared root/log store couples incident blast radius and creates export exposure.
**Decision:** China estate (Alibaba, Tencent, Huawei) gets its own root, issuing CAs, KMS keys, in-region log store and IdP federation. Interop is by explicit trust bundle and a legal-reviewed export gate (diagrams 3 and 5 in docs/MULTICLOUD.md).
**Consequences:** + Regulatory defensibility, bounded blast radius. - Duplicated operations; mitigated by identical Terraform shape and CI policy. Not legal advice: counsel must validate for your entity.
