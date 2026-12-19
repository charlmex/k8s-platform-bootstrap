# Break-glass operator access, for scripts/bao.sh and CI. Anyone who can create
# a token for the openbao-admin ServiceAccount (base/openbao/admin.yaml) gets
# this, so on dev it is whoever is cluster-admin. Staging and prod would log
# humans in through Keycloak instead and keep this role for emergencies.
path "*" {
  capabilities = ["create", "read", "update", "patch", "delete", "list", "sudo"]
}
