#!/usr/bin/env python3
"""Talk to an MCP server over Streamable HTTP the way an MCP client does:
initialize, then one request. Standard library only, so it runs inside the
Open WebUI pod (CI pipes it in with kubectl exec, so the call comes from where
the NetworkPolicies allow it).

    mcp-call.py URL tools/list
    mcp-call.py URL tools/call '{"name": "pods_list_in_namespace", "arguments": {"namespace": "ai"}}'

Bearer token, if the server wants one: MCP_TOKEN in the environment.
Prints the JSON-RPC result, or exits 1 with the error.
"""
import json
import os
import sys
import urllib.error
import urllib.request


def post(url, payload, session=None):
    headers = {
        "Content-Type": "application/json",
        "Accept": "application/json, text/event-stream",
        "MCP-Protocol-Version": "2025-06-18",
    }
    if os.environ.get("MCP_TOKEN"):
        headers["Authorization"] = "Bearer " + os.environ["MCP_TOKEN"]
    if session:
        headers["Mcp-Session-Id"] = session
    req = urllib.request.Request(url, data=json.dumps(payload).encode(), headers=headers, method="POST")
    with urllib.request.urlopen(req, timeout=30) as resp:
        body = resp.read().decode()
        session = resp.headers.get("Mcp-Session-Id") or session
        ctype = resp.headers.get("Content-Type", "")
    if not body.strip():
        return None, session
    if ctype.startswith("text/event-stream"):
        # The answer is the data of the event carrying our id.
        for line in body.splitlines():
            if line.startswith("data:"):
                msg = json.loads(line[5:].strip())
                if msg.get("id") == payload.get("id"):
                    return msg, session
        sys.exit(f"no response with id {payload.get('id')} in the event stream:\n{body}")
    return json.loads(body), session


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    url, method = sys.argv[1], sys.argv[2]
    params = json.loads(sys.argv[3]) if len(sys.argv) > 3 else {}
    try:
        init, session = post(url, {
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": {"protocolVersion": "2025-06-18", "capabilities": {},
                       "clientInfo": {"name": "platform-ci", "version": "1"}},
        })
        if not init or "error" in init:
            sys.exit(f"initialize failed: {init}")
        post(url, {"jsonrpc": "2.0", "method": "notifications/initialized"}, session)
        resp, _ = post(url, {"jsonrpc": "2.0", "id": 2, "method": method, "params": params}, session)
    except urllib.error.HTTPError as e:
        sys.exit(f"HTTP {e.code}: {e.read().decode('utf-8', 'replace')}")
    if "error" in resp:
        sys.exit(f"{method} failed: {resp['error']}")
    print(json.dumps(resp["result"]))


if __name__ == "__main__":
    main()
