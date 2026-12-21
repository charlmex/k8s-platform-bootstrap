# Screenshots

Taken on a dev cluster (`scripts/kind-up.sh`, full profile plus the AI
add-on) on a laptop, December 2026: the platform as deployed by this repo,
not mock-ups. Browser bars are cropped out; no secret values are shown.

- [Single sign-on](#single-sign-on)
- [Observability](#observability)
- [Ingress](#ingress)
- [Secrets](#secrets)
- [AI assistant](#ai-assistant)

## Single sign-on

Every UI logs in through Keycloak's `platform` realm. Grafana offers "Sign in
with Keycloak" and sends you to the realm's login page; ArgoCD, OpenBao,
Open WebUI and Rancher do the same, and the UIs with no login of their own
(Prometheus, Alertmanager, Traefik) sit behind oauth2-proxy.

| Grafana | Keycloak, realm `platform` |
|---|---|
| ![Grafana login with Sign in with Keycloak](images/ui/grafana-login.png) | ![Keycloak login page for the platform realm](images/ui/keycloak-login.png) |

The realms in Keycloak's admin console: `platform` is imported from
`base/identity/realm/platform-realm.json` on every start.

![Keycloak admin console listing the platform and master realms](images/ui/keycloak-realms.png)

## Observability

kube-prometheus-stack with live data. The USE dashboard shows the laptop's
node at the limit: the CPU starvation the [AI assistant](ai-assistant.md#what-it-looks-like)
later traced a dozen restarting pods to.

![Grafana, Node Exporter USE Method / Cluster dashboard](images/ui/grafana-use-cluster.png)

![Grafana, Prometheus / Overview dashboard](images/ui/grafana-prometheus-overview.png)

Alertmanager with the alerts that were firing, among them
`NodeSystemSaturation` for the same overloaded node and `ArgoCDAppOutOfSync`
from the platform's own ArgoCD alert rules.

![Alertmanager alert list](images/ui/alertmanager.png)

## Ingress

Traefik's dashboard: every router and service healthy, one `Host(...)` route
per UI.

![Traefik dashboard: routers, services and middlewares all healthy](images/ui/traefik-dashboard.png)

![Traefik HTTP routers](images/ui/traefik-routers.png)

## Secrets

OpenBao, logged in through Keycloak (`oidc/`), with the two secrets engines:
`database/` for tenants' short-lived Postgres users and `platform/`, read by
External Secrets. The entries of `platform/` are listed by name only.

| Login | Secrets engines |
|---|---|
| ![OpenBao sign-in with the Keycloak OIDC method](images/ui/openbao-login.png) | ![OpenBao secrets engines: database and platform](images/ui/openbao-secrets-engines.png) |

![OpenBao platform/ KV entries, names only](images/ui/openbao-platform-secrets.png)

## AI assistant

See [What it looks like](ai-assistant.md#what-it-looks-like) in the AI
assistant guide.
