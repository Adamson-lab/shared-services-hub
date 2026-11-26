#!/bin/sh
# Two-tier PKI: Root CA (offline in prod) -> Issuing CA -> short-lived workload certs.
set -eu
apk add --no-cache jq >/dev/null
export VAULT_ADDR="${VAULT_ADDR:-http://vault:8200}" VAULT_TOKEN=root
ROOT_CN="${ROOT_CN:-Corp Lab Root CA}"
ISSUING_CN="${ISSUING_CN:-Corp Lab Issuing CA G1}"
LEAF_CN="${LEAF_CN:-app.corp.internal}"
until vault status >/dev/null 2>&1; do sleep 1; done

# Audit trail to stdout so the logging pipeline ships it (NIST AU-2/AU-12).
vault audit enable file file_path=stdout >/dev/null 2>&1 || true

# --- Root tier ---
vault secrets enable -path=pki pki
vault secrets tune -max-lease-ttl=87600h pki
vault write -field=certificate pki/root/generate/internal \
  common_name="$ROOT_CN" ttl=87600h key_type=ec key_bits=384 > /certs/root.crt

# --- Issuing tier ---
vault secrets enable -path=pki_int pki
vault secrets tune -max-lease-ttl=43800h pki_int
vault write -field=csr pki_int/intermediate/generate/internal \
  common_name="$ISSUING_CN" key_type=ec key_bits=256 > /tmp/int.csr
vault write -field=certificate pki/root/sign-intermediate csr=@/tmp/int.csr \
  format=pem_bundle ttl=43800h > /tmp/int.pem
vault write pki_int/intermediate/set-signed certificate=@/tmp/int.pem
vault write pki_int/config/urls \
  issuing_certificates="http://vault.corp.internal:8200/v1/pki_int/ca" \
  crl_distribution_points="http://vault.corp.internal:8200/v1/pki_int/crl"

# Policy: only *.corp.internal, EC keys, 72h max. Short life = revocation by expiry.
vault write pki_int/roles/spoke-workloads \
  allowed_domains="corp.internal" allow_subdomains=true \
  max_ttl=72h key_type=ec key_bits=256

# Salesforce JWT-bearer requires RSA; dedicated role, short-lived, same trust chain.
vault write pki_int/roles/salesforce-integration \
  allowed_domains="corp.internal" allow_subdomains=true max_ttl=72h key_type=rsa key_bits=2048

vault write -format=json pki_int/issue/spoke-workloads \
  common_name="$LEAF_CN" ttl=24h > /tmp/issue.json
jq -r '.data.certificate' /tmp/issue.json >  /certs/tls.crt
jq -r '.data.issuing_ca'  /tmp/issue.json >> /certs/tls.crt
jq -r '.data.private_key' /tmp/issue.json >  /certs/tls.key
{ cat /tmp/int.pem; echo; cat /certs/root.crt; echo; } > /certs/chain.pem
chmod 644 /certs/*
echo "PKI ready: root + issuing CA + app.corp.internal cert issued"
