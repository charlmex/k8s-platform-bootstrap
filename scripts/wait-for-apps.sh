#!/usr/bin/env bash
# Wait until every ArgoCD Application is Synced and Healthy, or fail with a
# dump of what is not.
#
# Applications appear in stages (root -> ApplicationSet -> platform-<env> ->
# one app per component, wave by wave), so "everything that exists is green"
# is not enough. A parent lists the children it expects in .status.resources
# before they exist, so the expected set is: every app that exists, plus every
# Application some parent expects. Done when all of them exist and are green.
set -euo pipefail

TIMEOUT=${TIMEOUT:-900}
deadline=$(( $(date +%s) + TIMEOUT ))
stable=0

while true; do
  status=$(kubectl -n argocd get applications \
    -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.sync.status}{" "}{.status.health.status}{"\n"}{end}')
  expected_names=$( {
    awk 'NF {print $1}' <<<"$status"
    kubectl -n argocd get applications \
      -o jsonpath='{range .items[*]}{range .status.resources[?(@.kind=="Application")]}{.name}{"\n"}{end}{end}'
  } | sort -u | grep . || true)
  expected=$(grep -c . <<<"$expected_names" || true)
  total=$(grep -c . <<<"$status" || true)
  green=$(grep -c ' Synced Healthy$' <<<"$status" || true)
  echo "$(date +%T) $green/$expected apps Synced+Healthy"

  # At least one component app beyond the root and app of apps, and the same
  # answer twice in a row, so a parent that hasn't listed its children yet
  # can't end the wait early.
  if (( expected > 2 && total == expected && green == total )); then
    stable=$(( stable + 1 ))
    if (( stable >= 2 )); then
      echo "$status" | column -t
      exit 0
    fi
  else
    stable=0
  fi

  if (( $(date +%s) > deadline )); then
    echo "Timed out after ${TIMEOUT}s. Current state:"
    echo "$status" | column -t
    missing=$(comm -23 <(echo "$expected_names") <(awk 'NF {print $1}' <<<"$status" | sort -u))
    [[ -n "$missing" ]] && echo "Expected but not created yet: $missing"
    for app in $(awk '$2 != "Synced" || $3 != "Healthy" {print $1}' <<<"$status"); do
      echo "---- $app"
      kubectl -n argocd get application "$app" \
        -o jsonpath='{.status.conditions}{"\n"}{.status.operationState.message}{"\n"}'
      kubectl -n argocd get application "$app" \
        -o jsonpath='{range .status.resources[?(@.health.status!="Healthy")]}{.kind}/{.namespace}/{.name} {.status} {.health.status} {.health.message}{"\n"}{end}'
    done
    echo "---- pods not Running/Completed"
    kubectl get pods -A | grep -vE 'Running|Completed' || true
    exit 1
  fi
  sleep 15
done
