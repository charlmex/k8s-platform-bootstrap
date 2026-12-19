# Secrets

Nothing secret is in git. What is in git is *which* secrets exist and where
they come from:

- `externalsecrets/`: one `ExternalSecret` per Kubernetes Secret the platform
  needs. Each names a key in the `platform` ClusterSecretStore.
- `stores/openbao/`: the dev store. OpenBao, running in the cluster with three
  Raft nodes ([values/openbao.yaml](../../values/openbao.yaml),
  [base/openbao](../openbao)). It generates every value itself the first time
  it starts, so no script, CI job or person ever sees one unless they ask
  OpenBao for it. External Secrets logs in with its Kubernetes ServiceAccount
  and may only read `platform/data/*`. [docs/openbao.md](../../docs/openbao.md)
- `stores/aws/`: the staging and prod store, AWS Secrets Manager through IRSA.
  The ExternalSecrets don't change; only the store does.

Each environment's `secrets` component (see `platform/envs/<env>.yaml`)
points at a kustomization that combines the ExternalSecrets with its store.

To add a secret on dev: write it to OpenBao
(`scripts/bao.sh kv put platform/<name> key=value`), add the same entry to
[base/openbao/init.hcl](../openbao/init.hcl) so the next new cluster has it
too, then add an ExternalSecret here. Rotating it is writing a new value; ESO
refreshes the Kubernetes Secret within `refreshInterval`.

Tenants' database logins don't go through this store: a team logs in to
OpenBao with its own ServiceAccount and role, which can only create
short-lived users for its own database
([base/tenants/demo/openbao.yaml](../tenants/demo/openbao.yaml)).
