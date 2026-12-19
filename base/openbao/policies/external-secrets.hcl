# External Secrets Operator, through the "platform" ClusterSecretStore
# (base/secrets/stores/openbao). Reads the platform's static secrets and
# nothing else: no listing, no writes, no dynamic credentials.
path "platform/data/*" {
  capabilities = ["read"]
}
