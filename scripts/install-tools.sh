#!/usr/bin/env bash
# Installs the CLIs for day-to-day work on the platform, at the versions the
# platform runs, into ~/.local/bin (no sudo):
#
#   velero   backups and restores: velero backup create/get/describe/logs,
#            velero restore create, velero schedule get
#   argocd   apps and syncs from the terminal: argocd app list/get/diff/sync
#
# GitOps stays the way to change the platform. The CLIs are for looking,
# running a backup or restore now, and debugging.
#
#   scripts/install-tools.sh
#   BIN_DIR=/usr/local/bin scripts/install-tools.sh   # somewhere else
set -euo pipefail

# renovate: datasource=github-releases depName=vmware-tanzu/velero
VELERO_VERSION=${VELERO_VERSION:-v1.18.2}
# renovate: datasource=github-releases depName=argoproj/argo-cd
ARGOCD_VERSION=${ARGOCD_VERSION:-v3.6.4}
BIN_DIR=${BIN_DIR:-$HOME/.local/bin}

case "$(uname -m)" in
  x86_64) ARCH=amd64 ;;
  aarch64 | arm64) ARCH=arm64 ;;
  *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;;
esac
case "$(uname -s)" in
  Linux) OS=linux ;;
  Darwin) OS=darwin ;;
  *) echo "Unsupported OS: $(uname -s)" >&2; exit 1 ;;
esac

mkdir -p "$BIN_DIR"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Downloads $1 into $tmp and checks it against the release's checksum file $2.
fetch_verified() {
  local url=$1 sums_url=$2 file
  file=$(basename "$url")
  curl -fsSL -o "$tmp/$file" "$url"
  curl -fsSL -o "$tmp/sums" "$sums_url"
  if command -v sha256sum >/dev/null; then sha=(sha256sum); else sha=(shasum -a 256); fi
  (cd "$tmp" && grep " ${file}\$" sums | "${sha[@]}" -c --quiet -)
}

echo "==> velero $VELERO_VERSION"
v=velero-${VELERO_VERSION}-${OS}-${ARCH}
fetch_verified \
  "https://github.com/vmware-tanzu/velero/releases/download/${VELERO_VERSION}/${v}.tar.gz" \
  "https://github.com/vmware-tanzu/velero/releases/download/${VELERO_VERSION}/CHECKSUM"
tar -xzf "$tmp/${v}.tar.gz" -C "$tmp" "${v}/velero"
install -m 0755 "$tmp/${v}/velero" "$BIN_DIR/velero"

echo "==> argocd $ARGOCD_VERSION"
fetch_verified \
  "https://github.com/argoproj/argo-cd/releases/download/${ARGOCD_VERSION}/argocd-${OS}-${ARCH}" \
  "https://github.com/argoproj/argo-cd/releases/download/${ARGOCD_VERSION}/cli_checksums.txt"
install -m 0755 "$tmp/argocd-${OS}-${ARCH}" "$BIN_DIR/argocd"

# Velero runs in the "backup" namespace, not its default "velero". This saves
# typing -n backup on every command.
"$BIN_DIR/velero" client config set namespace=backup

case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *) echo "Add $BIN_DIR to your PATH:  echo 'export PATH=\"$BIN_DIR:\$PATH\"' >> ~/.bashrc" ;;
esac

# Browsers and curl resolve *.localhost to 127.0.0.1 on their own; Go CLIs
# like velero and argocd ask the system resolver, which often doesn't (WSL
# included). They need two names: argocd.localhost for argocd login, and
# s3.localhost for velero backup logs / describe --details.
missing=()
for h in argocd.localhost s3.localhost; do
  getent hosts "$h" >/dev/null 2>&1 || missing+=("$h")
done
if ((${#missing[@]})); then
  echo
  echo "Your system doesn't resolve ${missing[*]}. Add them once with:"
  echo "  echo '127.0.0.1 ${missing[*]}' | sudo tee -a /etc/hosts"
fi

cat <<'MSG'

Installed. Try:
  velero backup get
  velero schedule get
  argocd login argocd.localhost:80 --plaintext --skip-test-tls --username admin \
    --password "$(kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d)"
  argocd app list
MSG
