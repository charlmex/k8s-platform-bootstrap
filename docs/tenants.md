# Tenants: running a team's app on the platform

The platform exists to run other people's software. `demo` is the example
team, and `apps/demo-app` its app: a small Go API on Postgres. It uses what
any team gets from the platform:

| What the team gets | How |
|---|---|
| A namespace with a quota | `base/tenants/demo/namespace.yaml`, owned by the platform team |
| A Postgres database with backups and point-in-time recovery | a CloudNativePG `Cluster`, WAL archived to SeaweedFS by the Barman Cloud plugin |
| Signed images only | `verify-image-signatures` admits `ghcr.io/charlmex/demo-app` because CI signed it on a tag |
| Canary releases rolled back by metrics | an Argo Rollouts `Rollout` with a Prometheus analysis of the canary's error rate |
| Metrics, an SLO, alerts and a dashboard | a ServiceMonitor, a PrometheusRule with burn-rate alerts, a Grafana dashboard ConfigMap |
| A URL | an IngressRoute: http://demo.localhost |
| Self-service in ArgoCD | Keycloak's `developers` group can sync and promote the team's apps |

It runs on the full profile only (`PROFILE=lite` skips it).

## Two owners, two AppProjects

A team's setup is split in two, by who owns it:

- **Onboarding**, `base/tenants/demo/`, synced by the `tenant-onboarding`
  project, which may create only Namespaces, quotas, limit ranges,
  ServiceAccounts, ExternalSecrets and the OpenBao generator for database
  logins. It holds the namespace, quota, limit range and the ExternalSecrets
  the team may use. The secret store can read every secret in it, so teams
  don't write ExternalSecrets of their own. The platform hands them exactly
  the ones they need, such as the S3 credentials for database backups.
- **The team's own manifests**, `apps/demo-app/deploy/`, synced by the
  `tenants` project. That project can deploy only to the team's namespace, and
  only workload kinds: Services, ConfigMaps, Rollouts, AnalysisTemplates,
  Postgres clusters and backups, monitors and rules, IngressRoutes. A
  team can't change its own quota, RBAC or secrets, or create anything
  cluster-scoped. ArgoCD refuses the sync.

Both are components in `platform/values.yaml` (`tenant-demo` in wave 2,
`demo-app` in wave 3), plus `tenant-demo-db-logins` in wave 4: the team's
short-lived Postgres logins.

### Short-lived database logins

Besides CloudNativePG's static `demo-db-app` login, the team gets
`demo-db-dynamic`: a Postgres user created by OpenBao, valid for an hour,
replaced every 30 minutes. It logs in as itself and acts as the database owner
`app`, so tables it creates outlive it. When OpenBao revokes it, its sessions
end and the user is dropped. External Secrets fetches it with the team's own
ServiceAccount (`demo-secrets`) and OpenBao role (`tenant-demo`), which can
create logins for this database and read nothing else.

```bash
kubectl -n demo get secret demo-db-dynamic -o jsonpath='{.data.username}' | base64 -d; echo
scripts/bao.sh list sys/leases/lookup/database/creds/demo-app   # the logins alive now
```

How it's set up, and why: [openbao.md](openbao.md#short-lived-database-logins).

### Onboarding a new team

1. Copy `base/tenants/demo/` to `base/tenants/<team>/` and rename the namespace.
2. Add the namespace to the destinations of the `tenant-onboarding` and
   `tenants` projects (`bootstrap/projects.yaml`).
3. Add two components to `platform/values.yaml`: `tenant-<team>` (path
   `base/tenants/<team>`) and the team's app (project `tenants`).
4. For short-lived database logins: a role and policy for the team in OpenBao
   (`base/openbao/init.hcl` for new clusters, `scripts/bao.sh` for the running
   one), the `openbao` role in its Postgres `Cluster`, and a
   `tenant-<team>-db-logins` component like the demo team's.

## Try it

```bash
curl -s http://demo.localhost/
curl -s http://demo.localhost/api/notes -d '{"text":"hello"}'
curl -s http://demo.localhost/api/notes
```

The **demo-app: SLO and rollouts** dashboard in Grafana shows availability
against the 99% SLO, the error budget left, latency, and requests per version.
A canary shows up there as a second line.

## Releasing a new version

1. Change `apps/demo-app`, merge, and tag it:
   `git tag demo-app-v0.2.0 && git push origin demo-app-v0.2.0`.
   `.github/workflows/demo-app.yaml` tests, publishes and signs the image.
2. Renovate opens a PR that bumps the tag in `apps/demo-app/deploy/app.yaml`.
   You can also edit it by hand.
3. Once merged, Argo Rollouts starts one canary pod next to the two stable
   ones. The Service sends it about a third of the traffic. The `error-rate`
   analysis checks the canary's 5xx rate four times, 30 seconds apart.
4. If every check is at or under 5%, the canary is promoted to all pods. If any
   check is over 5%, the rollout aborts, the canary is scaled away, and the
   stable version keeps serving.

Watch it with `kubectl -n demo get rollout demo-app -w`, or in the ArgoCD UI,
where `developers` can also abort, retry or promote it.

### Watch a bad release get rolled back

Set `ERROR_RATE` to `"0.5"` in `apps/demo-app/deploy/app.yaml`, push to the
branch ArgoCD syncs, and send some traffic:

```bash
while true; do curl -s -o /dev/null http://demo.localhost/; sleep 0.2; done
```

The analysis fails within about a minute and the Rollout shows `Degraded`
(aborted). Revert the change to get back to healthy. CI proves the same thing on
every PR: it runs the analysis against a deliberately failing pod and expects
it to fail.

## The database

```bash
kubectl -n demo get cluster demo-db                   # STATUS: Cluster in healthy state
kubectl -n demo get backup                            # base backups (one at creation, then nightly)
kubectl -n demo get cluster demo-db -o jsonpath='{.status.conditions[?(@.type=="ContinuousArchiving")]}'
kubectl -n demo exec -it demo-db-1 -- psql app -c 'select * from notes'
```

The WAL and the base backups are in SeaweedFS:
http://seaweedfs.localhost/buckets/postgres/demo-db/.

### Point-in-time recovery

Restoring never overwrites the running cluster. It creates a new one from the
backups, as of any moment since the first base backup:

```yaml
apiVersion: postgresql.cnpg.io/v1
kind: Cluster
metadata:
  name: demo-db-restore
  namespace: demo
spec:
  instances: 1
  storage: {size: 1Gi}
  resources: {requests: {cpu: 50m, memory: 128Mi}, limits: {memory: 512Mi}}
  bootstrap:
    recovery:
      source: demo-db
      recoveryTarget:
        targetTime: "2026-12-06 10:00:00+00"   # omit to restore up to the latest WAL
  externalClusters:
    - name: demo-db
      plugin:
        name: barman-cloud.cloudnative-pg.io
        parameters:
          barmanObjectName: demo-db-store
          serverName: demo-db
```

Check the data in the new cluster, then point the app at it, or copy back
what was lost. Velero's nightly backup also covers the namespace's objects,
but not the database's data. The Barman backups are what protect the data.
