# AI assistant (add-on)

A chat assistant for the people who run and use the platform. You ask it
"why is demo-app's canary failing?" or "what changed in the error rate since
14:00?", and the model answers by calling tools that read the cluster and
Grafana, instead of guessing. It runs as an opt-in add-on, like Rancher.

What it is made of:

| Piece | What it does | Where |
|---|---|---|
| [Open WebUI](https://github.com/open-webui/open-webui) | The chat UI at http://chat.localhost. Logs in with Keycloak; your group decides your role. Talks to the model and calls the MCP servers for it | `values/open-webui.yaml`, chart `open-webui` 19.3.0 (Open WebUI 0.14.3) |
| [Kubernetes MCP server](https://github.com/containers/kubernetes-mcp-server) | Pods, logs, events, workloads, ArgoCD apps, rollouts, policy reports. Read-only, and can't see Secrets | `base/ai/kubernetes-mcp/` (v0.2.0) |
| [Grafana MCP server](https://github.com/grafana/mcp-grafana) | Dashboards, PromQL, LogQL, alert rules, as a Grafana Viewer with the write tools removed | `values/grafana-mcp.yaml`, chart `grafana-mcp` 0.47.0 (mcp-grafana 2.10.0) |
| [Outline](https://www.getoutline.com) (optional) | The team's documentation, through Outline's own MCP endpoint. Off until you give it a URL and a key | `base/ai/config/open-webui-env.yaml` |

The reasoning behind the guard rails (read-only by default, a human approves
every change, every tool call logged, and no patient data sent to a hosted
model) is ADR-0011 in the
[platform-engineering-handbook](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0011-ai-assistant-guardrails.md).

- [What it looks like](#what-it-looks-like)
- [Turning it on](#turning-it-on)
- [Logging in](#logging-in)
- [Connecting a model](#connecting-a-model)
- [What it can reach, and what it can't](#what-it-can-reach-and-what-it-cant)
- [Connecting Outline](#connecting-outline)
- [Adding another MCP server](#adding-another-mcp-server)
- [The audit trail](#the-audit-trail)
- [Staging and prod](#staging-and-prod)
- [CI](#ci)
- [Known limits](#known-limits)
- [Troubleshooting](#troubleshooting)

## What it looks like

From a dev cluster on an overloaded laptop, with Claude Opus 5.5 as the
model (Anthropic, through `llm-base-url`).

**"Are any pods in the cluster not running or restarting often?"** The model
lists the pods and their events through the Kubernetes server, tries the
node's stats and is refused (the ClusterRole leaves out `nodes/proxy`), so it
goes to Prometheus through the Grafana server instead. It finds the real
cause, a CPU-starved node, behind a dozen pods that looked broken one by one,
and says what it couldn't confirm.

![The assistant tracing a dozen restarting pods to one CPU-starved node, using the Kubernetes and Grafana MCP servers](images/ai-assistant-cluster-health.png)

**"Using Prometheus, what are the top 5 pods by memory, and how close is the
node to its limit?"** Six PromQL queries through the Grafana server, read as
a Grafana Viewer: memory use is fine, but the limits add up to 121% of the
node.

![The assistant answering a memory question with PromQL through the Grafana MCP server](images/ai-assistant-memory.png)

Both answers come from read-only tools: the assistant can say what to do
(lower the load, reserve memory for the system) but can't do it. A change
still goes through a pull request.

## Turning it on

```bash
AI=1 scripts/kind-up.sh                 # full profile + the assistant
PROFILE=lite AI=1 scripts/kind-up.sh    # lite profile + the assistant (what CI runs)
scripts/wait-for-apps.sh
```

`AI=1` labels the cluster `addons.platform.charlmex.io/ai=true`, and the
ApplicationSet turns on the four components with `addon: ai` in
`platform/values.yaml`:

| Component | Wave | What |
|---|---|---|
| `ai-config` | 1 | the `ai` namespace, Open WebUI's secrets and MCP server list, NetworkPolicies, Grafana's Viewer service account, the route |
| `kubernetes-mcp` | 2 | the Kubernetes MCP server and its ClusterRole |
| `grafana-mcp` | 2 | the Grafana MCP server |
| `open-webui` | 3 | the chat UI |

It costs about 1 GB of memory: most of it is Open WebUI, the two MCP servers
are around 50 MB each. There's no model in the cluster (see below).

On a cluster that already runs, label it instead:

```bash
kubectl -n argocd label secret <cluster-secret> addons.platform.charlmex.io/ai=true --overwrite
```

A cluster created before this add-on existed also needs the secrets OpenBao
generates for it on first start (`base/openbao/init.hcl` only runs once):

```bash
scripts/bao.sh kv patch platform/sso-clients open-webui="$(openssl rand -hex 32)"
scripts/bao.sh kv put platform/ai webui-secret-key="$(openssl rand -hex 32)" \
  grafana-mcp-caller-token="$(openssl rand -hex 32)" llm-base-url= llm-api-key= outline-url= outline-api-key=
kubectl -n identity rollout restart statefulset keycloak   # re-imports the realm with the new client
```

## Logging in

Open http://chat.localhost and choose **Continue with Keycloak**.

| Keycloak group | Open WebUI role | Can |
|---|---|---|
| `platform-admins` | admin | chat, use every tool, see the admin panel (read-only in practice: configuration comes from git, below) |
| `developers` | user | chat, use every tool |
| anyone else in the realm | refused | nothing |

The role is set from the `groups` claim on every login
(`ENABLE_OAUTH_ROLE_MANAGEMENT`), so moving someone between groups in
`base/identity/realm/platform-realm.json` changes their role the next time
they log in. There's no password form and no sign-up: Keycloak is the only
way in.

Configuration is git, not the admin panel. `ENABLE_PERSISTENT_CONFIG=False`
means Open WebUI reads its settings from the environment on every start;
anything changed in the admin panel is gone after a restart. That's on
purpose: which model, which tools, who may use them, all reviewed in a PR.

## Connecting a model

Open WebUI talks to any OpenAI-compatible API. Which one is two values in the
`platform/ai` entry of the secret store, both empty on a new cluster:

| Key | What | Empty means |
|---|---|---|
| `llm-base-url` | the provider's OpenAI-compatible base URL | `https://api.openai.com/v1` |
| `llm-api-key` | the provider's API key | no models |

The provider is picked once per cluster, by whoever runs the platform, not
by each user. That's deliberate: what the tools return (pod names, log lines,
document text) goes to the provider, so where it may go is a data-control
decision for the platform team, reviewed like any other ([Choosing a
model](#choosing-a-model)). Users then choose among that provider's models in
the chat's model menu; they can't add connections of their own.

| Provider | `llm-base-url` | Key from | Data leaves the network |
|---|---|---|---|
| Anthropic (Claude) | `https://api.anthropic.com/v1` | Anthropic Console | yes |
| OpenAI | `https://api.openai.com/v1` (or leave it empty) | OpenAI platform | yes |
| Ollama on a machine you run | `http://<host>:11434/v1` | any non-empty value | no |
| vLLM on a machine you run | `http://<host>:8000/v1` | its `--api-key`, if set | no |
| A gateway (LiteLLM) in front of several | its `/v1` URL | the gateway's key | depends on what it routes to |

A gateway is also how to offer more than one provider at once: Open WebUI
sees one connection, the gateway decides which model goes where.

For Claude, with a key from the Anthropic Console:

```bash
scripts/bao.sh kv patch platform/ai llm-base-url=https://api.anthropic.com/v1
read -rsp "API key: " KEY && echo && \
  printf %s "$KEY" | scripts/bao.sh kv patch platform/ai llm-api-key=- && unset KEY
kubectl -n ai annotate externalsecret open-webui-env force-sync="$(date +%s)" --overwrite
kubectl -n ai rollout restart statefulset open-webui
```

Open WebUI recognises `api.anthropic.com`: it lists the models with
Anthropic's own headers and sends chats to Anthropic's OpenAI-compatible
endpoint, tool calls included. The admin panel's Connections page shows the
URL from the secret store; changing it there lasts only until the next
restart. The Ollama entry on that page is switched off and stays empty.

Then pick the model in the chat's model menu. For tools to work well, set
**Function Calling** to **Native** in the model's advanced parameters. Every
request carries the tool definitions, which add several thousand tokens; a
free tier with a small context or a low tokens-per-minute limit will refuse
them.

### Choosing a model

The question isn't which model is cleverest, it's **what may leave the
network**. Everything the tools return goes into the prompt: pod names, log
lines, label values, document text. On this platform that's harmless demo
data. On a platform that runs healthcare workloads, a log line can hold a
patient identifier, and sending it to a hosted model is a disclosure.

| Data the assistant may see | Model |
|---|---|
| Platform metadata only, no personal data in logs | A hosted model through its OpenAI-compatible API, or through a gateway you control |
| Logs or documents that may contain personal or patient data | A self-hosted model inside the network: vLLM or Ollama on a GPU node, with `openaiBaseApiUrls` pointing at its Service. Or turn the Loki tools off (`disabledCategories: [loki]` in `values/grafana-mcp.yaml`) |

ADR-0011 has the full argument.

## What it can reach, and what it can't

Every MCP server has two fences: what its identity is allowed to do, which is
the one that counts, and which tools it registers at all, so the model is
never offered the rest.

**Kubernetes** (`base/ai/kubernetes-mcp/`)

- Identity: the ServiceAccount `ai/kubernetes-mcp-server`, bound to the
  ClusterRole `ai-kubernetes-mcp-read-only`: `get`, `list` and `watch` on the
  kinds you look at when something is broken (pods and their logs, events,
  workloads, Services, ArgoCD Applications, Rollouts, ExternalSecret status,
  policy and vulnerability reports, CNPG and Velero status). An explicit list,
  not the aggregated `view` role, so a new CRD doesn't widen it silently.
- No Secrets, no `pods/exec`, `attach` or `portforward`, no node proxy, no
  write verb on anything.
- Tools: `read_only = true` registers only read tools; `toolsets = ["core"]`
  leaves out Helm (install, uninstall) and kubeconfig tools. Secrets and RBAC
  objects are also in `denied_resources`, refused in the client before a
  request is sent.
- `cluster_auth_mode = "kubeconfig"`: always the ServiceAccount. A client
  can't pass its own token through to the API server.

**Grafana** (`values/grafana-mcp.yaml`)

- Identity: the Grafana service account `ai-assistant`, role **Viewer**. The
  `grafana-mcp-token` Job (`base/ai/config/grafana-mcp-token.py`) creates it,
  keeps it at Viewer, and writes its token to `ai/grafana-mcp-token`. It runs
  on every sync of `ai-config` and replaces the token only if Grafana no
  longer accepts it.
- Tools: `--disable-write` removes every tool that creates or changes
  dashboards, alert rules, annotations, folders or incidents. Categories this
  platform has no backend for (OnCall, SQL, CloudWatch and so on) are off, to
  keep tool definitions out of every prompt.
- Callers need a bearer token (`grafana-mcp-caller-token` in the secret
  store), which only Open WebUI has.

**Who can reach the servers.** The NetworkPolicies in
`base/ai/config/network-policies.yaml` let only Open WebUI's pod connect to
the MCP servers, and only Traefik connect to Open WebUI. A tenant's pod gets
no connection at all.

**What a person can add.** Nothing: users can't create tools or tool servers
(`USER_PERMISSIONS_WORKSPACE_TOOLS_ACCESS=False`), web search, code execution
and community sharing are off. What the assistant can reach is the list in
git.

**Making changes.** The assistant can explain what's wrong and propose the
fix, as a diff to paste into a PR. Applying it is a person's job, through git
and ArgoCD like every other change. ADR-0011 explains why there is no "let it
apply" switch.

## Connecting Outline

Outline has its own MCP endpoint at `/mcp`. The assistant connects to it when
the secret store has a URL for it:

1. In Outline, **Settings → API & Apps**, create an API key for a dedicated
   user, with the narrowest scope that covers reading (Outline applies a
   key's scopes to each MCP tool). Give that user access only to the
   collections the assistant should see.
2. Store it:
   ```bash
   read -rsp "Outline API key: " KEY && echo && printf %s "$KEY" | \
     scripts/bao.sh kv patch platform/ai outline-url=https://docs.example.com outline-api-key=- && unset KEY
   ```
3. Re-sync the secret and restart Open WebUI (the two commands under
   [Connecting a model](#connecting-a-model)).

The ExternalSecret adds an `outline` entry to `TOOL_SERVER_CONNECTIONS` only
when `outline-url` isn't empty, so an empty value is "off". Outline isn't
deployed by this repo: it's the team's existing instance, reached over the
network. Its documents go into prompts like everything else, so the model
choice above applies to them too.

## Adding another MCP server

Any MCP server that speaks Streamable HTTP plugs in the same way:

1. Run it in the `ai` namespace as its own component (a chart or a
   `base/ai/<name>` directory), with the pod label
   `platform.charlmex.io/mcp-server: "true"` so the NetworkPolicy lets only
   Open WebUI in, and an identity that can only read.
2. Add its entry to `TOOL_SERVER_CONNECTIONS` in
   `base/ai/config/open-webui-env.yaml`.

The [Snowstorm terminology server](https://github.com/charlmex/Snowstorm-Terminology-Server)
is an example: its [Helm chart](https://github.com/charlmex/helm-charts/tree/main/charts/snowstorm)
ships SNOMED International's MCP server (`mcp.enabled: true`), so the
assistant can look up and validate SNOMED CT codes. It isn't part of this
repo, which stays a general platform; install the chart and add its
`http://<release>-mcp.<namespace>.svc:8000/mcp` here, with the chart's
`networkPolicy.extraMcpIngressFrom` admitting the `ai` namespace.

## The audit trail

Everything goes to stdout, so Alloy ships it to Loki and it's in Grafana's
Explore with every other log (full profile; the lite profile has no Loki).

| Question | Where | LogQL |
|---|---|---|
| Who sent a message, when | Open WebUI's audit log (`AUDIT_LOG_LEVEL=METADATA`: user, path, time, no message text) | `{namespace="ai", pod=~"open-webui.*"} \|= "/api/chat/completions"` |
| Which Kubernetes tool ran, with what arguments | kubernetes-mcp-server (`log_level = 5`) | `{namespace="ai", pod=~"kubernetes-mcp-server.*"} \|= "mcp.tool_call"` |
| Which Grafana tool ran, as which Grafana identity | mcp-grafana (`--log-tool-calls`) | `{namespace="ai", pod=~"grafana-mcp.*"} \|= "Tool call"` |
| Admin changes in Open WebUI | Open WebUI's audit log (every POST, PUT, DELETE) | `{namespace="ai", pod=~"open-webui.*"} \|= "AUDIT"` |

The MCP servers act as their own identity, not the person's, so "who asked
for this tool call" is the Open WebUI entry next to it in time. ADR-0011
covers why, and what would change that.

## Staging and prod

The add-on runs only on clusters labelled for it, and nothing labels staging
or prod. To run it there you'd need an ingress overlay with a real domain and
HTTPS for `chat.<domain>` (like Grafana's), the `open-webui` client's redirect
URI on that domain, and the `ai` and `sso-clients/open-webui` entries in AWS
Secrets Manager. And a decision about the model, per the table above.

## CI

The `ai` job in `.github/workflows/validate.yaml` runs next to the e2e and
Rancher jobs: lite profile plus the add-on on kind. No model is called. It
checks the guard rails:

- `platform-admin` logs in through Keycloak and is an Open WebUI admin,
  `developer` is a user, and the sign-up endpoint is closed.
- The Kubernetes MCP server offers only read tools, lists pods, and refuses a
  Secret; `kubectl auth can-i` confirms its ServiceAccount can't read
  Secrets, exec or delete.
- The Grafana MCP server refuses a call without its token, offers no write
  tool, answers a dashboard search, and its Grafana account is a Viewer.
- Both servers logged the calls.
- A pod in another namespace can't connect to either server.

## Known limits

- **Open WebUI makes its first user an admin**, whatever their groups. If a
  developer is the first person ever to log in, they're admin until someone
  else has logged in and they log in again. On a new cluster, log in as
  `platform-admin` first (CI does).
- **The MCP servers don't act as the person.** Every call runs as the
  server's ServiceAccount or Grafana account, so a developer can read through
  the assistant what that identity can read, which is more than ArgoCD's
  read-only role shows them. It's all read-only and Secrets are out, but it is
  wider than "only what you could see yourself". Passing the person's own
  token through needs the API server to accept Keycloak tokens, which kind
  doesn't here.
- **Egress isn't limited.** Plain NetworkPolicy can't say "only this hostname",
  so Open WebUI can reach any address. On a CNI with FQDN policies (Cilium),
  limit it to the model provider, Outline and Keycloak.
- **Open WebUI's root filesystem is writable.** It runs as UID 1000 in group
  0 with every capability dropped, and the `ai` namespace enforces Pod
  Security `restricted`. But it rewrites its static assets under `/app` at
  every start, so the Kyverno Audit policy for a read-only root filesystem
  still reports it.
- **Two read tools always fail.** `nodes_log` and `nodes_stats_summary` are
  read-only, so they're registered, but they go through the kubelet proxy
  (`nodes/proxy`), which the ClusterRole leaves out on purpose.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| "Continue with Keycloak" gives *invalid redirect_uri* | The realm on this cluster was imported before the `open-webui` client existed | `kubectl -n identity rollout restart statefulset keycloak` (dev re-imports on start) |
| `dev-ai-config` Degraded, `open-webui-env` ExternalSecret *SecretSyncedError* | The `ai` or `sso-clients/open-webui` entries are missing (cluster older than the add-on) | The `bao.sh` commands under [Turning it on](#turning-it-on) |
| Login works but "access prohibited" | The user is in neither `platform-admins` nor `developers` | Add them to a group in the realm |
| No models in the menu | No `llm-api-key`, or `llm-base-url` doesn't match the key's provider (an Anthropic key against the OpenAI URL, for example) | [Connecting a model](#connecting-a-model); Open WebUI's log shows the provider's answer |
| Grafana tools answer 401 | Grafana's database was reset, so the token is gone | Sync `dev-ai-config` again; the Job creates a new token |
| `open-webui-0` crash-loops after upgrading, with errors such as *attempt to write a readonly database* | The volume was first written when Open WebUI ran as root, and it now runs as UID 1000 | Start it on a fresh volume (this drops chat history; users and settings come back on login): `kubectl -n ai delete pvc open-webui --wait=false && kubectl -n ai delete pod open-webui-0`, then have ArgoCD recreate the volume: `kubectl -n argocd patch application dev-open-webui --type merge -p '{"operation":{"sync":{}}}'` (or `argocd app sync dev-open-webui`). The pod stays Pending until the volume is back, then starts on its own. |
| The model describes tools instead of calling them | Function Calling isn't Native, or the model doesn't support tool use | Model's advanced parameters → Function Calling: Native |
