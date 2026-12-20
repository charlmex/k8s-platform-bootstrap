# How it's built

This repo is the finished platform: one command, and ArgoCD builds everything
from git. That's on purpose. It's for people who want a working cluster with
SSO, policy, secrets, observability and backups now, without assembling it
piece by piece.

This page is the map of what you get. For each component it explains what it
does, why it was chosen, and where it lives in the repo. If you'd rather build
the pieces yourself, typing each command and seeing why it's there, follow the
step-by-step learning paths linked along the way.

- [Learn it step by step](#learn-it-step-by-step)
- [How the platform comes up](#how-the-platform-comes-up)
- [The components](#the-components)
  - [1. The cluster](#1-the-cluster)
  - [2. GitOps: ArgoCD, one ApplicationSet, sync waves](#2-gitops-argocd-one-applicationset-sync-waves)
  - [3. Ingress: Traefik](#3-ingress-traefik)
  - [4. Secrets: External Secrets and OpenBao](#4-secrets-external-secrets-and-openbao)
  - [5. Single sign-on: Keycloak and oauth2-proxy](#5-single-sign-on-keycloak-and-oauth2-proxy)
  - [6. Cluster management: Rancher (add-on)](#6-cluster-management-rancher-add-on)
  - [7. Tenants: where teams deploy](#7-tenants-where-teams-deploy)
  - [8. Policy and image signing: Kyverno and cosign](#8-policy-and-image-signing-kyverno-and-cosign)
  - [9. Metrics, logs and alerts](#9-metrics-logs-and-alerts)
  - [10. What tenant apps build on: Postgres, certificates, canaries](#10-what-tenant-apps-build-on-postgres-certificates-canaries)
  - [11. Backups: Velero and SeaweedFS](#11-backups-velero-and-seaweedfs)
  - [12. Hardening](#12-hardening)
  - [13. CI and upgrades](#13-ci-and-upgrades)
  - [14. AI assistant (add-on)](#14-ai-assistant-add-on)

## Learn it step by step

These are hands-on tutorials and smaller projects. Each builds one part of
what this platform has, by hand, explaining every step.

| If you want to learn | Follow | Matches here |
|---|---|---|
| Building a cluster, then giving teams their own isolated space on it: Capsule tenants with node pools, quotas, limits and network policies, and team members deploying apps and Helm charts into their own namespaces | [k8s-multi-tenancy-lab](https://github.com/charlmex/k8s-multi-tenancy-lab), chapters [1](https://github.com/charlmex/k8s-multi-tenancy-lab/blob/main/tutorial/01-create-the-cluster.md) to [6](https://github.com/charlmex/k8s-multi-tenancy-lab/blob/main/tutorial/06-quotas-and-network-policies.md) | [The cluster](#1-the-cluster), [Tenants](#7-tenants-where-teams-deploy) |
| What a shared cluster can't isolate (CRDs, webhooks), and vcluster for experiments | k8s-multi-tenancy-lab, chapters [7](https://github.com/charlmex/k8s-multi-tenancy-lab/blob/main/tutorial/07-what-a-tenant-cannot-isolate.md) and [8](https://github.com/charlmex/k8s-multi-tenancy-lab/blob/main/tutorial/08-experiments-in-a-virtual-cluster.md) | Why this platform's [environments are clusters](#2-gitops-argocd-one-applicationset-sync-waves) |
| Logging in to Kubernetes with Keycloak, OIDC and LDAP groups | k8s-multi-tenancy-lab, chapter [9](https://github.com/charlmex/k8s-multi-tenancy-lab/blob/main/tutorial/09-log-in-with-keycloak-and-ldap.md) | [Single sign-on](#5-single-sign-on-keycloak-and-oauth2-proxy) |
| Team self-service: namespaces in Rancher, deployments through locked-down ArgoCD projects | [argocd-self-service-platform](https://github.com/charlmex/argocd-self-service-platform) | [Rancher](#6-cluster-management-rancher-add-on), [Tenants](#7-tenants-where-teams-deploy) |
| Metrics, logs, alerts and dashboards delivered by ArgoCD | [k8s-observability-platform](https://github.com/charlmex/k8s-observability-platform) | [Metrics, logs and alerts](#9-metrics-logs-and-alerts) |
| The reasoning behind each decision, and the problems hit on the way | [platform-engineering-handbook](https://github.com/charlmex/platform-engineering-handbook): [ADRs](https://github.com/charlmex/platform-engineering-handbook/tree/main/docs/architecture/decisions), [troubleshooting](https://github.com/charlmex/platform-engineering-handbook/tree/main/docs/troubleshooting) | Every section below |

To run this platform locally and check each stage, see
[local-walkthrough.md](local-walkthrough.md).

## How the platform comes up

`scripts/kind-up.sh` does only four things by hand. ArgoCD does the rest.

```mermaid
flowchart TB
  script["scripts/kind-up.sh"] --> kind["1. kind cluster<br/>bootstrap/kind-config.yaml"]
  script --> argocd["2. ArgoCD<br/>bootstrap/argocd/"]
  script --> seed["3. OpenBao unseal key<br/>openbao namespace"]
  script --> root["4. Register cluster as dev, apply root app<br/>bootstrap/root-app.yaml"]
  root --> appset["platform ApplicationSet<br/>bootstrap/platform-appset.yaml"]
  appset --> app["platform-dev app of apps<br/>platform/ chart + envs/dev.yaml"]
  app --> waves["One Application per component<br/>in sync waves -3 to 4"]
```

The waves, from `platform/values.yaml`. Each wave waits for the previous one
to be Healthy, not just applied:

| Wave | Components | Why here |
|---|---|---|
| -3 | OpenBao's config | Its pods mount it |
| -2 | OpenBao, External Secrets | Later charts read the Secrets they create |
| -1 | secret store, Traefik, Kyverno, Keycloak realm | CRD providers and the realm Keycloak imports |
| 0 | kube-prometheus-stack, Keycloak, ArgoCD's OIDC secret, SeaweedFS | Need the CRDs from wave -1 |
| 1 | Trivy, Loki, platform alerts, Velero, cert-manager, CloudNativePG, Argo Rollouts, oauth2-proxy, Kyverno policies, IngressRoutes, Rancher (add-on) | Need ServiceMonitor, IngressRoute or policy CRDs, or Keycloak running |
| 2 | Alloy, Barman Cloud plugin, demo tenant onboarding, Rancher config | Need Loki, cert-manager, or Rancher up |
| 3 | demo-app | Needs its namespace, Postgres and Rollouts |
| 4 | demo team's database logins | OpenBao creates them in demo-app's database |

## The components

Each section follows the same shape: **what** it does, **why** this choice,
**where** it is in the repo, and where to **learn** more.

### 1. The cluster

- **What:** a single-node kind cluster running Kubernetes 1.37, with
  Traefik's NodePorts 30080 and 30443 mapped to the host's ports 80 and 443,
  so `http://*.localhost` works without port-forwards.
- **Why:** kind runs anywhere Docker does, and starts clean every time. CI uses
  the same config, so what passes in CI is what you run. Staging and prod are
  real clusters registered with ArgoCD (see [Add a staging or prod cluster](../README.md#add-a-staging-or-prod-cluster)).
- **Where:** `bootstrap/kind-config.yaml`, `scripts/kind-up.sh`.
  `PROFILE=lite` skips the heavy components to save about 2.5 GB.
- **Learn:** k8s-multi-tenancy-lab [chapter 1](https://github.com/charlmex/k8s-multi-tenancy-lab/blob/main/tutorial/01-create-the-cluster.md)
  builds a multi-node kind cluster with node pools, step by step.

### 2. GitOps: ArgoCD, one ApplicationSet, sync waves

- **What:** ArgoCD installs and keeps every component in sync with this repo.
  One root app creates an ApplicationSet, which creates a `platform-<env>`
  app of apps for every cluster labelled `platform.charlmex.io/env`. That app
  renders `platform/` (a small Helm chart) into one Application per component.
- **Why:** one definition for dev, staging and prod, where environments differ
  only in `platform/envs/<env>.yaml` and `values/<env>/`. Charts come straight
  from upstream at a pinned version (multi-source), so an upgrade is a
  one-line diff. Environments are separate clusters, not namespaces, because
  tools like Kyverno and the Prometheus Operator install cluster-wide CRDs and
  webhooks that can't be upgraded per namespace.
- **Where:** `bootstrap/` (ArgoCD install, root app, ApplicationSet,
  AppProjects), `platform/values.yaml` (the component list),
  `platform/envs/`, `values/`.
- **Learn:** [ADR-0001 App of apps](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0001-argocd-app-of-apps.md),
  [ADR-0007 Environments as clusters](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0007-environments-as-clusters-with-one-applicationset.md),
  and for the opposite trade-off (one shared cluster with tenants),
  [ADR-0009](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0009-one-shared-cluster-per-network-with-capsule-tenants.md)
  and k8s-multi-tenancy-lab [chapter 7](https://github.com/charlmex/k8s-multi-tenancy-lab/blob/main/tutorial/07-what-a-tenant-cannot-isolate.md).

### 3. Ingress: Traefik

- **What:** routes `argocd.localhost`, `grafana.localhost` and the other UIs to
  their services. On staging and prod only ArgoCD and Grafana are exposed, on
  their own domain over HTTPS.
- **Why:** Traefik's `IngressRoute` and middlewares make SSO one line per route
  (the `sso` ForwardAuth middleware). Its dashboard is bound to an internal
  entrypoint, not served unauthenticated.
- **Where:** `values/traefik.yaml`, `values/<env>/traefik.yaml`,
  `base/networking/`.

### 4. Secrets: External Secrets and OpenBao

- **What:** every Secret the platform needs is declared in git as an
  `ExternalSecret`. External Secrets Operator fetches the values from a store
  called `platform`. On dev that store is OpenBao: three Raft nodes that unseal
  themselves, configure themselves from git on first start and generate every
  secret value themselves. Tenants get one-hour Postgres users from it.
- **Why:** nothing secret is ever committed, but you can still see in git which
  secrets exist and who uses them. OpenBao gives dev a real secret manager with
  per-consumer policies, an audit log and dynamic credentials, without a cloud
  account. Staging and prod point the same store name at AWS Secrets Manager
  through IRSA, with no AWS keys anywhere.
- **Where:** `base/secrets/` (ExternalSecrets, and one store per backend),
  `values/openbao.yaml`, `base/openbao/` (self-initialization, policies,
  database SQL), `scripts/bao.sh`, [openbao.md](openbao.md).
- **Learn:** [ADR-0004](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0004-secrets-with-external-secrets-operator.md),
  [ADR-0010](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0010-openbao-as-the-secret-manager.md),
  [OpenBao: self-initialization split the Raft cluster](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/troubleshooting/openbao-self-init-split-raft-cluster.md),
  OpenBao's [self-initialization](https://openbao.org/docs/configuration/self-init/)
  and [database engine](https://openbao.org/docs/secrets/databases/postgresql/) docs.

### 5. Single sign-on: Keycloak and oauth2-proxy

- **What:** one Keycloak realm for every UI. ArgoCD, Grafana and Rancher speak
  OIDC and map Keycloak groups to roles (`platform-admins` are admins,
  `developers` get less). UIs with no login of their own (Prometheus,
  Alertmanager, Traefik, SeaweedFS) sit behind oauth2-proxy.
- **Why:** one account and one place to grant or remove access. The realm is a
  JSON file in git that Keycloak imports on start, so users, groups and clients
  are reviewed like code. Client secrets come from External Secrets.
- **Where:** `base/identity/realm/platform-realm.json`,
  `base/identity/argocd/`, `values/keycloak.yaml`, `values/oauth2-proxy.yaml`,
  `bootstrap/argocd/argocd-rbac-cm.yaml`. Logins and users:
  [accessing-the-platform.md](accessing-the-platform.md).
- **Learn:** k8s-multi-tenancy-lab [chapter 9](https://github.com/charlmex/k8s-multi-tenancy-lab/blob/main/tutorial/09-log-in-with-keycloak-and-ldap.md)
  sets up Keycloak with LDAP groups and kubectl OIDC logins by hand.
  [ADR-0002 Keycloak realm design](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0002-keycloak-realm-design.md),
  [Keycloak SSO fails outside the browser](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/troubleshooting/keycloak-sso-fails-outside-the-browser.md).

### 6. Cluster management: Rancher (add-on)

- **What:** `RANCHER=1 scripts/kind-up.sh` adds Rancher, logging in with the
  same Keycloak realm. Teams create namespaces in their Rancher Project, and
  ArgoCD deploys into them.
- **Why:** ArgoCD answers "what runs here", Rancher answers "who may do what on
  which cluster" and gives a UI for people who don't live in kubectl. It's an
  add-on because it costs about 1.5 GB.
- **Where:** `base/rancher/`, `values/rancher.yaml`, [rancher.md](rancher.md).
- **Learn:** [argocd-self-service-platform](https://github.com/charlmex/argocd-self-service-platform),
  [ADR-0008](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0008-rancher-for-cluster-access-next-to-argocd.md),
  [Namespace-first self-service](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/namespace-first-self-service.md).

### 7. Tenants: where teams deploy

- **What:** each team gets a namespace with a ResourceQuota and LimitRange (the
  `demo` team: 2 CPU and 2 Gi requested, 4 Gi memory limit), the secrets it
  may use, and its own ArgoCD apps. `apps/demo-app` is a full example: a Go
  API on Postgres, shipped as a signed image and a canary.
- **Why:** two owners, two AppProjects. The platform team owns onboarding
  (namespace, quota, secrets) through `tenant-onboarding`. The team owns its
  app through `tenants`, which may only create workload kinds in the team's
  namespace, never cluster-scoped resources or quotas.
- **Where:** `base/tenants/<team>/`, `apps/demo-app/`, the `tenant-*`
  entries in `platform/values.yaml`, `bootstrap/projects.yaml`,
  [tenants.md](tenants.md) (onboarding a new team, releasing, recovery).
- **Learn:** k8s-multi-tenancy-lab chapters
  [3](https://github.com/charlmex/k8s-multi-tenancy-lab/blob/main/tutorial/03-create-the-tenants.md) to
  [6](https://github.com/charlmex/k8s-multi-tenancy-lab/blob/main/tutorial/06-quotas-and-network-policies.md)
  do the same job with Capsule on one shared cluster: tenants with quotas,
  limits and network policies, then team members deploying apps and a Helm
  chart into their own namespaces.
  [ADR-0003 Tenant isolation with AppProjects](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0003-tenant-isolation-with-argocd-appprojects.md).

### 8. Policy and image signing: Kyverno and cosign

- **What:** Kyverno checks every workload on admission: no privileged
  containers, no `:latest`, requests and limits required (these deny), and
  the Pod Security Restricted rules (audit for now). Images from
  `ghcr.io/charlmex/` are admitted only if a charlmex GitHub Actions workflow
  signed them with cosign keyless. Trivy Operator scans what runs.
- **Why:** policy is the guard rail that lets teams self-serve. Rules start in
  Audit, the PolicyReports become the to-do list, then they switch to Deny.
  Keyless signing means there is no key to leak.
- **Where:** `base/security/kyverno-policies/` (with `kyverno test` fixtures in
  `tests/`), `values/kyverno.yaml`, `values/trivy-operator.yaml`,
  [signing-images.md](signing-images.md), `.github/workflows/demo-app.yaml`.
- **Learn:** [ADR-0005](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0005-keyless-image-signature-verification.md),
  [Cluster security with Trivy, Kyverno and RBAC](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/security/cluster-security-trivy-kyverno-rbac.md).

### 9. Metrics, logs and alerts

- **What:** kube-prometheus-stack (Prometheus, Alertmanager, Grafana), Loki
  for logs, and Alloy shipping every pod's logs to Loki. Platform alerts cover
  ArgoCD drift, Kyverno down, fixable critical CVEs and the log pipeline.
- **Why:** Alloy reads logs through the Kubernetes API, so it needs no
  privileged hostPath DaemonSet and passes the Restricted policies. Alerts are
  routed to a `null` receiver until there is a real one, so they're visible
  without paging anyone.
- **Where:** `values/kube-prometheus-stack.yaml`, `values/loki.yaml`,
  `values/alloy.yaml`, `base/observability/`.
- **Learn:** [k8s-observability-platform](https://github.com/charlmex/k8s-observability-platform),
  [Kubernetes logging: Promtail to Alloy](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/observability/kubernetes-logging-loki-promtail-to-alloy.md).

### 10. What tenant apps build on: Postgres, certificates, canaries

- **What:** CloudNativePG gives a team a Postgres database from one `Cluster`
  resource, with backups and point-in-time recovery through the Barman Cloud
  plugin. cert-manager issues the certificates the plugin needs. Argo Rollouts
  ships a release as a canary and rolls it back if Prometheus sees errors.
- **Why:** these are what a team would otherwise build badly on its own. The
  platform offers them once, and `demo-app` proves they work together.
- **Where:** `values/cloudnative-pg.yaml`, `values/plugin-barman-cloud.yaml`,
  `values/cert-manager.yaml`, `values/argo-rollouts.yaml`,
  `apps/demo-app/deploy/`.

### 11. Backups: Velero and SeaweedFS

- **What:** Velero backs up what git can't recreate (volumes, anything made by
  hand) every night. On dev it writes to SeaweedFS
  in the cluster, on staging and prod to object storage in another region.
- **Why:** a backup you haven't restored is a guess, so CI runs a
  backup-delete-restore drill on every PR. SeaweedFS instead of MinIO because
  MinIO's community edition is in maintenance mode.
- **Where:** `values/velero.yaml`, `values/<env>/velero.yaml`,
  `values/seaweedfs.yaml`, `base/backup/`,
  [backup-and-restore.md](backup-and-restore.md).
- **Learn:** [ADR-0006](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0006-backups-with-velero-and-a-restore-drill.md),
  [Velero: backup location unavailable](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/troubleshooting/velero-backup-location-unavailable-nosuchbucket.md).

### 12. Hardening

Not one component, but choices across all of them:

- ArgoCD's `default` AppProject is emptied, and every app runs in a project
  that allows only known repos, namespaces and cluster-scoped kinds
  (`bootstrap/projects.yaml`).
- Every container has requests and limits, enforced by Kyverno, with patches
  where upstream sets none (`bootstrap/argocd/resources.yaml`).
- No insecure Traefik API, no secrets in git, only signed images of our own.
- Falco and Longhorn are listed in `platform/values.yaml` but off,
  because each needs something a laptop kind cluster lacks.

### 13. CI and upgrades

- **What:** every PR renders and validates all three environments, lints our
  manifests, unit tests the policies, then deploys the whole platform to a
  fresh kind cluster and checks it end to end: SSO logins with the right
  roles, the tenant canary, image signatures, and the restore drill. Renovate
  opens a PR for every chart, image and tool bump.
- **Why:** with this many moving parts, only deploying all of it proves it
  works. An upgrade becomes reviewing a green PR.
- **Where:** `.github/workflows/validate.yaml`, `scripts/validate.sh`,
  `scripts/render.sh`, `renovate.json`.
- **Learn:** [Deploy the whole platform in CI](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/lessons-learned/deploy-the-whole-platform-in-ci.md).

### 14. AI assistant (add-on)

- **What:** `AI=1 scripts/kind-up.sh` adds Open WebUI at http://chat.localhost,
  logging in with Keycloak, whose model answers by calling MCP servers: a
  read-only Kubernetes one, Grafana's as a Viewer, and the team's Outline
  when it's configured.
- **Why:** most of an incident is finding the right question to ask, and a
  model that can run the query itself gets there faster. The value is in
  the guard rails more than the chat: read-only identities, write tools not
  even offered, NetworkPolicies, every tool call in Loki, and a model chosen
  by what data may leave the network. It's an add-on because it costs about
  1 GB and needs a model you bring.
- **Where:** `base/ai/`, `values/open-webui.yaml`, `values/grafana-mcp.yaml`,
  [ai-assistant.md](ai-assistant.md).
- **Learn:** [ADR-0011 AI assistant guard rails](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0011-ai-assistant-guardrails.md),
  [Grafana and LLMs](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/observability/grafana-and-llms.md),
  and the [Snowstorm LLM lab](https://github.com/charlmex/Snowstorm-Terminology-Server/blob/main/docs/llm-local-lab.md)
  for an MCP server built for one domain.
