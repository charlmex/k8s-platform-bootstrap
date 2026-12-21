#!/usr/bin/env bash
# Bring up the dev platform on a local kind cluster.
#
#   scripts/kind-up.sh                 # create cluster, install ArgoCD, sync main
#   PROFILE=lite scripts/kind-up.sh    # skip heavy components (less memory)
#   RANCHER=1 scripts/kind-up.sh       # add Rancher (about 1.5 GB more), docs/rancher.md
#   AI=1 scripts/kind-up.sh            # add the AI assistant (about 1 GB more), docs/ai-assistant.md
#   RANCHER=1 AI=1 scripts/kind-up.sh  # both add-ons (16 GB for Docker, 8 CPUs: README, Run it locally)
#   REVISION=<sha> scripts/kind-up.sh  # sync a branch or commit instead (used by CI)
#   SKIP_CLUSTER=1 scripts/kind-up.sh  # reuse an existing cluster/context
#
# Needs: kind, kubectl, docker
set -euo pipefail
cd "$(dirname "$0")/.."

CLUSTER=platform
REVISION=${REVISION:-}
PROFILE=${PROFILE:-full}
RANCHER=${RANCHER:-}
[[ -n "$RANCHER" && "$RANCHER" != 0 ]] && RANCHER=true || RANCHER=false
AI=${AI:-}
[[ -n "$AI" && "$AI" != 0 ]] && AI=true || AI=false

if [[ -z "${SKIP_CLUSTER:-}" ]]; then
  if ! kind get clusters | grep -qx "$CLUSTER"; then
    kind create cluster --config bootstrap/kind-config.yaml
  fi
  kubectl config use-context "kind-$CLUSTER"
fi

echo "==> Pointing keycloak.localhost at Traefik inside the cluster"
# Browsers resolve keycloak.localhost to 127.0.0.1, which on kind is Traefik.
# Pods (ArgoCD, Grafana, oauth2-proxy) must reach Keycloak at the same URL,
# because an OIDC issuer has to be identical for both, so CoreDNS answers it
# with Traefik's Service. On a real cluster keycloak.<domain> is in public DNS.
corefile=$(kubectl -n kube-system get configmap coredns -o jsonpath='{.data.Corefile}')
if ! grep -q 'keycloak.localhost' <<<"$corefile"; then
  corefile=$(awk '{print} /^ *ready$/ {print "    rewrite name exact keycloak.localhost traefik.traefik.svc.cluster.local"}' <<<"$corefile")
  kubectl -n kube-system create configmap coredns --from-literal=Corefile="$corefile" \
    --dry-run=client -o yaml | kubectl apply --server-side --force-conflicts -f -
  # CoreDNS's reload plugin picks the change up within a minute; don't wait.
fi

echo "==> Installing ArgoCD"
kubectl apply --server-side --force-conflicts -k bootstrap/argocd
kubectl -n argocd rollout status deploy/argocd-repo-server --timeout=5m
kubectl -n argocd rollout status deploy/argocd-server --timeout=5m
kubectl -n argocd rollout status statefulset/argocd-application-controller --timeout=5m

echo "==> Creating OpenBao's unseal key (random, never in git)"
# OpenBao (values/openbao.yaml) unseals itself with this 32-byte key, and
# generates every other secret itself on first start (base/openbao/init.hcl),
# so this is the only secret anything outside OpenBao creates. Keep it: a new
# key can't unseal existing data. On a cloud cluster a KMS key replaces it.
kubectl create namespace openbao --dry-run=client -o yaml | kubectl apply -f -
if ! kubectl -n openbao get secret openbao-unseal >/dev/null 2>&1; then
  keyfile=$(mktemp)
  openssl rand -out "$keyfile" 32
  kubectl -n openbao create secret generic openbao-unseal --from-file=key="$keyfile"
  rm -f "$keyfile"
fi

echo "==> Applying the ArgoCD projects"
# Every Application names one of these projects, so they must exist first.
# The root app keeps them in sync from git afterwards.
kubectl apply -f bootstrap/projects.yaml

echo "==> Registering this cluster as env=dev, profile=$PROFILE, rancher=$RANCHER, ai=$AI"
# The platform ApplicationSet generates one app of apps per cluster that has a
# platform.charlmex.io/env label. Registering a cluster is deliberately not in
# git: for a real cluster this Secret holds its credentials (argocd cluster add
# creates it). Here it is ArgoCD's own cluster, which needs none.
kubectl apply -f - <<EOF
apiVersion: v1
kind: Secret
metadata:
  name: cluster-dev
  namespace: argocd
  labels:
    argocd.argoproj.io/secret-type: cluster
    platform.charlmex.io/env: dev
    platform.charlmex.io/profile: $PROFILE
    addons.platform.charlmex.io/rancher: "$RANCHER"
    addons.platform.charlmex.io/ai: "$AI"
stringData:
  name: dev
  server: https://kubernetes.default.svc
  config: '{"tlsClientConfig":{"insecure":false}}'
EOF

if [[ -z "$REVISION" ]]; then
  echo "==> Applying the root app (tracks main)"
  kubectl apply -f bootstrap/root-app.yaml
else
  # The root app would sync the ApplicationSet from main. To test a branch,
  # apply the ApplicationSet directly with the platform chart, the values files
  # and the manifests all read at $REVISION. Everything below it (app of apps,
  # waves, health checks) runs exactly as it does from main.
  echo "==> Applying the platform ApplicationSet at $REVISION"
  awk -v rev="$REVISION" '
    { gsub("targetRevision: main", "targetRevision: " rev); print }
    /^          parameters:$/ { print "            - name: revision"; print "              value: " rev }
  ' bootstrap/platform-appset.yaml | kubectl apply -f -
fi

cat <<MSG

ArgoCD is syncing. Watch it with:
  kubectl -n argocd get applications -w
  scripts/wait-for-apps.sh

Once it's synced, log in with Keycloak (every URL and login: docs/accessing-the-platform.md).
The passwords are in OpenBao:
  platform-admin  scripts/bao.sh kv get -field=platform-admin platform/sso-users
  developer       scripts/bao.sh kv get -field=developer platform/sso-users

  ArgoCD        http://argocd.localhost        "Log in via Keycloak"
  Grafana       http://grafana.localhost       "Sign in with Keycloak"
  Prometheus    http://prometheus.localhost
  Alertmanager  http://alertmanager.localhost
  Traefik       http://traefik.localhost/dashboard/
  SeaweedFS     http://seaweedfs.localhost     (S3 API: http://s3.localhost)
  OpenBao       http://openbao.localhost       method OIDC, "Sign in with OIDC Provider"
  Keycloak      http://keycloak.localhost/admin   (realm "platform")
  Rancher       http://rancher.localhost       "Log in with Keycloak" (RANCHER=1 only)
  AI assistant  http://chat.localhost          "Continue with Keycloak" (AI=1 only)

CLIs (velero, argocd): scripts/install-tools.sh
MSG
