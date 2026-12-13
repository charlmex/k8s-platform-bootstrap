#!/usr/bin/env bash
# Bring up the dev platform on a local kind cluster.
#
#   scripts/kind-up.sh                 # create cluster, install ArgoCD, sync master
#   PROFILE=lite scripts/kind-up.sh    # skip heavy components (less memory)
#   RANCHER=1 scripts/kind-up.sh       # add Rancher (about 1.5 GB more), docs/rancher.md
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

echo "==> Seeding the dev secret store (random values, never in git)"
# On dev the "secret manager" is the platform-secrets namespace; External
# Secrets copies from it into the namespaces that need each secret (see
# base/secrets). On staging and prod these values live in AWS Secrets Manager.
kubectl create namespace platform-secrets --dry-run=client -o yaml | kubectl apply -f -
if ! kubectl -n platform-secrets get secret grafana-admin >/dev/null 2>&1; then
  kubectl -n platform-secrets create secret generic grafana-admin \
    --from-literal=admin-user=admin \
    --from-literal=admin-password="$(openssl rand -base64 24)"
fi
# Single sign-on: Keycloak's bootstrap admin, the OIDC client secrets and the
# demo users' passwords (base/secrets/externalsecrets/identity.yaml).
if ! kubectl -n platform-secrets get secret keycloak-admin >/dev/null 2>&1; then
  kubectl -n platform-secrets create secret generic keycloak-admin \
    --from-literal=username=admin \
    --from-literal=password="$(openssl rand -base64 24)"
fi
if ! kubectl -n platform-secrets get secret sso-clients >/dev/null 2>&1; then
  kubectl -n platform-secrets create secret generic sso-clients \
    --from-literal=argocd="$(openssl rand -hex 24)" \
    --from-literal=grafana="$(openssl rand -hex 24)" \
    --from-literal=oauth2-proxy="$(openssl rand -hex 24)" \
    --from-literal=oauth2-proxy-cookie="$(openssl rand -hex 16)" \
    --from-literal=rancher="$(openssl rand -hex 24)"
fi
# Clusters created before Rancher's client existed: add its secret.
if [[ -z "$(kubectl -n platform-secrets get secret sso-clients -o jsonpath='{.data.rancher}')" ]]; then
  kubectl -n platform-secrets patch secret sso-clients --type merge \
    -p "{\"stringData\":{\"rancher\":\"$(openssl rand -hex 24)\"}}"
fi
if ! kubectl -n platform-secrets get secret sso-users >/dev/null 2>&1; then
  kubectl -n platform-secrets create secret generic sso-users \
    --from-literal=platform-admin="$(openssl rand -base64 18)" \
    --from-literal=developer="$(openssl rand -base64 18)"
fi
if ! kubectl -n platform-secrets get secret backup-s3 >/dev/null 2>&1; then
  kubectl -n platform-secrets create secret generic backup-s3 \
    --from-literal=access_key="$(openssl rand -hex 10)" \
    --from-literal=secret_key="$(openssl rand -base64 30)"
fi

echo "==> Applying the ArgoCD projects"
# Every Application names one of these projects, so they must exist first.
# The root app keeps them in sync from git afterwards.
kubectl apply -f bootstrap/projects.yaml

echo "==> Registering this cluster as env=dev, profile=$PROFILE, rancher=$RANCHER"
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
stringData:
  name: dev
  server: https://kubernetes.default.svc
  config: '{"tlsClientConfig":{"insecure":false}}'
EOF

if [[ -z "$REVISION" ]]; then
  echo "==> Applying the root app (tracks master)"
  kubectl apply -f bootstrap/root-app.yaml
else
  # The root app would sync the ApplicationSet from master. To test a branch,
  # apply the ApplicationSet directly with the platform chart, the values files
  # and the manifests all read at $REVISION. Everything below it (app of apps,
  # waves, health checks) runs exactly as it does from master.
  echo "==> Applying the platform ApplicationSet at $REVISION"
  awk -v rev="$REVISION" '
    { gsub("targetRevision: master", "targetRevision: " rev); print }
    /^          parameters:$/ { print "            - name: revision"; print "              value: " rev }
  ' bootstrap/platform-appset.yaml | kubectl apply -f -
fi

cat <<MSG

ArgoCD is syncing. Watch it with:
  kubectl -n argocd get applications -w
  scripts/wait-for-apps.sh

Once it's synced, log in with Keycloak (every URL and login: docs/accessing-the-platform.md):
  platform-admin  kubectl -n platform-secrets get secret sso-users -o jsonpath='{.data.platform-admin}' | base64 -d
  developer       kubectl -n platform-secrets get secret sso-users -o jsonpath='{.data.developer}' | base64 -d

  ArgoCD        http://argocd.localhost        "Log in via Keycloak"
  Grafana       http://grafana.localhost       "Sign in with Keycloak"
  Prometheus    http://prometheus.localhost
  Alertmanager  http://alertmanager.localhost
  Traefik       http://traefik.localhost/dashboard/
  SeaweedFS     http://seaweedfs.localhost     (S3 API: http://s3.localhost)
  Keycloak      http://keycloak.localhost/admin   (realm "platform")
  Rancher       http://rancher.localhost       "Log in with Keycloak" (RANCHER=1 only)

CLIs (velero, argocd): scripts/install-tools.sh
MSG
