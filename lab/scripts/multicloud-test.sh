#!/usr/bin/env bash
# Proves cross-cloud federation: DNS delegation both ways, SEPARATE trust domains, explicit trust-bundle federation,
# and a SaaS (Salesforce-shaped) event feed landing in the central log store.
set -uo pipefail
pass=0; fail=0
check() { if eval "$2" >/dev/null 2>&1; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
D=$(mktemp -d)
docker run --rm -v ssh-lab_certs:/h -v ssh-lab_certs-cn:/c -v "$D":/o alpine sh -c 'cp /h/root.crt /o/hub-root.crt; cp /c/root.crt /o/cn-root.crt'
issue() { curl -s -H 'X-Vault-Token: root' -d "{\"common_name\":\"$2\",\"ttl\":\"1h\"}" "http://127.0.0.1:$1/v1/pki_int/issue/spoke-workloads"; }
issue 8201 pay.cn.corp.internal > "$D/cn.json"
jq -r .data.certificate "$D/cn.json" > "$D/cn-leaf.pem"; jq -r .data.issuing_ca "$D/cn.json" > "$D/cn-int.pem"
issue 8200 pay.corp.internal > "$D/hub.json"
jq -r .data.certificate "$D/hub.json" > "$D/hub-leaf.pem"; jq -r .data.issuing_ca "$D/hub.json" > "$D/hub-int.pem"
{ cat "$D/hub-root.crt"; echo; cat "$D/cn-root.crt"; echo; } > "$D/bundle.pem"

echo "== DNS federation =="
check "hub resolves cn.corp.internal via delegation to cloud B" "dig +short @127.0.0.1 -p 1053 app.cn.corp.internal | grep -q 172.30.1.40"
check "cloud B resolves corp.internal via delegation to hub"   "dig +short @127.0.0.1 -p 1153 app.corp.internal | grep -q 172.30.0.40"
check "no zone duplication: hub answers cn names ONLY by forwarding" "! grep -q 'cn' lab/dns/corp.internal.zone"

echo "== Trust-domain separation =="
check "CN cert verifies against CN root" "openssl verify -CAfile $D/cn-root.crt -untrusted $D/cn-int.pem $D/cn-leaf.pem"
check "CN cert is REJECTED by hub root alone (separate trust domain)" "! openssl verify -CAfile $D/hub-root.crt -untrusted $D/cn-int.pem $D/cn-leaf.pem"
check "hub cert is REJECTED by CN root alone" "! openssl verify -CAfile $D/cn-root.crt -untrusted $D/hub-int.pem $D/hub-leaf.pem"
check "federated bundle trusts BOTH (explicit, auditable decision)" \
  "openssl verify -CAfile $D/bundle.pem -untrusted $D/cn-int.pem $D/cn-leaf.pem && openssl verify -CAfile $D/bundle.pem -untrusted $D/hub-int.pem $D/hub-leaf.pem"

echo "== SaaS feed (Salesforce-shaped) =="
check "event push accepted by pipeline" "python3 integrations/salesforce/pull_event_logs.py --sample --vector-url http://127.0.0.1:8686"
sleep 6
check "Salesforce login events queryable in central store" \
  "curl -sG http://127.0.0.1:3100/loki/api/v1/query_range --data-urlencode 'query={service=\"salesforce\"} |= \"LOGIN_ERROR\"' | jq -e '.data.result|length>0'"
check "CN vault audit logs also flowing" \
  "curl -sG http://127.0.0.1:3100/loki/api/v1/query_range --data-urlencode 'query={service=\"vault-cn\"}' | jq -e '.data.result|length>0'"
echo; echo "passed=$pass failed=$fail"; [ "$fail" -eq 0 ]
