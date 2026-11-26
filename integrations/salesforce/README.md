# Salesforce integration

Salesforce is SaaS, so there is no network hub to build. The hub's job is **identity, trust, and evidence**:

| Hub service | Salesforce mechanism | How |
|---|---|---|
| Identity | SAML 2.0 SSO (My Domain) + SCIM provisioning | Hub IdP is the SAML IdP; enforce "SSO only", disable password login for all but 2 break-glass users |
| PKI | Connected App with **JWT Bearer** flow; cert from hub PKI | `pki_int/issue/salesforce-integration` (RSA 2048, 72h). Upload cert to the Connected App. No client secrets. |
| PKI (inbound) | Mutual TLS for API callers | Upload hub Issuing CA chain to Salesforce Certificate and Key Management |
| Logging | **Event Monitoring** (EventLogFile), Real-Time Event Monitoring, Shield | `pull_event_logs.py` -> Vector -> central store (live in lab) |
| Network | **Private Connect** (AWS) / IP allow-listing for others | Allow only hub egress IPs on the Connected App |
| DNS | My Domain + custom domain CNAME | Hub DNS owns the vanity record, one owner |

## Run it (no Salesforce org needed)

```bash
make up-multicloud
python3 integrations/salesforce/pull_event_logs.py --sample --vector-url http://127.0.0.1:8686
# Grafana -> Explore -> Loki:  {service="salesforce"} |= "LOGIN_ERROR"
```

## Against a real org

```bash
pip install "PyJWT[crypto]"
# cert from hub PKI (RSA role); upload tls.crt to the Connected App, keep tls.key on the runner
./pull_event_logs.py --client-id <ConnectedApp consumer key> --username svc-hub@corp.example \
   --key tls.key --event-type Login --vector-url http://vector:8686
```

## Detections worth building first
Login from new country within 1h of prior login elsewhere; bulk `ReportExport`/`Api` spikes by one user;
disabled MFA or SSO-bypass logins; Connected App with newly added OAuth scopes.

## Limits
The script is written to Salesforce's documented REST and OAuth behaviour but is **untested against a live org**
(sample mode is tested through the pipeline). EventLogFile availability depends on your Event Monitoring licence;
hourly logs and real-time streaming need additional entitlements.
