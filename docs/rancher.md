# Rancher (add-on)

Rancher is the platform's cluster management UI. It runs on the hub, next to ArgoCD. People log in with Keycloak, see the clusters and their workloads, and create namespaces in their team's Rancher Project. ArgoCD then deploys into those namespaces. Why it's built this way, and what it costs: [ADR-0008](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0008-rancher-for-cluster-access-next-to-argocd.md).

It's an add-on, so the default dev platform doesn't include it. It adds about 1.5 GB of memory and a few minutes to the first sync.

## Turning it on

```bash
RANCHER=1 scripts/kind-up.sh                 # new cluster, or re-run on an existing one
RANCHER=1 PROFILE=lite scripts/kind-up.sh    # Rancher on the lite profile, about 6.5 GB in total
scripts/wait-for-apps.sh
```

`kind-up.sh` labels the cluster `addons.platform.charlmex.io/rancher=true`. The ApplicationSet passes that label to the platform chart, which then creates two more apps:

| App | What | Wave |
|---|---|---|
| `dev-rancher` | the `rancher` chart (`values/rancher.yaml`) in `cattle-system`, through the `platform` AppProject | 1 |
| `dev-rancher-config` | `base/rancher/`: Keycloak login, admin binding, default role, IngressRoute, through its own `rancher` AppProject | 2 |

To turn it off, re-run `kind-up.sh` without `RANCHER=1`. ArgoCD prunes both apps, and the chart's post-delete hook removes the namespaces Rancher created.

On first start Rancher installs Fleet and its webhook, which takes 3 to 5 minutes before `dev-rancher` goes Healthy.

## Logging in

Open http://rancher.localhost and choose **Log in with Keycloak**. The users and passwords are the same as everywhere else ([accessing-the-platform.md](accessing-the-platform.md)).

| Keycloak group | In Rancher | Where it's set |
|---|---|---|
| `platform-admins` | global role `admin`: everything | `base/rancher/roles.yaml` (GlobalRoleBinding on `keycloakoidc_group://platform-admins`) |
| `developers` | global role `user-base`: can log in and sees nothing until a Project grants access | `base/rancher/roles.yaml` makes `user-base` the default for new users, instead of Rancher's `user` |
| anyone else in the realm | cannot log in | `accessMode: restricted` in `base/rancher/auth.yaml` |

Rancher also lets in anyone who is a member of a Project or cluster, even if their group isn't on the allowed list. That's how team groups get in through the self-service flow.

The local `admin` user is the break-glass login if Keycloak is down. Rancher generates its first password and asks you to change it on first use:

```bash
kubectl -n cattle-system get secret bootstrap-secret -o jsonpath='{.data.bootstrapPassword}' | base64 -d; echo
```

## Teams, Projects and namespaces

This is the flow it's here for. The Projects themselves, and who is a member, come from [argocd-self-service-platform](https://github.com/charlmex/argocd-self-service-platform), not from this repo.

1. A team has a Rancher Project in the `local` cluster (named `p-<team>`, display name `<team>`) and an ArgoCD AppProject with the same scope. Its Keycloak group is bound to the Project as `project-member`.
2. A developer logs in to Rancher and creates the namespace they need, inside their Project. The Project's quota applies to it.
3. Their ArgoCD Application syncs into that namespace. The tenant AppProject still can't create namespaces itself ([ADR-0003](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0003-tenant-isolation-with-argocd-appprojects.md)), so Rancher is the only place a team's namespace can come into existence.

The Kyverno policies apply to those namespaces like any other. Only Rancher's own system namespaces (`cattle-system`, `cattle-fleet-*`, the CAPI ones) are exempt, like `kube-system`.

## How it's configured, and why

- **Chart `rancher` 2.16.0 from the `latest` channel.** The chart refuses to install on a Kubernetes newer than it supports. kind's node is 1.37, and 2.16 is the first release that accepts it. Move the repo URL to `.../server-charts/stable` (in `platform/values.yaml` and `bootstrap/projects.yaml`) once 2.16 is promoted there. Upgrading kind's node image and Rancher have to go together.
- **`tls: external`, no Ingress, no cert-manager.** TLS ends at Traefik like every other UI, so Rancher needs no certificate of its own. The route is `base/rancher/route.yaml`.
- **Features off: `turtles`, `continuous-delivery`.** The hub imports clusters and doesn't provision them, so Cluster API isn't needed. ArgoCD is the one GitOps engine, so Fleet's GitRepos are off (Fleet itself still runs for Rancher's agents).
- **Auth as code.** `base/rancher/auth.yaml` is the `keycloakoidc` AuthConfig that the "Auth Provider" form would otherwise write. Rancher creates it on first start, and ArgoCD sets our fields with server-side apply and never prunes it. The client secret is in the `sso-clients` entry of the secret store (key `rancher`). External Secrets copies it to `cattle-global-data/keycloakoidcconfig-clientsecret` for Rancher, and into Keycloak's environment for the realm's `rancher` client.
- **Server URL** comes from `CATTLE_SERVER_URL` in `values/rancher.yaml`, so the first-login screen doesn't ask for it.

## Staging and prod

Rancher doesn't run there (`enabled: false` in their env files). It runs once, on the hub. To manage staging or prod from it, import the cluster in Rancher (**Cluster Management → Import Existing**), which installs Rancher's `cattle-cluster-agent` on that cluster. The hub's Rancher needs a real domain with HTTPS for that, because agents on other clusters connect back to it.

## CI

The `rancher` job in `.github/workflows/validate.yaml` runs in parallel with the full-platform job, on the lite profile with this add-on. It waits for every app to be Synced and Healthy. Then it logs in through Keycloak as a browser would, as both demo users. `platform-admin` must see the `local` cluster, which proves the admin binding. `developer` must see no cluster and hold only `user-base`.

## Troubleshooting

| Symptom | Likely cause |
|---|---|
| `dev-rancher` fails with `chart requires kubeVersion` | the kind node is newer than the Rancher chart supports. Bump the chart, or pin an older node image |
| No "Log in with Keycloak" button | `dev-rancher-config` hasn't synced (it waits for `dev-rancher` to be Healthy). Run `kubectl get authconfig keycloakoidc -o yaml` |
| Keycloak says `Invalid parameter: redirect_uri` | the realm has no `rancher` client yet. Keycloak imports the realm only on start: `kubectl -n identity rollout restart statefulset keycloak` |
| Login comes back with "not authorized" | the user isn't in `platform-admins` or `developers` and isn't a member of any Project |
| Keycloak login fails with `invalid_client` | `sso-clients` has no `rancher` key: re-run `kind-up.sh`, then restart Keycloak |
