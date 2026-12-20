"""Gives the Grafana MCP server its own Grafana identity: the service account
"ai-assistant" with the Viewer role, and a token for it in the Secret
ai/grafana-mcp-token (key "token"), which values/grafana-mcp.yaml mounts.

Run by the grafana-mcp-token Job (grafana-mcp-token.yaml) on every sync of
the ai-config component. Idempotent: if the Secret holds a token Grafana still
accepts, nothing changes. Otherwise (first run, or Grafana's database was
reset) the account's old tokens are deleted and a new one is written.

Standard library only, so the Job needs nothing but a Python image.
"""
import base64
import json
import os
import ssl
import sys
import time
import urllib.error
import urllib.request

GRAFANA = os.environ.get("GRAFANA_URL", "http://kube-prometheus-stack-grafana.monitoring.svc")
ACCOUNT = os.environ.get("ACCOUNT_NAME", "ai-assistant")
NAMESPACE = os.environ.get("SECRET_NAMESPACE", "ai")
SECRET = os.environ.get("SECRET_NAME", "grafana-mcp-token")
ADMIN = base64.b64encode(
    f"{os.environ['GRAFANA_ADMIN_USER']}:{os.environ['GRAFANA_ADMIN_PASSWORD']}".encode()
).decode()

SA_DIR = os.environ.get("SA_DIR", "/var/run/secrets/kubernetes.io/serviceaccount")
K8S = os.environ.get("KUBERNETES_API", "https://kubernetes.default.svc")
K8S_CTX = ssl.create_default_context(cafile=f"{SA_DIR}/ca.crt") if K8S.startswith("https:") else None


def call(method, url, headers, body=None, context=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method, headers={"Content-Type": "application/json", **headers})
    try:
        with urllib.request.urlopen(req, timeout=15, context=context) as resp:
            raw = resp.read()
            return resp.status, json.loads(raw) if raw else None
    except urllib.error.HTTPError as e:
        raw = e.read()
        try:
            return e.code, json.loads(raw)
        except ValueError:
            return e.code, raw.decode("utf-8", "replace")


def grafana(method, path, body=None, token=None):
    auth = f"Bearer {token}" if token else f"Basic {ADMIN}"
    return call(method, GRAFANA + path, {"Authorization": auth}, body)


def kube(method, path, body=None):
    with open(f"{SA_DIR}/token") as f:
        token = f.read().strip()
    return call(method, K8S + path, {"Authorization": f"Bearer {token}"}, body, K8S_CTX)


def ok(status, what, payload):
    if status >= 300:
        sys.exit(f"{what}: HTTP {status}: {payload}")
    return payload


# Grafana starts after this Job on a new cluster: wait for it (10 minutes),
# then let the Job retry.
for _ in range(120):
    try:
        if grafana("GET", "/api/health")[0] == 200:
            break
    except OSError:
        pass
    time.sleep(5)
else:
    sys.exit("Grafana not reachable yet")

# The service account, created once, and kept at Viewer whatever someone
# changed it to in the UI.
status, found = grafana("GET", f"/api/serviceaccounts/search?query={ACCOUNT}")
found = ok(status, "search service accounts", found)
account = next((a for a in found.get("serviceAccounts", []) if a["name"] == ACCOUNT), None)
if account is None:
    status, account = grafana("POST", "/api/serviceaccounts", {"name": ACCOUNT, "role": "Viewer", "isDisabled": False})
    account = ok(status, "create service account", account)
    print(f"created service account {ACCOUNT} (id {account['id']}) as Viewer")
elif account.get("role") != "Viewer" or account.get("isDisabled"):
    status, patched = grafana("PATCH", f"/api/serviceaccounts/{account['id']}", {"role": "Viewer", "isDisabled": False})
    ok(status, "reset service account", patched)
    print(f"reset service account {ACCOUNT} to Viewer")
account_id = account["id"]

# Is the token in the Secret still good?
status, secret = kube("GET", f"/api/v1/namespaces/{NAMESPACE}/secrets/{SECRET}")
if status == 200:
    current = base64.b64decode(secret.get("data", {}).get("token", "")).decode()
    if current and grafana("GET", "/api/search?limit=1", token=current)[0] == 200:
        print("token in the Secret still works, nothing to do")
        sys.exit(0)
elif status != 404:
    sys.exit(f"read Secret {NAMESPACE}/{SECRET}: HTTP {status}: {secret}")

# New token. Old ones are deleted, so there is only ever one in use.
status, tokens = grafana("GET", f"/api/serviceaccounts/{account_id}/tokens")
for t in ok(status, "list tokens", tokens) or []:
    grafana("DELETE", f"/api/serviceaccounts/{account_id}/tokens/{t['id']}")
status, created = grafana("POST", f"/api/serviceaccounts/{account_id}/tokens", {"name": f"mcp-{int(time.time())}"})
key = ok(status, "create token", created)["key"]

manifest = {
    "apiVersion": "v1",
    "kind": "Secret",
    "metadata": {
        "name": SECRET,
        "namespace": NAMESPACE,
        "labels": {"app.kubernetes.io/managed-by": "grafana-mcp-token-job"},
    },
    "type": "Opaque",
    "data": {"token": base64.b64encode(key.encode()).decode()},
}
status, resp = kube("PUT", f"/api/v1/namespaces/{NAMESPACE}/secrets/{SECRET}", manifest)
if status == 404:
    status, resp = kube("POST", f"/api/v1/namespaces/{NAMESPACE}/secrets", manifest)
ok(status, f"write Secret {NAMESPACE}/{SECRET}", resp)
print(f"wrote a new token for {ACCOUNT} to {NAMESPACE}/{SECRET}")
