#!/usr/bin/env bash
# Run the bao CLI against the cluster's OpenBao, as its operator.
#
#   scripts/bao.sh kv get platform/sso-users
#   scripts/bao.sh kv get -field=platform-admin platform/sso-users
#   scripts/bao.sh operator raft list-peers
#   scripts/bao.sh read database/creds/demo-app
#
# Logs in with a 10-minute token for the openbao-admin ServiceAccount
# (Kubernetes auth, role "operator", base/openbao), so it works for whoever
# may create tokens in the openbao namespace: on dev, the cluster admin. The
# JWT goes in on stdin and the OpenBao token never leaves the pod, so neither
# shows up in a process list or a CI log. The command runs inside an OpenBao
# pod, so nothing needs installing and no port-forward is needed.
#
# Needs: kubectl
set -euo pipefail

NS=${OPENBAO_NAMESPACE:-openbao}
POD=${OPENBAO_POD:-openbao-0}

kubectl -n "$NS" create token openbao-admin --duration=10m |
  kubectl -n "$NS" exec -i "$POD" -c openbao -- sh -c '
    BAO_TOKEN=$(bao write -field=token auth/kubernetes/login role=operator jwt=-) || exit 1
    export BAO_TOKEN
    exec bao "$@"' bao "$@"
