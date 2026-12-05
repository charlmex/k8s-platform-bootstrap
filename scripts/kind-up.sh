#!/usr/bin/env bash
# Bring up the dev platform on a local kind cluster.
#
#   scripts/kind-up.sh                 # create cluster, install ArgoCD, sync master
#   PROFILE=lite scripts/kind-up.sh    # skip heavy components (less memory)
#   REVISION=<sha> scripts/kind-up.sh  # sync a branch or commit instead (used by CI)
#   SKIP_CLUSTER=1 scripts/kind-up.sh  # reuse an existing cluster/context
#
# Needs: kind, kubectl, docker
set -euo pipefail
cd "$(dirname "$0")/.."

CLUSTER=platform
REVISION=${REVISION:-}
PROFILE=${PROFILE:-full}

if [[ -z "${SKIP_CLUSTER:-}" ]]; then
  if ! kind get clusters | grep -qx "$CLUSTER"; then
    kind create cluster --config bootstrap/kind-config.yaml
  fi
  kubectl config use-context "kind-$CLUSTER"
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
if ! kubectl -n platform-secrets get secret backup-s3 >/dev/null 2>&1; then
  kubectl -n platform-secrets create secret generic backup-s3 \
    --from-literal=access_key="$(openssl rand -hex 10)" \
    --from-literal=secret_key="$(openssl rand -base64 30)"
fi

echo "==> Applying the ArgoCD projects"
# Every Application names one of these projects, so they must exist first.
# The root app keeps them in sync from git afterwards.
kubectl apply -f bootstrap/projects.yaml

echo "==> Registering this cluster as env=dev, profile=$PROFILE"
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

Once it's synced (every URL and login: docs/accessing-the-platform.md):
  ArgoCD        http://argocd.localhost        admin / kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
  Grafana       http://grafana.localhost       admin / kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d
  Prometheus    http://prometheus.localhost
  Alertmanager  http://alertmanager.localhost
  Traefik       http://traefik.localhost/dashboard/
  SeaweedFS     http://seaweedfs.localhost     (S3 API: http://s3.localhost)

CLIs (velero, argocd): scripts/install-tools.sh
MSG
