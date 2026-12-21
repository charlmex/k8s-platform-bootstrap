# k8s-platform-bootstrap

[![validate](https://github.com/charlmex/k8s-platform-bootstrap/actions/workflows/validate.yaml/badge.svg)](https://github.com/charlmex/k8s-platform-bootstrap/actions/workflows/validate.yaml)
[![demo-app](https://github.com/charlmex/k8s-platform-bootstrap/actions/workflows/demo-app.yaml/badge.svg)](https://github.com/charlmex/k8s-platform-bootstrap/actions/workflows/demo-app.yaml)

**A production-shaped Kubernetes platform you can run on a laptop.** GitOps, single sign-on, admission policy, secrets, observability, backups and an example tenant app, all deployed by ArgoCD from this repo and tested end to end on every pull request.

One command brings up a kind cluster and installs ArgoCD, and ArgoCD then builds the rest of the platform from this repo. The same definitions deploy to dev, staging and prod clusters through one ApplicationSet; locally only dev runs, and CI renders and validates all three.

Want to know what each piece does, why it was chosen and where it lives? Read **[How it's built](docs/how-its-built.md)**. It also links to step-by-step tutorials, like [k8s-multi-tenancy-lab](https://github.com/charlmex/k8s-multi-tenancy-lab), if you'd rather build the pieces yourself.

## Architecture

```mermaid
flowchart LR
  pr([Pull request]) --> ci["CI: render and validate dev, staging, prod<br/>deploy dev to kind, SSO logins,<br/>tenant canary, backup-restore drill"]
  pr -->|merge| repo[(This repo)]
  repo -->|root app| argocd[ArgoCD]
  argocd --> appset[platform ApplicationSet]
  appset -->|env=dev| dev["dev<br/>(kind locally)"]
  appset -->|env=staging| staging[staging cluster]
  appset -->|env=prod, pinned revision| prod[prod cluster]

  subgraph each["Every cluster gets"]
    direction TB
    edge["Traefik ingress<br/>Keycloak SSO + oauth2-proxy"]
    sec["Kyverno policies + image signatures<br/>Trivy, External Secrets + OpenBao"]
    obs["Prometheus, Alertmanager, Grafana<br/>Loki + Alloy"]
    data["CloudNativePG + Barman backups<br/>Velero, Argo Rollouts"]
  end

  dev -.- each
  staging -.- each
  prod -.- each
```

## What this demonstrates

| Area | What's in this repo | The reasoning (handbook) |
|---|---|---|
| GitOps | Root app, app of apps and one ApplicationSet that deploys every registered cluster | [ADR-0001 App-of-Apps](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0001-argocd-app-of-apps.md), [ADR-0007 Environments as clusters](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0007-environments-as-clusters-with-one-applicationset.md) |
| Identity | One Keycloak realm as code, OIDC for ArgoCD and Grafana, oauth2-proxy for the rest | [ADR-0002 Keycloak realm design](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0002-keycloak-realm-design.md) |
| Cluster management (add-on) | Rancher on the hub, logging in with the same Keycloak realm; teams create namespaces in their Rancher Project, ArgoCD deploys into them | [ADR-0008 Rancher next to ArgoCD](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0008-rancher-for-cluster-access-next-to-argocd.md), [docs/rancher.md](docs/rancher.md) |
| AI assistant (add-on) | Open WebUI behind the same Keycloak login, with read-only MCP servers for Kubernetes and Grafana (and Outline, when configured): its own ClusterRole with no Secrets, a Grafana Viewer with write tools removed, NetworkPolicies, every tool call logged | [ADR-0011 AI assistant guard rails](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0011-ai-assistant-guardrails.md), [docs/ai-assistant.md](docs/ai-assistant.md) |
| Multi-tenancy | Locked-down AppProjects, a tenant onboarding folder per team | [ADR-0003 Tenant isolation](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0003-tenant-isolation-with-argocd-appprojects.md), [docs/tenants.md](docs/tenants.md) |
| Secrets | Every secret declared as an ExternalSecret, none stored in git. On dev they live in OpenBao: 3 Raft nodes, auto-unsealed, configured from git on first start, Kubernetes auth with one policy per consumer, an audit log in Loki, and 1-hour Postgres logins for tenants | [ADR-0004 External Secrets](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0004-secrets-with-external-secrets-operator.md), [ADR-0010 OpenBao](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0010-openbao-as-the-secret-manager.md), [docs/openbao.md](docs/openbao.md) |
| Supply chain | Kyverno admits our images only if CI signed them (cosign keyless) | [ADR-0005 Keyless signature verification](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0005-keyless-image-signature-verification.md) |
| Recovery | Velero nightly backups with a restore drill in CI, Postgres PITR | [ADR-0006 Velero and a restore drill](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0006-backups-with-velero-and-a-restore-drill.md) |
| Testing | The whole platform deployed to kind on every PR | [Lesson: deploy the whole platform in CI](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/lessons-learned/deploy-the-whole-platform-in-ci.md) |

Problems hit while building it are written up in the handbook's [troubleshooting section](https://github.com/charlmex/platform-engineering-handbook/tree/main/docs/troubleshooting).

## Screenshots

From a dev cluster run with this repo, not mock-ups: [docs/screenshots.md](docs/screenshots.md) has Keycloak single sign-on, Grafana, Alertmanager, Traefik, OpenBao and the AI assistant.

| Keycloak login for every UI | Grafana with live data |
|---|---|
| ![Grafana login with Sign in with Keycloak](docs/images/ui/grafana-login.png) | ![Grafana USE Method cluster dashboard](docs/images/ui/grafana-use-cluster.png) |
| **OpenBao, logged in through Keycloak** | **AI assistant tracing restarts to a CPU-starved node** |
| ![OpenBao secrets engines](docs/images/ui/openbao-secrets-engines.png) | ![AI assistant cluster-health answer](docs/images/ai-assistant-cluster-health.png) |

## Quickstart

Needs Docker, kind, kubectl and about 7 GB of free memory (5 GB with `PROFILE=lite`). Details in [Run it locally](#run-it-locally).

```bash
scripts/kind-up.sh        # kind cluster + ArgoCD, which then syncs the platform
scripts/wait-for-apps.sh  # until every app is Synced + Healthy
# then open http://argocd.localhost and http://grafana.localhost
```

## What gets deployed

Every environment gets:

| Component | What it does | Chart (pinned) |
|---|---|---|
| OpenBao | The secret store on dev: 3-node Raft cluster, static-key auto-unseal, self-initialized from `base/openbao`, audit log to stdout, UI with Keycloak login at http://openbao.localhost ([docs/openbao.md](docs/openbao.md)). Staging and prod use AWS Secrets Manager | `openbao/openbao` 0.30.9 (OpenBao 2.7.4) |
| External Secrets | Turns ExternalSecrets in git into Secrets, values from a secret store | `external-secrets/external-secrets` 2.15.0 |
| Traefik | Ingress controller | `traefik/traefik` 43.0.1 |
| Kyverno | Admission policy engine | `kyverno/kyverno` 3.9.2 |
| kube-prometheus-stack | Prometheus Operator, Prometheus, Alertmanager, Grafana, kube-state-metrics, node-exporter | `prometheus-community/kube-prometheus-stack` 82.16.0 |
| Loki | Log storage and query, Monolithic mode | `grafana-community/loki` 21.6.5 |
| Alloy | Ships every pod's logs to Loki through the Kubernetes API | `grafana/alloy` 1.16.0 |
| Velero | Nightly backups and restores of cluster resources and volumes | `vmware-tanzu/velero` 12.2.5 |
| SeaweedFS | S3-compatible object store for Velero on dev (staging/prod use cloud storage) | `seaweedfs/seaweedfs` 4.56.0 |
| Platform alerts | Alert rules for GitOps drift, policy enforcement, fixable critical CVEs and the log pipeline, plus ServiceMonitors for ArgoCD and Kyverno | manifests in this repo |
| cert-manager | Certificates; mTLS between CloudNativePG and its backup plugin | `jetstack/cert-manager` v1.21.3 |
| CloudNativePG | Postgres operator: a team gets a database from a `Cluster` resource | `cloudnative-pg/cloudnative-pg` 0.29.2 |
| Barman Cloud plugin | Postgres backups and WAL archiving to object storage, point-in-time recovery | `cloudnative-pg/plugin-barman-cloud` 0.9.0 |
| Argo Rollouts | Canary and blue-green rollouts, promoted or rolled back by metrics | `argoproj/argo-helm/argo-rollouts` 2.43.12 |
| Example tenant | `demo-app` (Go API) on its own Postgres with backups, shipped as a canary, with an SLO, alerts and a dashboard ([docs/tenants.md](docs/tenants.md)) | `apps/demo-app` in this repo |
| Trivy Operator | Continuous vulnerability and config scanning | `aquasecurity/trivy-operator` 0.38.1 |
| Kyverno policies | 6 validating policies + image signature verification (see below) | manifests in this repo |
| IngressRoutes | dev: `grafana.localhost`, `prometheus.localhost`; staging/prod: Grafana on its own domain over HTTPS | manifests + kustomize overlays in this repo |

**Add-on: Rancher.** `RANCHER=1 scripts/kind-up.sh` adds Rancher (`rancher/rancher` 2.16.0, about 1.5 GB more) at http://rancher.localhost, with Keycloak login, `platform-admins` as Rancher admins and developers starting with no access until a Project grants it. It runs only on clusters labelled `addons.platform.charlmex.io/rancher=true`, and has its own CI job. See [docs/rancher.md](docs/rancher.md).

**Add-on: AI assistant.** `AI=1 scripts/kind-up.sh` adds a chat assistant at http://chat.localhost (Open WebUI `open-webui` 19.3.0, about 1 GB more) that logs in with Keycloak and answers by calling read-only MCP servers: Kubernetes (`containers/kubernetes-mcp-server` v0.2.0, its own ClusterRole, no Secrets, no exec, no writes) and Grafana (`grafana-community/grafana-mcp` 0.47.0, a Viewer service account, write tools removed), plus the team's Outline once its URL and key are in the secret store. You bring the model: any OpenAI-compatible API, or a self-hosted one when logs may hold personal data. It runs only on clusters labelled `addons.platform.charlmex.io/ai=true`, and has its own CI job that checks every guard rail without calling a model. See [docs/ai-assistant.md](docs/ai-assistant.md), which also has [what it looks like](docs/ai-assistant.md#what-it-looks-like): asked which pods were unhealthy on an overloaded laptop cluster, Claude traced a dozen restarting pods to one CPU-starved node, through the Kubernetes and Grafana MCP servers, read-only.

Falco and Longhorn are in the component list in `platform/values.yaml` but disabled, because each needs something a laptop kind cluster does not have (see the comment on each). An environment turns one on with `enabled: true` in its `platform/envs/<env>.yaml`.

Every pull request is checked by CI: all charts are rendered and validated with kubeconform, our own manifests are linted with kube-linter, the Kyverno policies are unit tested, and then the whole platform is deployed to a fresh kind cluster and has to reach **Synced + Healthy** in ArgoCD, pass smoke tests (ingress, policy denials, image signature check, External Secrets), real Keycloak logins to every UI with the right roles, OpenBao (one Raft cluster of three voters, External Secrets refused anything outside its policy and the refusal found in the audit log, a tenant's database login revoked and refused, the active node failing over and coming back unsealed, Keycloak logins to OpenBao as an admin who can read a secret and a developer who can't, a pod outside the allowed namespaces unable to connect), the example tenant end to end (signed image, Postgres backup, canary analysis catching a failing pod), and a Velero backup-delete-restore drill before the check goes green. A second job, in parallel, deploys the lite profile with the Rancher add-on and logs in to Rancher through Keycloak as both demo users, checking each one's role. A third deploys the lite profile with the AI assistant and checks its guard rails: Keycloak logins and roles, read-only tools only, Secrets refused, the Grafana server's token and Viewer role, tool calls logged, and no connection to the MCP servers from any other namespace.

## Repository layout

```
bootstrap/
  kind-config.yaml        kind cluster, NodePorts 30080/30443 mapped to host 80/443
  argocd/                 pinned ArgoCD install (kustomize) + argocd-cm settings + resources + HTTP behind Traefik
  projects.yaml           ArgoCD AppProjects: default locked, bootstrap, platform, ingress, argocd-secrets, rancher, tenant-onboarding, tenants
  platform-appset.yaml    one platform-<env> app of apps per registered cluster
  root-app.yaml           the only Application applied by hand: syncs the two files above
platform/                 the app of apps as a Helm chart
  values.yaml             component list: chart, pinned version, wave, namespace
  envs/<env>.yaml         per-environment overrides (dev, staging, prod)
values/
  <chart>.yaml            Helm values shared by every environment
  <env>/<chart>.yaml      per-environment values (optional)
base/
  identity/                           Keycloak realm as code + ArgoCD's OIDC secret
  openbao/                            OpenBao's self-initialization, policies and database SQL
  openbao-oidc/                       "Sign in with Keycloak" for OpenBao, and its UI route
  rancher/                            Rancher add-on: Keycloak login, admin binding, default role, route
  ai/                                 AI assistant add-on: Open WebUI's secrets and MCP list, NetworkPolicies, Grafana token Job, Kubernetes MCP server
  tenants/<team>/                     a team's onboarding: namespace, quota, the secrets it may use
  backup/                             the SeaweedFS buckets for Velero and Postgres
  networking/traefik-ingressroutes/   dev IngressRoutes for every UI (*.localhost) + SSO middleware
  networking/ingressroute-overlays/   staging and prod: own domain, HTTPS, only ArgoCD and Grafana
  observability/                      platform alert rules + ServiceMonitors for ArgoCD and Kyverno
  security/kyverno-policies/          policies + `kyverno test` fixtures in tests/
  secrets/                            ExternalSecrets + the secret store per environment (OpenBao on dev, AWS on staging/prod)
  rbac/
docs/
  how-its-built.md        every component: what it does, why, where it lives, and tutorials to learn it
  accessing-the-platform.md  every UI, login and CLI, dev and staging/prod
  local-walkthrough.md    step-by-step local run, verification and troubleshooting
  tenants.md              how a team runs an app: onboarding, Postgres, canary releases, SLO, recovery
  signing-images.md       how CI signs images so verify-image-signatures admits them
  backup-and-restore.md   what Velero protects, the restore drill, full cluster loss
  rancher.md              the Rancher add-on: turning it on, logging in, how it fits with ArgoCD
  ai-assistant.md         the AI assistant add-on: turning it on, connecting a model and Outline, guard rails, audit trail
  openbao.md              the secret manager: how it comes up, who can read what, database logins, audit, runbook
  adopting-this-platform.md  who owns what, day 0, adding a tool, onboarding a team, taking upgrades
apps/
  demo-app/               example tenant workload: Go notes API on Postgres, released and signed by .github/workflows/demo-app.yaml
    deploy/               its manifests: Postgres cluster + backups, Rollout + analysis, SLO rules, dashboard
scripts/
  kind-up.sh              create cluster, install ArgoCD, register it as dev, apply root
  bao.sh                  the bao CLI as OpenBao's operator, through kubectl (no port-forward, no token to keep)
  wait-for-apps.sh        block until every Application is Synced + Healthy
  install-tools.sh        velero + argocd CLIs at the platform's versions
  sso-login.py            log in through Keycloak like a browser (CI's SSO checks)
  mcp-call.py             call an MCP server over Streamable HTTP (CI's AI assistant checks)
  render.sh               render every environment to rendered/<env>/ like ArgoCD would
  validate.sh             helm lint + render + kubeconform + kube-linter + kyverno test
.github/workflows/validate.yaml
renovate.json             automated chart, image and tool bump PRs
```

## Design decisions

**Upstream charts, pinned, never vendored.** Each Application uses ArgoCD multi-source: the chart comes straight from the vendor's Helm repo at an exact version, and the values files come from this repo through a `$values` ref. Upgrading a component is a one-line diff to its `version` in `platform/values.yaml` that a reviewer can actually read, instead of thousands of lines of copied chart templates. An earlier version of this repo vendored the Traefik and Longhorn charts and it made every upgrade unreviewable.

**One definition, many environments.** The `platform` ApplicationSet uses a cluster generator: every cluster registered in ArgoCD with a `platform.charlmex.io/env` label gets a `platform-<env>` app of apps, which is the `platform/` chart rendered with that environment's `envs/<env>.yaml`. It creates one Application per component, named `<env>-<component>`, targeted at that cluster. Environments differ only where they should: values overlays in `values/<env>/` (LoadBalancer instead of NodePort, HA replicas for Kyverno and Traefik, persistent Prometheus with longer retention), an ingress overlay with a real domain, and the git `revision` they read. Promoting prod to a new release of the platform is changing `revision` in `envs/prod.yaml` to a tag that has run on staging; trying a chart upgrade on staging first is overriding its version in `envs/staging.yaml`.

Platform tools like Kyverno, Traefik and the Prometheus Operator install cluster-wide CRDs and webhooks, so there is one copy per cluster: environments are clusters, not namespaces. Registering a cluster stays outside git on purpose, because the cluster Secret holds its credentials (`argocd cluster add <ctx> --name staging --label platform.charlmex.io/env=staging`); what runs on it is declared here. Locally, `kind-up.sh` registers ArgoCD's own cluster as `dev`. CI renders and validates staging and prod on every PR and deploys dev to kind.

**Profiles for small machines.** Components marked `heavy` in `platform/values.yaml` (Trivy, Loki, Alloy, SeaweedFS, Velero, cert-manager, CloudNativePG and its Barman plugin, Argo Rollouts and the demo tenant) are skipped on clusters labelled `platform.charlmex.io/profile=lite`. `PROFILE=lite scripts/kind-up.sh` saves about 2.5 GB on a laptop.

**Alerts for what the platform promises, routed nowhere yet.** kube-prometheus-stack brings the standard Kubernetes alerts; `base/observability/alerts.yaml` adds the platform's own: an ArgoCD app Degraded or stuck OutOfSync, Kyverno's fail-closed admission controller down, a fixable critical CVE running for over an hour (Trivy only reports vulnerabilities that have a fix, so each one is actionable), and logs no longer reaching Loki. Alertmanager is on, but every route ends at a `null` receiver until there is a real one to page, so alerts are visible in its UI without anyone being woken up by a laptop cluster.

**One login for everything, defined in git.** Keycloak is the platform's identity provider, and its realm (groups, demo users, one OIDC client per consumer) is a JSON file in this repo that Keycloak imports on start. ArgoCD and Grafana speak OIDC themselves and map Keycloak groups to their roles (`platform-admins` → admin, everyone else read-only). The UIs with no login of their own (Prometheus, Alertmanager, the Traefik dashboard, the SeaweedFS filer) sit behind oauth2-proxy through a Traefik ForwardAuth middleware, so adding a UI to SSO is one line on its route. Client secrets never touch git: they come from the secret store through External Secrets and fill placeholders in the realm file. On dev, Keycloak runs on an ephemeral database, so it always matches git. Staging and prod run it in production mode on PostgreSQL.

**Logs without privileged collectors.** Alloy reads pod logs through the Kubernetes API (`loki.source.kubernetes`) instead of mounting `/var/log` from every node, so it runs as one non-root Deployment with a read-only root filesystem and passes even the Restricted policies. On a large cluster a DaemonSet reading node files scales better; here, not needing hostPath is worth more. Loki runs in Monolithic mode on a 5 Gi volume with 72h retention.

**App of apps with sync waves that actually wait.** Traefik and Kyverno are wave `-1`; the IngressRoutes and policies that need their CRDs are wave `1`. ArgoCD stopped computing health for `Application` resources in v1.8, so by default waves only order the apply. `bootstrap/argocd/argocd-cm.yaml` restores the Application health check so wave `1` waits for wave `-1` to be healthy.

**Server-side apply.** kube-prometheus-stack and Kyverno ship CRDs too large for the `last-applied-configuration` annotation, so every chart app syncs with `ServerSideApply=true`.

**No secrets in git, but every secret declared in git.** `base/secrets/externalsecrets/` lists each Secret the platform needs as an `ExternalSecret`; External Secrets Operator fetches the values from the `platform` ClusterSecretStore. Staging and prod point that store at AWS Secrets Manager through IRSA, so no AWS keys exist anywhere. On dev it points at OpenBao, running in the cluster, which generated every value itself the first time it started: no script, CI job or person ever handles one. External Secrets logs in to OpenBao with its ServiceAccount and may read the platform's secrets and nothing else; a tenant gets its own role that can only create short-lived users in its own database. Swapping the backend changes one store file per environment and none of the ExternalSecrets.

**A secret manager that sets itself up.** OpenBao runs as three Raft nodes that unseal themselves with a static key and configure themselves from `base/openbao/init.hcl` on first start (mounts, Kubernetes auth, policies, roles, generated secrets), so there is no `bao operator init`, no root token and no unseal keys to hand around. Only `openbao-0` may initialize, and only if it finds no peer: with the config on every pod, the other two each started a cluster of their own instead of joining. Every request is in an audit log that ends up in Loki, and a NetworkPolicy lets only External Secrets, Prometheus and Traefik connect. People sign in to its UI at http://openbao.localhost with Keycloak: `platform-admins` get the operator policy, `developers` can list secret names but not read them. [docs/openbao.md](docs/openbao.md)

**Only CI-signed images of our own.** `verify-image-signatures` (a Kyverno `ImageValidatingPolicy`) admits images from `ghcr.io/charlmex/` only with a cosign keyless signature from a GitHub Actions workflow in a charlmex repo, on main, master or a tag, checked against the Rekor transparency log. There is no signing key to leak; a tag pushed from a laptop or a feature branch is refused; and admitted images are pinned to their digest. It fails closed: if the signature can't be checked, the Pod isn't admitted. Upstream images are covered by pinned charts and Trivy instead. [docs/signing-images.md](docs/signing-images.md) has the CI side.

**No insecure Traefik API.** The old setup ran Traefik with `--api.insecure=true`, which serves the API and dashboard unauthenticated. Now the dashboard is only bound to Traefik's internal entrypoint, which the Service does not expose; you reach it with a port-forward.

**Every app is fenced in by an AppProject.** ArgoCD's `default` project allows any repo, any namespace and any cluster-scoped kind, so it is emptied. Platform apps use the `platform` project in `bootstrap/projects.yaml`, which only allows the Helm repos of the pinned charts, only the platform namespaces, and an explicit list of cluster-scoped kinds (CRDs, ClusterRoles, webhooks, IngressClass, ValidatingPolicy...). A chart upgrade that suddenly wants a new cluster-scoped kind, or a PR that points an app at an unknown repo, fails the sync instead of slipping through. The root app, the ApplicationSet and the `platform-<env>` apps it generates use a separate `bootstrap` project that can only manage Applications, ApplicationSets and AppProjects in `argocd`. Platform apps may deploy to any registered cluster, but only into the platform namespaces.

**Backups are tested, not assumed.** Velero backs up what git can't recreate (volumes, anything made by hand) every night, to SeaweedFS in the cluster on dev and to another region on staging and prod. CI runs a restore drill on every PR: back up a namespace, delete it, restore it, check the data, print the time it took. SeaweedFS rather than MinIO because MinIO's community edition is in maintenance mode. [docs/backup-and-restore.md](docs/backup-and-restore.md) has the drill and the full-cluster-loss runbook.

**Dependency bumps arrive as PRs.** Renovate watches the chart versions in `platform/values.yaml` (and any per-environment overrides), the ArgoCD and kind node versions in `bootstrap/`, the GitHub Actions (pinned by digest) and the CLI versions in CI. Each bump is a PR that CI renders, validates and deploys to kind, so upgrading is reviewing a green PR and reading the changelog. The kind binary and node image are grouped, as are the Kyverno chart and CLI, because each pair has to move together.

**NodePort instead of LoadBalancer on kind.** kind has no cloud load balancer, so a `LoadBalancer` Service stays `<pending>` and ArgoCD reports Traefik as Progressing forever. NodePorts mapped to the host's 80/443 give the same experience locally.

## Kyverno policies

Written with the CEL-based `ValidatingPolicy` API (`policies.kyverno.io/v1`), since `ClusterPolicy` is deprecated as of Kyverno 1.19. System namespaces and Kyverno's own namespace are excluded.

| Policy | Mode | Why |
|---|---|---|
| `disallow-privileged-containers` | Deny | A privileged container is root on the node. Nothing on this platform needs it. |
| `disallow-latest-tag` | Deny | Images must name a tag or digest, and not `:latest`, so a rollback really rolls back. |
| `require-requests-limits` | Deny | Requests and a memory limit on every container, so the scheduler can pack nodes and one leaking pod can't OOM the node. Ran in Audit until the PolicyReports were clean (ArgoCD needed a kustomize patch, Grafana and Prometheus some sidecar values), then switched to Deny. |
| `require-run-as-non-root` | Audit | Pod Security Standards (Restricted). A container escape from UID 0 is root on the node. |
| `require-read-only-root-filesystem` | Audit | The running image stays the image that was scanned; writable paths become explicit `emptyDir` volumes. |
| `verify-image-signatures` | Deny | `ghcr.io/charlmex/*` must be cosign-signed by a charlmex GitHub Actions workflow (keyless, Rekor-logged). See [docs/signing-images.md](docs/signing-images.md). |
| `restrict-capabilities` | Audit | Restricted: drop `ALL`, add back at most `NET_BIND_SERVICE`. The default set includes `NET_RAW`, which allows spoofing inside the cluster network. |

The policies match Deployments, StatefulSets, DaemonSets, Jobs and CronJobs as well as Pods, so a bad workload is rejected when ArgoCD applies it (the error shows on the sync) rather than its ReplicaSet failing quietly later.

The three Restricted policies run in Audit on purpose: several upstream images still run as root with a writable filesystem, and enforcing them today would break those charts. The PolicyReports (`kubectl get polr -A`) are the to-do list, the same way they were for `require-requests-limits`. Measure, fix through values, then enforce.

Fixtures in `base/security/kyverno-policies/tests/` prove each policy passes good workloads and fails bad ones:

```bash
kyverno test base/security/kyverno-policies/tests
```

## Run it locally

Needs Docker, [kind](https://kind.sigs.k8s.io/) v0.33 and kubectl v1.36 to v1.38, about 7 GB of *available* memory (5 GB with `PROFILE=lite`; add about 1 GB for `AI=1` and 1.5 GB for `RANCHER=1`), and free host ports 80 and 443. Below that the node swaps, and slow starters such as Keycloak and Kyverno restart in a loop: use `PROFILE=lite`, or switch a running cluster with `kubectl -n argocd label secret cluster-dev platform.charlmex.io/profile=lite --overwrite`. For the full step-by-step version, with what each stage does, how to verify it, how to test the policies and a troubleshooting table, see [docs/local-walkthrough.md](docs/local-walkthrough.md).

```bash
scripts/kind-up.sh             # or PROFILE=lite scripts/kind-up.sh on a small machine
scripts/wait-for-apps.sh
```

The profile and the two add-ons are independent switches, so any combination works in one command, for example both add-ons on the full platform:

```bash
RANCHER=1 AI=1 scripts/kind-up.sh
```

How much to give Docker (Docker Desktop's or WSL's memory and CPU limit), by combination:

| Command | Free memory needed | Docker memory limit | CPUs |
|---|---|---|---|
| `PROFILE=lite scripts/kind-up.sh` | about 5 GB | 8 GB | 4 |
| `scripts/kind-up.sh` | about 7 GB | 12 GB | 4, 6 is smoother |
| `AI=1 scripts/kind-up.sh` | about 8 GB | 12 GB | 6 |
| `RANCHER=1 scripts/kind-up.sh` | about 8.5 GB | 12 GB | 6 |
| `RANCHER=1 AI=1 scripts/kind-up.sh` | about 9.5 GB | 16 GB | 8 |
| `PROFILE=lite RANCHER=1 AI=1 scripts/kind-up.sh` | about 7.5 GB | 12 GB | 6 |

The memory figures add up each component's requests and what it settles at once running; the CPU column is from experience rather than measured. Startup is the CPU peak: Keycloak, Kyverno, Rancher and Open WebUI all start at once, and a full profile plus the AI add-on on a 4-CPU, 11 GB machine kept the node CPU-starved and restarting pods (the [AI assistant's own diagnosis](docs/ai-assistant.md#what-it-looks-like) of exactly that). CI tests each add-on on its own (lite profile plus Rancher, lite profile plus AI), not both together.

You can turn an add-on on or off later without recreating the cluster: `kubectl -n argocd label secret cluster-dev addons.platform.charlmex.io/ai=true --overwrite` (or `rancher`, or `=false` to remove it).

Then open any of these and log in with Keycloak as `platform-admin` (password: `scripts/bao.sh kv get -field=platform-admin platform/sso-users`):

| What | URL |
|---|---|
| ArgoCD | http://argocd.localhost |
| Grafana | http://grafana.localhost |
| Prometheus | http://prometheus.localhost |
| Alertmanager | http://alertmanager.localhost |
| Traefik dashboard | http://traefik.localhost/dashboard/ |
| SeaweedFS (backup files) | http://seaweedfs.localhost |
| Keycloak admin console | http://keycloak.localhost/admin |

`*.localhost` resolves to 127.0.0.1 in browsers and curl, so no `/etc/hosts` edits are needed for these. For the velero and argocd CLIs run `scripts/install-tools.sh`. [docs/accessing-the-platform.md](docs/accessing-the-platform.md) covers every UI and CLI, the users and groups, break-glass logins, what is exposed on staging and prod, and the S3 API.

To test a branch instead of `main`:

```bash
REVISION=my-branch scripts/kind-up.sh
```

Tear down with `kind delete cluster --name platform`.

## Add a staging or prod cluster

From a machine with the cluster's kube context and the `argocd` CLI logged in to this ArgoCD:

```bash
argocd cluster add <kube-context> --name staging --label platform.charlmex.io/env=staging
```

The ApplicationSet picks the label up and creates `platform-staging`, which deploys every component with `platform/envs/staging.yaml` and `values/staging/`. Change the example domain in `base/networking/ingressroute-overlays/<env>/` first, and give the cluster a default StorageClass (Prometheus gets a persistent volume outside dev).

## Validate without a cluster

Needs helm, yq, kubectl, kubeconform, kube-linter and the kyverno CLI. Renders and checks all three environments.

```bash
scripts/validate.sh
```

## Upgrading a component

1. Bump the chart's `version` in `platform/values.yaml` (Renovate opens this PR for you).
2. Read the chart's changelog for renamed values and adjust `values/<chart>.yaml` and any `values/<env>/<chart>.yaml`.
3. CI renders the new version for every environment, validates it, and deploys dev to kind.
4. To let staging run it before prod, put the new version under that component in `platform/envs/staging.yaml` first, and move it to `platform/values.yaml` once it has proven itself.

## Next steps

- Versioned releases (tags and release notes), so an organisation that adopts the platform can take upstream improvements when it chooses: [Adopting this platform](docs/adopting-this-platform.md#roadmap).
- Move the Restricted policies to Deny once the charts set a securityContext through values.
- Loki on object storage for staging and prod, and a real Alertmanager receiver.
- Route Alertmanager to a real receiver, with its webhook URL as an ExternalSecret.
- Issuers for real certificates on the staging and prod ingress (cert-manager is installed).
- keycloak-config-cli to keep the staging and prod realms in step with `platform-realm.json` after the first import.
