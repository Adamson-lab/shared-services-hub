#!/usr/bin/env python3
"""Salesforce -> hub log pipeline.

Authenticates with the OAuth 2.0 JWT Bearer flow using a certificate issued by the HUB PKI
(no client secret ever stored), pulls EventLogFile (Event Monitoring) records and forwards them as JSON lines
to the hub log pipeline (Vector http_server source).

Salesforce JWT bearer supports RSA only (RS256), so the hub uses a dedicated RSA role
(`salesforce-integration`) instead of the default EC role.

  pip install "PyJWT[crypto]"
  ./pull_event_logs.py --sample --vector-url http://127.0.0.1:8686        # no org needed
  ./pull_event_logs.py --login-url https://login.salesforce.com --client-id <consumer key> \
      --username svc-hub@corp.example --key tls.key --event-type Login --vector-url http://vector:8686
"""
import argparse, csv, io, json, sys, time, urllib.parse, urllib.request

SAMPLE = [
    {"EVENT_TYPE": "Login", "USER_NAME": "alice@corp.example", "SOURCE_IP": "203.0.113.7",
     "LOGIN_STATUS": "LOGIN_NO_ERROR", "TIMESTAMP": "2026-11-26T09:00:00Z", "auth": "salesforce-sso"},
    {"EVENT_TYPE": "Login", "USER_NAME": "mallory@corp.example", "SOURCE_IP": "198.51.100.9",
     "LOGIN_STATUS": "LOGIN_ERROR_INVALID_PASSWORD", "TIMESTAMP": "2026-11-26T09:01:00Z", "auth": "salesforce-sso"},
]


def http(url, data=None, headers=None):
    req = urllib.request.Request(url, data=data, headers=headers or {})
    with urllib.request.urlopen(req, timeout=30) as r:
        return r.read()


def get_token(login_url, client_id, username, key_path):
    import jwt  # PyJWT
    claims = {"iss": client_id, "sub": username, "aud": login_url, "exp": int(time.time()) + 180}
    assertion = jwt.encode(claims, open(key_path).read(), algorithm="RS256")
    body = urllib.parse.urlencode({
        "grant_type": "urn:ietf:params:oauth:grant-type:jwt-bearer", "assertion": assertion}).encode()
    resp = json.loads(http(login_url + "/services/oauth2/token", body))
    return resp["access_token"], resp["instance_url"]


def event_rows(token, instance, event_type):
    h = {"Authorization": "Bearer " + token}
    q = urllib.parse.quote(f"SELECT Id,LogFile,EventType FROM EventLogFile WHERE EventType='{event_type}' "
                           "ORDER BY LogDate DESC LIMIT 1")
    recs = json.loads(http(f"{instance}/services/data/v60.0/query?q={q}", headers=h))["records"]
    for rec in recs:
        csv_text = http(instance + rec["LogFile"], headers=h).decode()
        for row in csv.DictReader(io.StringIO(csv_text)):
            yield row


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--sample", action="store_true", help="emit canned events (pipeline test, no org needed)")
    p.add_argument("--login-url", default="https://login.salesforce.com")
    p.add_argument("--client-id"); p.add_argument("--username"); p.add_argument("--key")
    p.add_argument("--event-type", default="Login")
    p.add_argument("--vector-url", help="POST newline-delimited JSON here; default prints to stdout")
    a = p.parse_args()

    rows = SAMPLE if a.sample else event_rows(*get_token(a.login_url, a.client_id, a.username, a.key), a.event_type)
    payload = "\n".join(json.dumps({**r, "source": "salesforce"}) for r in rows) + "\n"
    if a.vector_url:
        http(a.vector_url, payload.encode(), {"Content-Type": "application/x-ndjson"})
        print(f"sent {payload.count(chr(10))} events to {a.vector_url}")
    else:
        sys.stdout.write(payload)


if __name__ == "__main__":
    main()
