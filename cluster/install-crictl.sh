#!/usr/bin/env bash
# Install crictl (cri-tools) from its GitHub release, checksum-verified, and point it at containerd.
# Runs as root on a node. Safe to re-run. Usage: install-crictl.sh [version, e.g. v1.37.0]
#   default: the kubelet's minor (crictl follows Kubernetes minors), else the latest release
#   from the Mac: limactl shell --workdir / cks-cp sudo bash -s < cluster/install-crictl.sh
set -euo pipefail
VERSION="${1:-}"
ARCH=$(dpkg --print-architecture)

if [[ -z "$VERSION" ]] && command -v kubelet >/dev/null; then
  VERSION="$(kubelet --version | grep -Po 'v[0-9]+\.[0-9]+').0"
fi
if [[ -z "$VERSION" ]]; then
  VERSION=$(curl -fsSL https://api.github.com/repos/kubernetes-sigs/cri-tools/releases/latest \
    | grep -Po '"tag_name": "\K[^"]+') || { echo "could not look up the latest cri-tools release" >&2; exit 1; }
fi
VERSION="v${VERSION#v}"

if [[ "$(crictl --version 2>/dev/null | awk '{print $3}')" == "$VERSION" ]]; then
  echo "[$(hostname)] crictl $VERSION already installed"
else
  TGZ="crictl-${VERSION}-linux-${ARCH}.tar.gz"
  cd "$(mktemp -d)"
  curl -fsSL --remote-name-all "https://github.com/kubernetes-sigs/cri-tools/releases/download/${VERSION}/${TGZ}"{,.sha256}
  echo "$(cat "$TGZ.sha256")  $TGZ" | sha256sum --check --quiet # the .sha256 holds only the hash
  tar -xzf "$TGZ" -C /usr/local/bin --no-same-owner crictl
fi

# Same config as node-prereqs.sh; an existing one is kept
if [[ ! -f /etc/crictl.yaml ]]; then
  cat > /etc/crictl.yaml <<'EOF'
runtime-endpoint: unix:///run/containerd/containerd.sock
image-endpoint: unix:///run/containerd/containerd.sock
EOF
fi

echo "[$(hostname)] $(crictl --version) ready, $(grep runtime-endpoint /etc/crictl.yaml)"
