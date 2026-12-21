# Adopting this platform

How an organisation takes this platform, runs it, extends it and lets its
teams ship on it. The reasoning is in ADR-0013 of the
[platform-engineering-handbook](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0013-adoption-model-platform-repo-and-app-repos.md).
What still separates it from production is in
[ADR-0012](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0012-production-readiness-of-the-bootstrap-platform.md).

## The model in one picture

```mermaid
flowchart LR
  up["upstream<br/>k8s-platform-bootstrap<br/>tagged releases"]
  plat["your platform repo<br/>owned by the platform team"]
  apps["app repos<br/>one per team, owned by the team"]
  argo["ArgoCD on your cluster"]
  up -- "merge a release tag" --> plat
  plat -- "everything the cluster runs" --> argo
  apps -- "the team's workloads,<br/>in its own namespaces" --> argo
  plat -. "onboarding: namespace, quota,<br/>Keycloak group, AppProject" .-> apps
```

| Who | Owns | Changes it by |
|---|---|---|
| Platform team | Your copy of this repo: components, versions, policies, SSO, secrets, tenant onboarding | A pull request to the platform repo |
| Each app team | Its own app repo: Deployments or Rollouts, Services, routes, its database, dashboards and alerts | A pull request to its app repo |
| Upstream (this repo) | The base platform and its releases | Tagged releases you choose when to take |

The line between the platform team and an app team is the **onboarding
request**: a namespace, a quota, the secrets the team may use, a Keycloak
group and an ArgoCD project that reads only the team's repos.

## Day 0: once per cluster

`scripts/kind-up.sh` does only what can't come from git: create the cluster
(kind only), install ArgoCD, write OpenBao's unseal key, and register the
cluster and the root app. On a cluster you already have:

```bash
kubectl config use-context <your-cluster>
SKIP_CLUSTER=1 scripts/kind-up.sh
```

After that you don't run it again. Everything else is a commit to the
platform repo, and ArgoCD rolls it out.

Today the script registers every cluster as `dev`. Registering staging and
prod, and the other kind-only assumptions, are the first step of ADR-0012.

## Making the copy yours

1. Create your platform repo from this one (fork, or "Use this template").
2. Point it at itself. The repo URL is in `platform/values.yaml`
   (`repoURL`), `bootstrap/root-app.yaml`, `bootstrap/platform-appset.yaml`
   and `bootstrap/projects.yaml` (`sourceRepos`):
   ```bash
   grep -rl 'charlmex/k8s-platform-bootstrap' platform bootstrap |
     xargs sed -i 's#charlmex/k8s-platform-bootstrap#<org>/<platform-repo>#g'
   ```
3. Set your domain, secret store and storage in `platform/envs/<env>.yaml`
   and `values/<env>/`.
4. Keep your own changes in `platform/envs/<env>.yaml`, `values/<env>/`
   and new components. The fewer shared files you edit, the smaller each
   upstream merge is.

## Adding a tool

A tool is a component, never a change to the script. Add it to
`components` in `platform/values.yaml` and give it a values file:

```yaml
  my-tool:
    enabled: true
    wave: 1                 # after whatever it needs
    namespace: my-tool
    chart:
      repoURL: https://charts.example.com
      name: my-tool
      version: 1.2.3
```

`values/my-tool.yaml` holds the settings for every environment,
`values/<env>/my-tool.yaml` the per-environment ones. To run it on some
clusters only, make it an add-on the way Rancher and the AI assistant are:
`addon: my-tool` on the component, `my-tool: false` under `addons` in
`platform/values.yaml`, an `addons.my-tool` parameter in
`bootstrap/platform-appset.yaml`, and the label
`addons.platform.charlmex.io/my-tool=true` on the clusters that run it. If it needs a namespace or kinds the `platform` AppProject
doesn't allow, add them in `bootstrap/projects.yaml`. Then run
`scripts/validate.sh`, open a PR, and CI deploys it to kind.

## Onboarding a team

The platform team adds the team's onboarding: its namespace, quota and the
secrets it may use under `base/tenants/<team>/`, a Keycloak group, and an
ArgoCD project for it ([tenants.md](tenants.md#onboarding-a-new-team) has
the steps). From then on, the team works in its own repo and deploys to its
namespaces through ArgoCD, within Kyverno's policies.

[argocd-self-service-platform](https://github.com/charlmex/argocd-self-service-platform)
shows the full self-service version: a team creates its own namespaces in its
Rancher project and deploys into them with its own AppProject, with no ticket.

Today the example team's app, `apps/demo-app/deploy/`, still lives in this
repo, and the `tenants` project reads only this repo. Moving it to a team
repo is on the roadmap below.

## Taking upgrades

Upstream publishes tagged releases with notes on what changed and what to do.
To take one:

```bash
git remote add upstream https://github.com/charlmex/k8s-platform-bootstrap.git
git fetch upstream --tags
git checkout -b platform-v1.2.0 && git merge v1.2.0
```

Merge it, then pin `revision` in `platform/envs/staging.yaml` to the merge
commit or your own tag, let staging run it, and move prod to the same
revision. Single chart upgrades follow
[Upgrading a component](../README.md#upgrading-a-component).

Releases aren't tagged yet. That is on the roadmap below.

## Roadmap

- **Versioned releases:** semantic version tags and release notes, starting
  with `v1.0.0` once the prod overlay (ADR-0012) is in.
- **One repo URL:** set the platform repo's URL in one value instead of four
  files.
- **Register any environment:** `ENV=staging|prod` in `kind-up.sh`, and no
  dev-only steps on other clusters (ADR-0012).
- **Teams in their own repos:** a team's AppProject reads the team's repo,
  and the demo app moves to one, as the example to copy.
