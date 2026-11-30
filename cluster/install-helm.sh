#!/usr/bin/env bash
# Install Helm from its release tarball, checksum-verified.
# Runs as root on a node. Safe to re-run. Usage: install-helm.sh [version, e.g. v4.3.2; default: latest]
#   from the Mac: limactl shell --workdir / cks-cp sudo bash -s < cluster/install-helm.sh
set -euo pipefail
VERSION="${1:-}"
ARCH=$(dpkg --print-architecture)

if [[ -z "$VERSION" ]]; then
  VERSION=$(curl -fsSL https://api.github.com/repos/helm/helm/releases/latest \
    | grep -Po '"tag_name": "\K[^"]+') || { echo "could not look up the latest Helm release" >&2; exit 1; }
fi
VERSION="v${VERSION#v}"

if [[ "$(helm version --template '{{.Version}}' 2>/dev/null)" == "$VERSION" ]]; then
  echo "[$(hostname)] helm $VERSION already installed"
else
  TGZ="helm-${VERSION}-linux-${ARCH}.tar.gz"
  cd "$(mktemp -d)"
  curl -fsSL --remote-name-all "https://get.helm.sh/${TGZ}"{,.sha256sum}
  sha256sum --check --quiet "$TGZ.sha256sum"
  tar -xzf "$TGZ" -C /usr/local/bin --strip-components=1 --no-same-owner "linux-${ARCH}/helm"
fi

echo "[$(hostname)] helm $(helm version --template '{{.Version}}') ready"
