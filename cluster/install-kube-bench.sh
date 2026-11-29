#!/usr/bin/env bash
# Install kube-bench (CIS benchmark checks) from its GitHub release .deb, checksum-verified.
# Runs as root on a node. Safe to re-run. Usage: install-kube-bench.sh [version, e.g. 0.16.0; default: latest]
#   from the Mac: limactl shell --workdir / cks-cp sudo bash -s < cluster/install-kube-bench.sh
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1

if ! command -v dpkg >/dev/null || (( EUID != 0 )); then
  echo "Run as root on a lab node, e.g. from the Mac:" >&2
  echo "  limactl shell --workdir / cks-cp sudo bash -s < cluster/install-kube-bench.sh" >&2
  exit 1
fi

VERSION="${1:-}"
ARCH=$(dpkg --print-architecture)
CFG=/etc/kube-bench/cfg

if [[ -z "$VERSION" ]]; then
  VERSION=$(curl -fsSL https://api.github.com/repos/aquasecurity/kube-bench/releases/latest \
    | grep -Po '"tag_name": "v\K[^"]+') || { echo "could not look up the latest kube-bench release" >&2; exit 1; }
fi
VERSION=${VERSION#v}

if [[ "$(dpkg-query -W -f '${Version}' kube-bench 2>/dev/null || true)" == "$VERSION" ]]; then
  echo "[$(hostname)] kube-bench $VERSION already installed"
else
  PKG="kube-bench_${VERSION}_linux_${ARCH}.deb"
  SUMS="kube-bench_${VERSION}_checksums.txt"
  cd "$(mktemp -d)"
  curl -fsSL --remote-name-all "https://github.com/aquasecurity/kube-bench/releases/download/v${VERSION}/"{"$PKG","$SUMS"}
  grep " $PKG\$" "$SUMS" | sha256sum --check --quiet
  apt-get install -y -qq "./$PKG" >/dev/null
fi

# kube-bench picks the CIS benchmark from the kubelet version; Kubernetes releases newer than
# its version_mapping need an explicit --benchmark: the one mapped to the newest Kubernetes
# (directory names don't sort: cis-1.24 is older than cis-1.12)
BENCH=""
if command -v kubelet >/dev/null; then
  K8S=$(kubelet --version | grep -Po 'v\K[0-9]+\.[0-9]+')
  if ! grep -q "^  \"$K8S\":" "$CFG/config.yaml"; then
    BENCH=" --benchmark $(awk -F'"' '/^  "1\.[0-9]+": "/ { split($2, v, "."); if (v[2] + 0 > max) { max = v[2] + 0; b = $4 } } END { print b }' "$CFG/config.yaml")"
    echo "note: kube-bench $VERSION has no benchmark mapped to Kubernetes $K8S, use${BENCH}"
  fi
fi

echo "[$(hostname)] kube-bench $VERSION ready. Run as root:"
echo "  control plane: kube-bench run --targets master,controlplane,etcd,policies${BENCH}"
echo "  worker:        kube-bench run --targets node${BENCH}"
