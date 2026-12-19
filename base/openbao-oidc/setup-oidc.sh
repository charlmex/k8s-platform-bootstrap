#!/bin/sh
# Turns on "Sign in with Keycloak" in OpenBao. Idempotent: every run leaves
# the same configuration, whatever was there before.
set -eu

ISSUER=${ISSUER:-http://keycloak.localhost/realms/platform}
UI_CALLBACK=${UI_CALLBACK:-http://openbao.localhost/ui/vault/auth/oidc/oidc/callback}
CLI_CALLBACK=http://localhost:8250/oidc/callback

# OpenBao fetches Keycloak's discovery document when the config is written,
# so wait for it (up to 10 minutes), then let the Job retry.
for i in $(seq 1 120); do
  if wget -q -O /dev/null "$ISSUER/.well-known/openid-configuration"; then break; fi
  [ "$i" = 120 ] && { echo "Keycloak not reachable yet"; exit 1; }
  sleep 5
done

# Log in as this Job's ServiceAccount (role oidc-setup, base/openbao/init.hcl).
BAO_TOKEN=$(bao write -field=token auth/kubernetes/login role=oidc-setup \
  jwt=@/var/run/secrets/kubernetes.io/serviceaccount/token)
export BAO_TOKEN

# The auth method, listed on the UI's login page.
if ! bao read sys/auth/oidc >/dev/null 2>&1; then
  bao auth enable -listing-visibility=unauth -description="Keycloak (realm platform)" oidc
fi

# Keycloak as the provider. The client secret is OpenBao's own
# (platform/sso-clients), so it never leaves OpenBao except to Keycloak.
bao kv get -field=openbao platform/sso-clients |
  bao write auth/oidc/config \
    oidc_discovery_url="$ISSUER" \
    oidc_client_id=openbao \
    oidc_client_secret=- \
    default_role=default

# Anyone in the realm may log in; what they get comes from their groups.
bao write auth/oidc/role/default \
  user_claim=preferred_username \
  groups_claim=groups \
  oidc_scopes=openid,profile,email \
  bound_audiences=openbao \
  allowed_redirect_uris="$UI_CALLBACK" \
  allowed_redirect_uris="$CLI_CALLBACK" \
  token_policies=default \
  token_ttl=1h \
  token_max_ttl=8h

# Keycloak group -> OpenBao policy, through external identity groups.
accessor=$(bao read -field=accessor sys/auth/oidc)
map_group() {
  group=$1 policy=$2
  bao write identity/group/name/"$group" type=external policies="$policy" >/dev/null
  if bao read -format=json identity/group/name/"$group" | grep -q '"mount_accessor"'; then
    echo "group $group: alias exists"
  else
    id=$(bao read -field=id identity/group/name/"$group")
    bao write identity/group-alias name="$group" mount_accessor="$accessor" canonical_id="$id" >/dev/null
    echo "group $group: alias created"
  fi
}
map_group platform-admins operator
map_group developers developer
echo "Keycloak login configured"
