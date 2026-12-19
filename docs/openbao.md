# OpenBao: the dev secret manager

Every secret on the dev platform lives in [OpenBao](https://openbao.org), the
Linux Foundation fork of HashiCorp Vault. External Secrets reads the
platform's secrets from it, and tenants get short-lived Postgres logins from
it. Staging and prod keep AWS Secrets Manager; the ExternalSecrets are the
same on all three.

Why OpenBao, and why this shape: [ADR-0010](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0010-openbao-as-the-secret-manager.md)
in the handbook. What it replaced: a namespace of plain Kubernetes Secrets that
`kind-up.sh` filled with random values, which [ADR-0004](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0004-secrets-with-external-secrets-operator.md)
called a stand-in.

```mermaid
flowchart LR
  subgraph openbao["openbao namespace"]
    direction TB
    o0[openbao-0] <-->|Raft 8201| o1[openbao-1]
    o1 <-->|Raft 8201| o2[openbao-2]
    o0 <-->|Raft 8201| o2
    key[(openbao-unseal<br/>Secret)] -.->|static seal| o0 & o1 & o2
  end
  eso[External Secrets] -->|"Kubernetes auth<br/>role external-secrets"| openbao
  eso -->|"role tenant-demo<br/>(demo-secrets SA)"| openbao
  openbao -->|"CREATE ROLE / DROP ROLE"| pg[(demo-db<br/>Postgres)]
  eso --> secrets["Secrets: Grafana, Keycloak,<br/>oauth2-proxy, Velero, ..."]
  eso --> dyn["demo-db-dynamic<br/>(1-hour Postgres user)"]
  openbao -->|"audit log, stdout"| loki[Alloy → Loki]
  prom[Prometheus] -->|/v1/sys/metrics| openbao
```

## What's where

| | |
|---|---|
| Chart values: Raft, seal, listener, audit, telemetry, NetworkPolicy | [values/openbao.yaml](../values/openbao.yaml) |
| What a new cluster starts with: mounts, auth, policies, roles, generated secrets | [base/openbao/init.hcl](../base/openbao/init.hcl) |
| Policies, one per consumer | [base/openbao/policies/](../base/openbao/policies) |
| SQL OpenBao runs to create and drop database users | [base/openbao/database/](../base/openbao/database) |
| Which node may initialize a cluster | [base/openbao/init-args.sh](../base/openbao/init-args.sh) |
| The platform's store | [base/secrets/stores/openbao/store.yaml](../base/secrets/stores/openbao/store.yaml) |
| A tenant's database logins | [base/tenants/demo/openbao.yaml](../base/tenants/demo/openbao.yaml), [database-logins/](../base/tenants/demo/database-logins) |
| Alerts and scraping | [base/observability/](../base/observability) (group `secrets`) |
| Operator CLI | [scripts/bao.sh](../scripts/bao.sh) |
| Keycloak login and the UI route: the Job that configures OIDC, the IngressRoute | [base/openbao-oidc/](../base/openbao-oidc) |

## How it comes up

1. `kind-up.sh` writes 32 random bytes into the `openbao-unseal` Secret. It is
   the only secret created outside OpenBao.
2. ArgoCD syncs `openbao-config` (wave -3, the ConfigMap with `init.hcl`),
   then the chart (wave -2): a StatefulSet of three pods with a volume each.
3. `openbao-0` starts with an empty volume and no peers to join, so it
   initializes a new cluster, unseals itself with the static key, and runs the
   requests in `init.hcl` with a root token that is revoked as soon as they
   finish. That enables the KV mount `platform/`, the database engine, and
   Kubernetes auth, loads the policies, creates the roles, and generates every
   platform secret with `{{ random 32 }}`. No `bao operator init`, no root
   token or unseal keys printed anywhere.
4. `openbao-1` and `openbao-2` start and join `openbao-0` through
   `retry_join`. Each unseals itself with the same key.
5. The `secrets` component (wave -1) creates the `platform` ClusterSecretStore.
   External Secrets logs in with its ServiceAccount token and starts
   delivering Secrets to Grafana, Keycloak, oauth2-proxy, Velero and the rest.

### Why only openbao-0 gets `init.hcl`

A node that has the `initialize` stanza and hasn't joined a cluster within
Raft's election timeout bootstraps a cluster of its own. With `init.hcl` on
every pod, `openbao-1` and `openbao-2` each initialized a separate one-node
cluster instead of joining: three clusters, three different sets of secrets,
all reporting healthy. So the server command adds `init.hcl` only on
`openbao-0`, and only when neither of the other two answers as part of an
initialized cluster ([init-args.sh](../base/openbao/init-args.sh)). An
`openbao-0` that comes back with an empty volume joins the others instead of
starting over. CI checks that `list-peers` shows three voters, which a split
would fail.

## Who can read what

Workloads log in with their Kubernetes ServiceAccount token (Kubernetes auth).
Each role binds one ServiceAccount in one namespace to one policy:

| Role | ServiceAccount | Policy | Can |
|---|---|---|---|
| `external-secrets` | `external-secrets/external-secrets` | [external-secrets.hcl](../base/openbao/policies/external-secrets.hcl) | read `platform/data/*`. No list, no write, no database logins. |
| `tenant-demo` | `demo/demo-secrets` | [tenant-demo.hcl](../base/openbao/policies/tenant-demo.hcl) | read `database/creds/demo-app`. Nothing else. |
| `operator` | `openbao/openbao-admin` | [operator.hcl](../base/openbao/policies/operator.hcl) | everything. Break-glass, 15-minute tokens. |
| `oidc-setup` | `openbao/openbao-oidc-setup` | [oidc-setup.hcl](../base/openbao/policies/oidc-setup.hcl) | configure the `oidc` auth method and its two groups, and read Keycloak's client secret. 10-minute tokens. |

People log in with Keycloak instead, below.

The NetworkPolicy lets only the `external-secrets`, `monitoring` and `traefik`
namespaces, the OIDC setup Job and the OpenBao pods themselves open a
connection to the API, and only the
OpenBao pods reach the Raft port. A tenant pod can't even reach OpenBao: its
secrets arrive as ordinary Kubernetes Secrets, delivered by External Secrets.

## Logging in

The UI is at http://openbao.localhost. Choose method **OIDC**, leave the role
empty and click *Sign in with OIDC Provider*: Keycloak's login page opens, and
you come back with a 1-hour token (renewable to 8 hours). Your Keycloak groups
decide what it can do:

| Keycloak group | OpenBao group | Policy | Can |
|---|---|---|---|
| `platform-admins` (`demo-admin`) | `platform-admins` | [operator.hcl](../base/openbao/policies/operator.hcl) | everything |
| `developers` (`demo-developer`) | `developers` | [developer.hcl](../base/openbao/policies/developer.hcl) | list the platform's secret names and versions. Not read a value. |

Anyone else gets a token with only the `default` policy, which can look up
itself and nothing more. From a laptop, `bao login -method=oidc` works too: the
Keycloak client also allows the CLI's `http://localhost:8250/oidc/callback`.

Why a Job and not `init.hcl`: writing the OIDC config makes OpenBao fetch
Keycloak's discovery document, and Keycloak isn't up when OpenBao first
starts. So `init.hcl` only creates the client secret, the `oidc-setup` policy
and its role, and the `openbao-oidc-setup` Job (an ArgoCD Sync hook, wave 2)
logs in with its ServiceAccount, waits for Keycloak and writes the auth method,
its default role and the two external groups. It runs on every sync and
changes nothing when everything is already there. The client secret goes from
OpenBao to Keycloak through External Secrets, like the other clients', and the
Job pipes it from `bao kv get` into the config, so it never appears in a
command line or a log.

## Short-lived database logins

The demo team's app could use a fixed password. Instead, OpenBao's database
engine creates a Postgres user per request:

- `database/roles/demo-app` creates a user valid for an hour, renewable to a
  day, that is a member of `app` (the database owner) and sets its role to
  `app` on login, so the tables it creates are owned by `app` and survive it.
- When the lease ends (expiry, or `bao lease revoke`), OpenBao ends that user's
  sessions and drops it.
- OpenBao logs in as `openbao`, a role CloudNativePG manages with a password
  OpenBao generated (`demo-db-openbao`). It creates and drops the users as
  `openbao_users` (`SET LOCAL ROLE`), a role set up once at bootstrap with
  `CREATEROLE` and `ADMIN` on `app`, so it can make users that act as `app`
  and nothing above that. The detour matters: Postgres gives the creator
  `ADMIN` on each new user, which dropping it needs, and CloudNativePG revokes
  any membership of a managed role it wasn't told about. With `openbao` as the
  creator, revoking a login sometimes failed with "permission denied to drop
  role". `openbao_users` isn't managed, so its rights stay put.
- External Secrets' `VaultDynamicSecret` generator asks for a new user every 30
  minutes and writes `demo-db-dynamic` (username, password, uri). The previous
  user keeps working until its hour is up, so a consumer that rereads the
  Secret never sees a dead login.

`demo-app` itself still reads `demo-db-app`, CloudNativePG's static app
login. Moving it to `demo-db-dynamic` needs the app to reread the credentials
on each new connection, because env vars don't change in a running pod. That
is the next change to the app.

```bash
scripts/bao.sh read database/creds/demo-app            # a login, by hand
scripts/bao.sh lease revoke -prefix database/creds/demo-app   # end them all
```

## Audit log

Every request and response is one JSON line on the pods' stdout, with secret
values HMAC'd, so Alloy ships it to Loki like any other log. In Grafana's
Explore, on the Loki data source:

```logql
{namespace="openbao"} |= `"type":"response"` | json | error != ""
```

shows every refused or failed request, with who made it (`auth_policies`,
`auth_metadata_service_account_name`) and what for (`request_path`). The
audit device is declared in the server config, not created through the API,
so nobody can turn it off without a change in git. OpenBao refuses requests
it can't audit, which is why `OpenBaoAuditFailing` is critical.

## Alerts

| Alert | Fires when |
|---|---|
| `OpenBaoSealed` | a node reports sealed for 2 minutes (it can't read its key or storage) |
| `OpenBaoQuorumAtRisk` | fewer than two pods are ready: one more failure stops every read |
| `OpenBaoNoLeader` | no node is active for 2 minutes |
| `OpenBaoRaftUnhealthy` | autopilot reports a failed or lagging peer for 5 minutes |
| `OpenBaoAuditFailing` | an audit write failed |

## Runbook

**Read a secret, or anything else, as the operator.**
`scripts/bao.sh kv get platform/sso-users`. It creates a 10-minute token for
the `openbao-admin` ServiceAccount, logs in inside an OpenBao pod and runs
`bao` there, so it needs only kubectl.

**Add a platform secret.** `scripts/bao.sh kv put platform/<name> key=value`,
add the same entry to `init.hcl` (with `{{ random N }}`) so new clusters have
it, then an ExternalSecret in `base/secrets/externalsecrets/`. On staging and
prod, the entry goes into AWS Secrets Manager under the same name.

**A cluster made before something was added to `init.hcl`.** `init.hcl` runs
once, on a new cluster, so an existing one doesn't get the addition (the
Keycloak login needs its `oidc-setup` role and the `openbao` client secret).
Recreate the cluster: `kind delete cluster --name platform && scripts/kind-up.sh`.

**Rotate a platform secret.** `scripts/bao.sh kv patch platform/<name> key=<new>`.
External Secrets picks it up within its `refreshInterval` (an hour), or at
once with `kubectl annotate externalsecret <name> force-sync=$(date +%s) --overwrite`.

**Upgrade OpenBao.** Renovate bumps the chart. The StatefulSet uses `OnDelete`,
so nothing restarts on its own: delete the standbys one at a time, waiting for
each to come back Ready, then the active node
(`kubectl -n openbao get pods -L openbao-active`). The cluster keeps quorum
throughout.

**A pod is sealed.** It unseals itself on start, so sealed means it can't read
the key: check that the `openbao-unseal` Secret exists and wasn't replaced.
A different key can't decrypt existing data.

**A pod lost its volume.** Delete the pod and its PVC. It comes back empty,
finds the others and joins as a new voter. Remove the old one if autopilot
hasn't: `scripts/bao.sh operator raft remove-peer <node>`.

**The whole cluster is gone.** On dev, OpenBao is reproducible: a new cluster
initializes from `init.hcl` with new random values, External Secrets
redistributes them, and every consumer (Keycloak, Grafana, CloudNativePG's
`openbao` role, ...) picks up the new ones. Nothing on dev depends on a
secret's old value. A cluster holding values that can't be regenerated would
need Raft snapshots (`bao operator raft snapshot save`) to object storage on a
schedule; the chart has a snapshot agent for it.

## What dev does that production wouldn't

- **The unseal key sits next to OpenBao**, in a Kubernetes Secret on the same
  cluster. Anyone who can read that Secret and the Raft volumes has every
  secret. In production the seal is a cloud KMS key (`seal "awskms"` through
  IRSA), so the key never exists in the cluster.
- **No TLS on the listener.** Traffic stays inside the cluster and the
  NetworkPolicy limits who connects, but it is plaintext. Next: a
  cert-manager certificate, which means moving cert-manager ahead of OpenBao
  in the waves.
- **Admins get everything.** `platform-admins` map to the operator policy.
  In production they would get a narrower admin policy, with the operator
  token kept for emergencies and every use of it alerted on.
- **One node.** kind has a single node, so the three pods share it and the
  chart's anti-affinity is off. Raft survives a pod, not a node.
