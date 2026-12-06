# Signing images for this platform

The `verify-image-signatures` policy admits an image from `ghcr.io/charlmex/`
only if it carries a cosign **keyless** signature made by a GitHub Actions
workflow in a `charlmex` repository, on `main`, `master` or a tag. There is no
signing key to store, rotate or leak: the workflow proves its identity to
Sigstore's Fulcio with GitHub's OIDC token, gets a short-lived certificate
for exactly that identity, and the signature is recorded in the public Rekor
log. The policy checks that identity.

| What the policy checks | Value |
|---|---|
| Image | `ghcr.io/charlmex/*` |
| OIDC issuer | `https://token.actions.githubusercontent.com` |
| Certificate identity | `https://github.com/charlmex/<repo>/.github/workflows/<file>@refs/heads/main` (or `master`, or `refs/tags/...`) |
| Transparency log | `rekor.sigstore.dev` |

A tag pushed from a laptop, or from a workflow on a feature branch, is
rejected at admission. Images are rewritten to their digest when admitted, so
the image that was verified is the one that runs even if the tag moves later.

## Signing in CI

This repository does it for its own example app: `.github/workflows/demo-app.yaml`
publishes and signs `ghcr.io/charlmex/demo-app` when a `demo-app-v*` tag is
pushed, then runs `cosign verify` with the policy's identity. The core of it,
for any other repository:

Add this to the workflow that builds and pushes the image (for example in the
application's repository). The job needs `id-token: write` to get the OIDC token
and `packages: write` to push the signature next to the image.

```yaml
permissions:
  contents: read
  packages: write
  id-token: write

jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v6

      - uses: docker/login-action@v3
        with:
          registry: ghcr.io
          username: ${{ github.actor }}
          password: ${{ secrets.GITHUB_TOKEN }}

      - id: build
        uses: docker/build-push-action@v6
        with:
          push: true
          tags: ghcr.io/charlmex/demo-app:${{ github.ref_name }}

      - uses: sigstore/cosign-installer@v4.1.3

      # Sign the digest, never a tag: a tag can be moved, a digest can't.
      - run: cosign sign --yes "ghcr.io/charlmex/demo-app@${{ steps.build.outputs.digest }}"
```

Check a signature by hand with the same identity the policy uses:

```bash
cosign verify ghcr.io/charlmex/demo-app:<tag> \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  --certificate-identity-regexp '^https://github\.com/charlmex/[^/]+/\.github/workflows/[^@]+@refs/(heads/(main|master)|tags/.+)$'
```

If `cosign verify` succeeds but the cluster still rejects the image, compare
the signature format: cosign v3 writes Sigstore bundles by default, and the
Kyverno version in `platform/values.yaml` must support verifying them. Signing
with `--new-bundle-format=false` produces the classic `.sig` format that every
Kyverno version verifies.

## What it does not cover

Upstream images (Traefik, Grafana, Kyverno...) are not checked by this
policy. Most of them are signed, but by their own projects' identities, and
pinning each one is a maintenance burden with little benefit over pinned chart
versions plus Trivy scanning. A natural next step is a second
ImageValidatingPolicy per vendor, in Audit, starting with the ones that
publish keyless signatures (Kyverno, Traefik).
