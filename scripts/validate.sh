#!/usr/bin/env bash
# Static checks, run in CI and before pushing:
#   0. helm lint: the platform chart renders for every environment.
#   1. kubeconform: every rendered manifest and every manifest in this repo
#      is valid against the Kubernetes and CRD schemas.
#   2. kube-linter: the manifests we own (base/) follow best practices.
#   3. kyverno test: the policies block and allow what they claim to.
#
# Needs: helm, yq, kubectl, kubeconform, kube-linter, kyverno
set -euo pipefail
cd "$(dirname "$0")/.."

KUBE_VERSION=${KUBE_VERSION:-1.37.0}
CRD_SCHEMAS='https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'

echo "==> helm lint platform"
for env in platform/envs/*.yaml; do
  helm lint platform --strict --values "$env"
done

scripts/render.sh

echo "==> kubeconform"
# CRD definitions themselves are skipped (they are schemas, not resources).
# Kinds without a published schema are reported in the summary, not failed.
# Kustomize inputs (bootstrap/argocd patches, overlays) are checked through
# their rendered output instead.
find rendered bootstrap base -name '*.yaml' \
    -not -name kustomization.yaml -not -path 'bootstrap/argocd/*' \
    -not -path 'base/security/kyverno-policies/tests/*' -print0 |
  xargs -0 kubeconform \
    -strict -summary -output text \
    -kubernetes-version "$KUBE_VERSION" \
    -schema-location default -schema-location "$CRD_SCHEMAS" \
    -skip CustomResourceDefinition \
    -ignore-missing-schemas

echo "==> kube-linter"
kube-linter lint --config .kube-linter.yaml base/

echo "==> kyverno test"
kyverno test base/security/kyverno-policies/tests
