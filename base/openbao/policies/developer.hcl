# People in the Keycloak group "developers", logged in to the UI through
# Keycloak: they can see which platform secrets exist, not their values.
# (platform-admins get the operator policy.)
path "platform/metadata" {
  capabilities = ["list"]
}
path "platform/metadata/*" {
  capabilities = ["list", "read"]
}
