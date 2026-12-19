# Local walkthrough

The README's "Run it locally" section is the short version. This is the long one: every step from a fresh laptop to a fully synced platform, what each stage does and why, how to check it worked, how to see the Kyverno policies and Trivy in action, and the problems you are most likely to hit on the way.

Tested on Ubuntu under WSL2 with Docker Engine, kind v0.33.0 and kubectl v1.37.

- [0. Prerequisites](#0-prerequisites)
- [1. Create the cluster and install ArgoCD](#1-create-the-cluster-and-install-argocd)
- [2. Watch the sync waves converge](#2-watch-the-sync-waves-converge)
- [3. Check the UIs](#3-check-the-uis)
- [4. Test the Kyverno policies](#4-test-the-kyverno-policies)
- [5. Read the Trivy reports](#5-read-the-trivy-reports)
- [6. Run a restore drill](#6-run-a-restore-drill)
- [7. Tear down](#7-tear-down)
- [Troubleshooting](#troubleshooting)

## 0. Prerequisites

### Tool versions

```bash
docker version --format '{{.Server.Version}}'
kind version
kubectl version --client
openssl version
```

| Tool | Needed | Why |
|---|---|---|
| Docker | any recent version, running | kind runs the Kubernetes node as a container |
| kind | **v0.33.x** | `bootstrap/kind-config.yaml` pins `kindest/node:v1.37.0`, the default image for kind v0.33. Node images are built for a specific kind release, so an older kind binary will most likely fail to boot the node. |
| kubectl | **v1.36 to v1.38** | Kubernetes supports kubectl within one minor version of the API server (1.37). |
| openssl | any | `kind-up.sh` uses it to generate the Grafana admin password |

Upgrading on Linux / WSL2 (amd64):

```bash
# kind
curl -Lo ./kind https://kind.sigs.k8s.io/dl/v0.33.0/kind-linux-amd64
chmod +x ./kind && sudo mv ./kind "$(which kind)"

# kubectl, current stable
curl -LO "https://dl.k8s.io/release/$(curl -Ls https://dl.k8s.io/release/stable.txt)/bin/linux/amd64/kubectl"
chmod +x kubectl && sudo mv kubectl "$(which kubectl)"
```

### Memory

The platform needs about 5.5 to 7.5 GB once everything is running (Keycloak alone takes 0.5 to 1 GB) (about 3 GB less with `PROFILE=lite scripts/kind-up.sh`, which skips Trivy, Loki, Alloy, SeaweedFS, Velero, cert-manager, CloudNativePG and Argo Rollouts). Check what is actually **available**, not just the total:

```bash
free -h | head -2
```

If "available" is low, find what is using it before you start. Common culprits on a dev machine are other containers and services installed with apt that start at boot (Elasticsearch, Jenkins, databases):

```bash
docker stats --no-stream --format 'table {{.Name}}\t{{.MemUsage}}'
ps aux --sort=-rss | head -8
```

Stop what you don't need for this session (`docker stop <name>`, `sudo systemctl stop <service>`). Nothing is deleted, and you can start them again afterwards.

On WSL2, the VM gets half your RAM by default. To give it more, put this in `C:\Users\<you>\.wslconfig` and run `wsl --shutdown` from PowerShell:

```ini
[wsl2]
memory=8GB
```

### Ports

The kind node maps Traefik's NodePorts 30080/30443 to the host's **80 and 443**. That is what makes `http://grafana.localhost` work without a port-forward, and it means those ports must be free. Every UI goes through these two ports, so no port-forwards are needed on dev.

```bash
sudo ss -ltnp | grep -E ':(80|443|8080) ' || echo "ports free"
```

If something is listening, the process name tells you what it is. `docker-proxy` means a container is publishing the port (`docker ps`). Anything else, such as `nginx`, `apache2` or `java` (Jenkins defaults to 8080), is a service on the host: `sudo systemctl stop <name>`.

On WSL2, also check the Windows side in PowerShell (IIS is the usual one):

```powershell
netstat -ano | findstr ":80 :443 :8080"
```

### Existing clusters

Other local clusters don't conflict with kind as long as they are not running and holding ports or memory. `kind-up.sh` switches your kubectl context to `kind-platform`.

```bash
kind get clusters
minikube profile list 2>/dev/null
kubectl config get-contexts
```

## 1. Create the cluster and install ArgoCD

```bash
git clone https://github.com/charlmex/k8s-platform-bootstrap.git
cd k8s-platform-bootstrap
scripts/kind-up.sh
```

It takes about 3 to 5 minutes. In a second terminal, `kubectl get pods -A -w` lets you watch it happen.

What the script does, in order:

1. **Creates the kind cluster** from `bootstrap/kind-config.yaml`: one container that runs a whole Kubernetes node, with 30080/30443 mapped to the host's 80/443. NodePort rather than LoadBalancer because kind has no cloud load balancer: a `LoadBalancer` Service would stay `<pending>` forever and ArgoCD would never report Traefik as Healthy.
2. **Installs ArgoCD** with `kubectl apply --server-side -k bootstrap/argocd`. The kustomization pulls the official ArgoCD manifest at a pinned version and patches `argocd-cm` with two settings: a health check for `Application` resources (see step 2) and exclusions that keep Kyverno's constantly churning report objects out of ArgoCD. Server-side apply because ArgoCD's CRDs are too large for the `last-applied-configuration` annotation that client-side apply writes.
3. **Creates OpenBao's unseal key.** It creates the `openbao` namespace and an `openbao-unseal` Secret in it with 32 random bytes from `openssl rand`. That is the only secret the script makes. OpenBao, once ArgoCD has started it, unseals itself with this key and generates every other secret itself (the Grafana admin password, Keycloak's, the OIDC client secrets, the demo users' passwords). External Secrets then copies each one where it is needed: `base/secrets/externalsecrets/grafana-admin.yaml` asks for the Grafana password in `monitoring`, and Grafana reads it from there. On staging and prod the same ExternalSecret reads from AWS Secrets Manager instead. [openbao.md](openbao.md)
4. **Applies the AppProjects** (`bootstrap/projects.yaml`), the guard rails every Application runs inside.
5. **Registers the cluster as `dev`.** It creates an ArgoCD cluster Secret for ArgoCD's own cluster with the labels `platform.charlmex.io/env=dev` and `platform.charlmex.io/profile=full` (or `lite` with `PROFILE=lite`). For a real staging or prod cluster, `argocd cluster add` creates the same kind of Secret, with credentials, which is why it is not in git.
6. **Applies the root app** (`bootstrap/root-app.yaml`). From here on nothing is installed by hand. The root app syncs the `platform` ApplicationSet, the ApplicationSet sees the `dev` label and generates `platform-dev` (the `platform/` chart with `envs/dev.yaml`), and `platform-dev` creates one Application per component: `dev-traefik`, `dev-kyverno` and so on.

The script ends by printing the access commands. **Expected:** all ArgoCD pods `Running`, `secret/cluster-dev created` and `application.argoproj.io/root created`.

## 2. Watch the sync waves converge

```bash
kubectl -n argocd get applications
scripts/wait-for-apps.sh
```

`wait-for-apps.sh` polls every 15 seconds until every Application is `Synced` and `Healthy`, or prints what is stuck after 15 minutes.

The child apps are ordered with sync waves:

| Wave | Apps | Why this order |
|---|---|---|
| -3 | `dev-openbao-config` | What OpenBao starts with (`base/openbao`), mounted by its pods |
| -2 | `dev-openbao`, `dev-external-secrets` | The secret manager, and the operator that copies from it; later waves read the Secrets they create |
| -1 | `dev-traefik`, `dev-kyverno`, `dev-secrets`, `dev-sso-realm` | CRDs (`IngressRoute`, `ValidatingPolicy`) that later apps create objects of; the Secrets and the Keycloak realm Keycloak starts from |
| 0 | `dev-kube-prometheus-stack`, `dev-seaweedfs`, `dev-keycloak`, `dev-argocd-sso` | The `ServiceMonitor` and `PrometheusRule` CRDs; Keycloak and ArgoCD's OIDC secret |
| 1 | `dev-ingress-routes`, `dev-kyverno-policies`, `dev-trivy-operator`, `dev-loki`, `dev-platform-alerts`, `dev-velero`, `dev-seaweedfs-bucket`, `dev-oauth2-proxy`, `dev-cert-manager`, `dev-cloudnative-pg`, `dev-argo-rollouts` | Need the CRDs above (ServiceMonitor, PrometheusRule, IngressRoute, ValidatingPolicy); oauth2-proxy needs Keycloak up, the bucket Job needs SeaweedFS up |
| 2 | `dev-alloy`, `dev-plugin-barman-cloud`, `dev-tenant-demo` | Alloy ships logs to Loki, so it starts once Loki is Healthy; the backup plugin needs cert-manager and the CloudNativePG operator; the demo team's namespace and secrets |
| 3 | `dev-demo-app` | The example tenant: needs its namespace, the Postgres operator and plugin, Argo Rollouts and the ServiceMonitor CRD ([tenants.md](tenants.md)) |
| 4 | `dev-tenant-demo-db-logins` | Short-lived Postgres logins from OpenBao, which creates them in the database demo-app's manifests create |

You can see the waves in the AGE column of `kubectl get pods -A`: Traefik and Kyverno pods are a few minutes older than the monitoring pods, then Trivy and Loki appear, and Alloy last.

The detail worth understanding: since ArgoCD v1.8, `Application` resources have no health check by default, so in an app of apps the waves only order the *apply* and do not wait for anything. The Lua health check in `bootstrap/argocd/argocd-cm.yaml` restores it, so wave 1 waits until wave -1 and 0 are actually Healthy. You can watch this happen: `platform-dev` stays `Progressing` until its last child turns Healthy, because its health is now the roll-up of its children.

**Expected:** 30 Applications `Synced  Healthy`: `root`, `platform-dev` and the 28 `dev-*` components (15 with `PROFILE=lite`, which skips Trivy, Loki, Alloy, SeaweedFS, its bucket Job, Velero, cert-manager, CloudNativePG, its backup plugin, Argo Rollouts and the demo tenant).

## 3. Check the UIs

On WSL2, open these in your Windows browser; WSL forwards localhost. `*.localhost` resolves to 127.0.0.1 in browsers and curl, so no `/etc/hosts` edits are needed.

**Log in once, with Keycloak.** Every UI below sends you to Keycloak (realm `platform`). Use `platform-admin`:

```bash
scripts/bao.sh kv get -field=platform-admin platform/sso-users; echo
```

After the first login, the other UIs let you straight in. Try `developer` in a private window too: ArgoCD becomes read-only and Grafana makes you a Viewer, because roles come from the Keycloak groups. The local `admin` logins of ArgoCD and Grafana still work as break-glass ([accessing-the-platform.md](accessing-the-platform.md#break-glass-logins)).

**Grafana:** http://grafana.localhost, *Sign in with Keycloak*. Open *Dashboards → Kubernetes / Compute Resources / Cluster*. Real CPU and memory graphs prove the whole chain works: Traefik routes the request to Grafana, Grafana queries Prometheus, Prometheus scrapes node-exporter and kube-state-metrics.

**Logs:** in Grafana, *Explore*, pick the **Loki** datasource and run `{namespace="argocd"}`. You are reading ArgoCD's logs, shipped by Alloy. Try `{namespace="kyverno"} |= "denied"` after the policy tests in step 4.

**Prometheus:** http://prometheus.localhost, then *Status → Targets*. Every target should be UP, including `trivy-operator`, `loki`, `alloy`, `argocd` and `kyverno`. *Alerts* shows the platform rules from `base/observability/alerts.yaml` next to the standard ones.

**Alertmanager:** http://alertmanager.localhost. `Watchdog` is always firing on purpose: it proves the pipeline from Prometheus to Alertmanager works. Everything goes to a `null` receiver until a real one is configured.

**ArgoCD:** http://argocd.localhost, *Log in via Keycloak*. *User Info* shows the groups Keycloak sent.

`root` shows the ApplicationSet, `platform-dev` shows the app-of-apps tree. Open `dev-kube-prometheus-stack` → *App Details* to see the two sources: the upstream chart at its pinned version, and this repo as `$values`. *Settings → Projects* shows the `platform`, `bootstrap`, `ingress` and `argocd-secrets` projects from `bootstrap/projects.yaml`, with the allowed repos, namespaces and kinds.

**Traefik dashboard:** http://traefik.localhost/dashboard/ lists every route above and the Service behind it.

**Keycloak:** http://keycloak.localhost/admin is the admin console (user `admin`, password: `scripts/bao.sh kv get -field=password platform/keycloak-admin`). Switch to the `platform` realm to see the users, groups and the three clients from `base/identity/realm/platform-realm.json`. Changes you click here are gone after Keycloak restarts on dev, because git is the source of truth.

**OpenBao:** http://openbao.localhost, "Sign in with Keycloak" (method OIDC, then *Sign in with OIDC Provider*). `demo-admin` gets the operator policy and sees every secret; `demo-developer` can list the platform's secret names but not read a value. From the CLI, `scripts/bao.sh operator raft list-peers` shows three voters, one of them the leader, and `scripts/bao.sh kv list platform` the secrets External Secrets reads. In Grafana's *Explore* on Loki, `{namespace="openbao"} |= `"type":"response"`` is the audit log: every request, who made it and whether it was allowed. [openbao.md](openbao.md)

**SeaweedFS:** http://seaweedfs.localhost is the file browser of the backup store; `/buckets/velero/` fills up in step 6. Its S3 API at http://s3.localhost answers `AccessDenied` to a browser, because S3 requests must be signed. That's expected.

**CLIs:** `scripts/install-tools.sh` installs velero and argocd at the platform's versions. Every URL, login and CLI, and what staging and prod expose, is in [accessing-the-platform.md](accessing-the-platform.md).

## 4. Test the Kyverno policies

Use the `default` namespace; system namespaces and `kyverno` are excluded from the policies.

```bash
kubectl get validatingpolicies     # all six should be READY true
kubectl get imagevalidatingpolicies   # verify-image-signatures
```

Break the rules on purpose:

```bash
# :latest tag -> denied by disallow-latest-tag
kubectl run t1 --image=nginx:latest

# no tag (implicitly latest) -> denied by disallow-latest-tag
kubectl run t2 --image=nginx

# privileged -> denied by disallow-privileged-containers
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: Pod
metadata: {name: t3}
spec:
  containers:
  - name: c
    image: nginx:1.27
    securityContext: {privileged: true}
EOF

# pinned tag, no requests/limits -> denied by require-requests-limits
kubectl create deployment t4 --image=nginx:1.27

# pinned, with resources, but running as root with default capabilities
# -> allowed, because the Restricted policies are Audit
kubectl create deployment t5 --image=nginx:1.27 --dry-run=client -o yaml |
  kubectl set resources -f - --local --requests=cpu=10m,memory=32Mi --limits=memory=64Mi -o yaml |
  kubectl apply -f -

# unsigned image from ghcr.io/charlmex -> denied by verify-image-signatures
kubectl run t6 --image=ghcr.io/charlmex/unsigned-test:0.0.1 \
  --overrides='{"spec":{"containers":[{"name":"t6","image":"ghcr.io/charlmex/unsigned-test:0.0.1","resources":{"requests":{"cpu":"10m","memory":"16Mi"},"limits":{"memory":"32Mi"}}}]}}'
```

**Expected:** t1 to t4 fail with `admission webhook "vpol.validate.kyverno.svc-fail" denied the request: Policy ... failed: <message>`. t5 is created. t6 fails with `verify-image-signatures`: nothing under that name carries a CI signature (see [signing-images.md](signing-images.md)). `ghcr.io/charlmex/demo-app`, which is signed, is admitted.

The `-fail` in the webhook name means it is fail-closed: if Kyverno is down, matching requests are rejected rather than let through unchecked. That is the safer choice, and it is why a production cluster runs the admission controller with 3 replicas (see `values/kyverno.yaml`).

The Audit policies record t5 in a PolicyReport instead of blocking it. Reports are asynchronous, so give it a minute:

```bash
kubectl get polr -n default
kubectl get polr -A
kubectl get polr -n default -o yaml | grep -B2 -A6 'result: fail'
```

**Expected:** a report each for the t5 Deployment, ReplicaSet and Pod with `FAIL 3`: not running as non-root, writable root filesystem, capabilities not dropped.

The cluster-wide view is the to-do list for moving the Restricted policies to Deny: it shows which upstream charts still run as root or with a writable filesystem. `require-requests-limits` went through the same cycle. In Audit it showed that everything in `argocd` failed (the upstream ArgoCD manifest sets no resources), and so did Grafana's sidecars, Prometheus's config reloader and the operator's webhook Jobs. `bootstrap/argocd/resources.yaml` and `values/kube-prometheus-stack.yaml` closed those gaps, and only then was it switched to Deny. Flipping it first would have blocked ArgoCD's own pods on their next rollout.

The same policies can be tested without a cluster:

```bash
kyverno test base/security/kyverno-policies/tests
```

Clean up: `kubectl delete deployment t5`.

## 5. Read the Trivy reports

Trivy Operator scans every running workload. On a laptop it scans one image at a time, so the vulnerability list fills in over 5 to 10 minutes.

```bash
kubectl get vulnerabilityreports -A -o wide     # CVEs per image
kubectl get configauditreports -A -o wide       # misconfigurations per workload
```

Drill into the critical findings of one report:

```bash
kubectl -n <namespace> get vulnerabilityreport <name> \
  -o jsonpath='{range .report.vulnerabilities[?(@.severity=="CRITICAL")]}{.vulnerabilityID} {.resource} {.installedVersion} -> {.fixedVersion}{"\n"}{end}'
```

If a fixed version exists, the fix is a chart bump in `platform/values.yaml`, reviewed and tested in a PR like any other change (Renovate usually opens it first).

The config audit reports make a good contrast: a bare `kubectl create deployment` (t5) collects several HIGH findings, while Traefik, hardened through `values/traefik.yaml`, has none.

Note that chart and app versions differ: the `trivy-operator` chart is pinned at 0.38.1 in git, but the image it runs has its own version number. Version bumps in this repo are always chart versions.

## 6. Run a restore drill

Install the velero CLI first (`scripts/install-tools.sh`, then add the `/etc/hosts` line it prints, if any). `velero backup-location get` should show `default` as `Available` (Velero can reach SeaweedFS). Then follow [the restore drill](backup-and-restore.md#the-restore-drill): back up a namespace, delete it, restore it, and time it. Watch `backups/dr-drill/` appear in http://seaweedfs.localhost/buckets/velero/ while you do.

## 7. Tear down

```bash
kind delete cluster --name platform
```

Then start again whatever you stopped in step 0.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| `kind create cluster` fails with "address already in use" / port is already allocated | Something on the host holds port 80 or 443 | See [Ports](#ports) |
| Node container starts but the cluster never becomes ready | kind binary too old for the pinned node image | Upgrade kind to v0.33.x |
| Pods `Pending`, `OOMKilled`, or the machine grinds to a halt | Not enough available memory | See [Memory](#memory) |
| `grafana.localhost` doesn't load | Traefik not Healthy yet, or `dev-ingress-routes` not synced | `kubectl -n argocd get applications`; wait for all Synced + Healthy |
| An app stuck `OutOfSync` / `Degraded` | Sync error | `kubectl -n argocd get application <app> -o jsonpath='{.status.conditions}{"\n"}{.status.operationState.message}'` or open it in the ArgoCD UI |
| Sync fails with `... is not permitted in project platform` | A chart (often after an upgrade) wants a repo, namespace or cluster-scoped kind the AppProject doesn't allow | Check it's expected, then add it to `bootstrap/projects.yaml` in the same PR |
| Sync fails with `denied the request: Policy require-requests-limits failed` | A container (often a new sidecar after a chart upgrade) has no requests or memory limit | Set its resources in `values/<app>.yaml` |
| `kubectl get polr` is empty right after creating a workload | Reports are aggregated asynchronously | Wait a minute and try again |
| `kubectl` suddenly fails with `connection reset by peer` to `127.0.0.1:<port>` | The kind node's API server stopped, almost always out of memory under WSL | `docker ps -a --filter name=platform`; if it exited, `docker start platform-control-plane`, give WSL more memory (see [Memory](#memory)) or use `PROFILE=lite` |
| `dev-secrets` stuck Progressing, ExternalSecrets `SecretSyncedError` | OpenBao not unsealed yet, or External Secrets can't log in | `kubectl -n openbao get pods`; `kubectl get clustersecretstore platform -o yaml` shows the error. A missing `openbao-unseal` Secret means kind-up.sh didn't run its OpenBao step ([openbao.md](openbao.md#runbook)) |
| velero or argocd CLI: `no such host` for `*.localhost` | Go CLIs don't resolve `*.localhost` like browsers do | `echo '127.0.0.1 argocd.localhost s3.localhost' \| sudo tee -a /etc/hosts`; on WSL also set `generateHosts = false` under `[network]` in `/etc/wsl.conf`, or the line is gone after a restart |
