# The demo team (base/tenants/demo), through its own namespaced SecretStore.
# Short-lived Postgres logins for its own database, nothing else: not the
# platform's static secrets, not another team's credentials.
path "database/creds/demo-app" {
  capabilities = ["read"]
}
