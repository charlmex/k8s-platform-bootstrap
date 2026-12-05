# Secrets

Nothing secret is in git. What is in git is *which* secrets exist and where
they come from:

- `externalsecrets/`: one `ExternalSecret` per Kubernetes Secret the platform
  needs. Each names a key in the `platform` ClusterSecretStore.
- `stores/kubernetes/`: the dev store. Reads the `platform-secrets` namespace
  of the same cluster, which `scripts/kind-up.sh` fills with generated values.
  A stand-in for a real secret manager that needs no cloud account.
- `stores/aws/`: the staging and prod store, AWS Secrets Manager through IRSA.
  Swap the provider block for Vault, GCP or Azure as needed; the
  ExternalSecrets don't change.

Each environment's `secrets` component (see `platform/envs/<env>.yaml`)
points at a kustomization that combines the ExternalSecrets with its store.

To add a secret: create it in the store (for dev,
`kubectl -n platform-secrets create secret generic <name> --from-literal=...`),
then add an ExternalSecret here. Rotating it is changing the value in the
store; ESO refreshes the Kubernetes Secret within `refreshInterval`.
