#!/usr/bin/env bash
# Render every Application in clusters/dev and clusters/optional to plain
# manifests under rendered/, the same way ArgoCD would: upstream chart at the
# pinned version + our values file, or a plain directory of manifests.
# Also renders the ArgoCD install (bootstrap/argocd) with its patches applied.
#
# Needs: helm, yq (mikefarah v4), kubectl
set -euo pipefail
cd "$(dirname "$0")/.."

OUT=rendered
KUBE_VERSION=${KUBE_VERSION:-1.37.0}
rm -rf "$OUT" && mkdir -p "$OUT"

echo "==> bootstrap/argocd: kustomize build"
kubectl kustomize bootstrap/argocd > "$OUT/bootstrap-argocd.yaml"

for app in clusters/dev/*.yaml clusters/optional/*.yaml; do
  name=$(yq '.metadata.name' "$app")
  ns=$(yq '.spec.destination.namespace // "default"' "$app")
  out="$OUT/$(basename "$(dirname "$app")")-$name.yaml"

  chart=$(yq '[.spec.sources[] | select(has("chart"))][0].chart // ""' "$app")
  if [[ -n "$chart" ]]; then
    repo=$(yq '[.spec.sources[] | select(has("chart"))][0].repoURL' "$app")
    version=$(yq '[.spec.sources[] | select(has("chart"))][0].targetRevision' "$app")
    release=$(yq "[.spec.sources[] | select(has(\"chart\"))][0].helm.releaseName // \"$name\"" "$app")
    values_args=()
    while IFS= read -r vf; do
      [[ -n "$vf" ]] && values_args+=(--values "${vf#\$values/}")
    done < <(yq '[.spec.sources[] | select(has("chart"))][0].helm.valueFiles[]' "$app")

    echo "==> $app: $chart $version from $repo"
    helm template "$release" "$chart" \
      --repo "$repo" --version "$version" \
      --namespace "$ns" --kube-version "$KUBE_VERSION" \
      --include-crds "${values_args[@]}" > "$out"
  else
    path=$(yq '.spec.source.path' "$app")
    echo "==> $app: manifests in $path"
    for f in "$path"/*.yaml; do echo "---"; cat "$f"; done > "$out"
  fi
done
