#!/usr/bin/env bash
# End-to-end proof that all four hub services work together. Exit non-zero on any failure.
set -uo pipefail
pass=0; fail=0
check() { if eval "$2" >/dev/null 2>&1; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
CERTS=$(mktemp -d)
docker run --rm -v ssh-lab_certs:/c -v "$CERTS":/o alpine sh -c 'cp /c/* /o/'

echo "== DNS =="
check "authoritative record app.corp.internal -> 172.30.0.40" \
  "dig +short @127.0.0.1 -p 1053 app.corp.internal | grep -q 172.30.0.40"
check "DNS firewall sinkholes malware.test (NXDOMAIN)" \
  "dig @127.0.0.1 -p 1053 evil.malware.test | grep -q NXDOMAIN"
check "recursive resolution of public name" \
  "dig +short @127.0.0.1 -p 1053 example.com | grep -qE '^[0-9]'"

echo "== PKI =="
check "issuing CA chains to root" \
  "openssl verify -CAfile $CERTS/root.crt $CERTS/chain.pem || openssl verify -CAfile $CERTS/root.crt -untrusted $CERTS/chain.pem $CERTS/tls.crt"
check "spoke serves TLS1.3 cert validated by hub root" \
  "curl -sf --cacert $CERTS/root.crt --resolve app.corp.internal:8443:127.0.0.1 https://app.corp.internal:8443/"
LEAF=$(curl -s -H 'X-Vault-Token: root' -d '{"common_name":"svc-payments.corp.internal","ttl":"1h"}' http://127.0.0.1:8200/v1/pki_int/issue/spoke-workloads)
echo "$LEAF" | jq -r .data.certificate > "$CERTS/c.crt"; echo "$LEAF" | jq -r .data.private_key > "$CERTS/c.key"
check "mTLS: workload cert accepted (client_verify=SUCCESS)" \
  "curl -s --cacert $CERTS/root.crt --cert $CERTS/c.crt --key $CERTS/c.key --resolve app.corp.internal:8443:127.0.0.1 https://app.corp.internal:8443/ | grep -q SUCCESS"
check "policy: Vault refuses cert outside corp.internal" \
  "! curl -sf -H 'X-Vault-Token: root' -d '{\"common_name\":\"evil.example.com\"}' http://127.0.0.1:8200/v1/pki_int/issue/spoke-workloads"

echo "== IDENTITY =="
TOKEN=$(curl -s -d client_id=spoke-app -d grant_type=password -d username=alice -d password=alice-pass \
  http://127.0.0.1:8081/realms/corp/protocol/openid-connect/token | jq -r .access_token)
check "OIDC login issues JWT for alice" "[ -n '$TOKEN' ] && [ '$TOKEN' != null ]"
check "JWT carries issuer corp realm" \
  "echo '$TOKEN' | cut -d. -f2 | tr '_-' '/+' | base64 -d 2>/dev/null | grep -q realms/corp"
check "bad password rejected" \
  "! curl -sf -d client_id=spoke-app -d grant_type=password -d username=alice -d password=wrong http://127.0.0.1:8081/realms/corp/protocol/openid-connect/token"

echo "== LOGGING =="
sleep 5
q() { curl -sG http://127.0.0.1:3100/loki/api/v1/query_range --data-urlencode "query=$1" --data-urlencode "limit=5" | jq -e '.data.result|length>0'; }
check "DNS query logs reached Loki" "q '{service=\"dns\"}'"
check "Vault audit logs reached Loki" "q '{service=\"vault\"} |= \"request\"'"
check "Keycloak logs reached Loki" "q '{service=\"keycloak\"}'"

echo; echo "passed=$pass failed=$fail"; [ "$fail" -eq 0 ]
