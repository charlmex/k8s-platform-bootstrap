# The Job in base/openbao-oidc: turns on Keycloak login for people. Enables
# and configures the oidc auth method, maps the Keycloak groups to policies,
# and reads OpenBao's own client secret. Nothing else.
path "sys/auth/oidc" {
  capabilities = ["create", "read", "update", "sudo"]
}
path "auth/oidc/config" {
  capabilities = ["create", "read", "update"]
}
path "auth/oidc/role/*" {
  capabilities = ["create", "read", "update"]
}
path "identity/group/name/*" {
  capabilities = ["create", "read", "update"]
}
path "identity/group-alias" {
  capabilities = ["create", "update"]
}
path "platform/data/sso-clients" {
  capabilities = ["read"]
}
