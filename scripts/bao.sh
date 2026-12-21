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

# The JWT is the first line of the pod's stdin. A command that reads a value
# from stdin (an argument "-" or "key=-", as in
#   printf %s "$KEY" | scripts/bao.sh kv patch platform/ai llm-api-key=-
# ) gets the rest of it. Only then is this script's own stdin passed on, so
# other commands don't wait for it.
pass_stdin=false
for arg in "$@"; do
  case $arg in -|*=-) pass_stdin=true ;; esac
done

{
  printf '%s\n' "$(kubectl -n "$NS" create token openbao-admin --duration=10m)"
  if $pass_stdin; then cat; fi
} |
  kubectl -n "$NS" exec -i "$POD" -c openbao -- sh -c '
    IFS= read -r jwt || exit 1
    BAO_TOKEN=$(printf %s "$jwt" | bao write -field=token auth/kubernetes/login role=operator jwt=-) || exit 1
    unset jwt
    export BAO_TOKEN
    exec bao "$@"' bao "$@"
