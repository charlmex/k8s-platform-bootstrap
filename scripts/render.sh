#!/usr/bin/env bash
# Render everything ArgoCD would deploy, for every environment, to plain
# manifests under rendered/<env>/:
#   applications.yaml   the platform chart with platform/envs/<env>.yaml (what
#                       platform-<env> creates), with every component and
#                       add-on enabled
#   <app>.yaml          each of those Applications rendered the way ArgoCD
#                       would: upstream chart at the pinned version + the
#                       shared and per-env values files, or a directory of
#                       manifests / kustomize overlay
# Plus rendered/bootstrap-argocd.yaml, the ArgoCD install with its patches.
#
# Needs: helm, yq (mikefarah v4), kubectl
set -euo pipefail
cd "$(dirname "$0")/.."

OUT=rendered
KUBE_VERSION=${KUBE_VERSION:-1.37.0}
ENVS=${ENVS:-$(ls platform/envs | sed 's/\.yaml$//')}
rm -rf "$OUT" && mkdir -p "$OUT"

echo "==> bootstrap/argocd: kustomize build"
kubectl kustomize bootstrap/argocd > "$OUT/bootstrap-argocd.yaml"

for env in $ENVS; do
  dir="$OUT/$env"
  mkdir -p "$dir/apps"

  # Render with the optional components switched on too, so their charts and
  # values are validated even though no environment runs them yet.
  echo "==> platform chart, env=$env"
  enable_all=()
  for c in $(yq '.components | keys | .[]' platform/values.yaml); do
    enable_all+=(--set "components.$c.enabled=true")
  done
  # and every opt-in add-on (addons in platform/values.yaml)
  for a in $(yq '.addons | keys | .[]' platform/values.yaml); do
    enable_all+=(--set "addons.$a=true")
  done
  helm template "platform-$env" platform \
    --values "platform/envs/$env.yaml" "${enable_all[@]}" > "$dir/applications.yaml"
  (cd "$dir/apps" && yq -s '.metadata.name' ../applications.yaml)

  for app in "$dir"/apps/*.yml; do
    name=$(yq '.metadata.name' "$app")
    ns=$(yq '.spec.destination.namespace // "default"' "$app")
    out="$dir/$name.yaml"

    chart=$(yq '[.spec.sources[] | select(has("chart"))][0].chart // ""' "$app")
    if [[ -n "$chart" ]]; then
      repo=$(yq '[.spec.sources[] | select(has("chart"))][0].repoURL' "$app")
      version=$(yq '[.spec.sources[] | select(has("chart"))][0].targetRevision' "$app")
      release=$(yq "[.spec.sources[] | select(has(\"chart\"))][0].helm.releaseName // \"$name\"" "$app")
      values_args=()
      while IFS= read -r vf; do
        vf=${vf#\$values/}
        # ignoreMissingValueFiles: the per-env file is optional
        [[ -n "$vf" && -f "$vf" ]] && values_args+=(--values "$vf")
      done < <(yq '[.spec.sources[] | select(has("chart"))][0].helm.valueFiles[]' "$app")

      echo "==> $env/$name: $chart $version ${values_args[*]}"
      helm template "$release" "$chart" \
        --repo "$repo" --version "$version" \
        --namespace "$ns" --kube-version "$KUBE_VERSION" \
        --include-crds "${values_args[@]}" > "$out"
    else
      path=$(yq '.spec.source.path' "$app")
      echo "==> $env/$name: manifests in $path"
      if [[ -f "$path/kustomization.yaml" ]]; then
        kubectl kustomize "$path" > "$out"
      else
        for f in "$path"/*.yaml; do echo "---"; cat "$f"; done > "$out"
      fi
    fi
  done
  rm -rf "$dir/apps"
done
