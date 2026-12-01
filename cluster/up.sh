#!/usr/bin/env bash
# Build a 2-node kubeadm cluster (control plane + worker) on Lima VMs. Safe to re-run.
# Usage: cluster/up.sh
#   EXTRA_CA=/path/ca.pem  trust an extra root CA in the VMs (TLS-inspecting corporate proxy)
#   K8S_VERSION=1.37       Kubernetes minor (default: the one the CKS exam runs)
#   VMS_ONLY=1             stop after creating the VMs, to practise the kubeadm setup by hand
set -euo pipefail
cd "$(dirname "$0")"

K8S_VERSION="${K8S_VERSION:-1.37}"
CP=cks-cp
WORKER=cks-worker
KUBECONFIG_OUT="${KUBECONFIG_OUT:-$HOME/.kube/cks}"

vm()      { limactl shell --workdir / "$@"; }
as_root() { local node=$1 script=$2; shift 2; vm "$node" sudo bash -s -- "$@" < "$script"; }

# --plain     no host mounts / auto port forwards: keeps ~/.kube, ~/.aws out of the lab
# lima:user-v2 VMs can reach each other (vzNAT isolates guests from one another)
ensure_vm() { # name [extra limactl flags...]
  local name=$1; shift
  case "$(limactl list --format '{{.Status}}' "$name" 2>/dev/null || true)" in
    Running) ;;
    Stopped) limactl start --tty=false "$name" ;;
    *) limactl start --name="$name" --tty=false --plain --vm-type=vz --network=lima:user-v2 \
         --cpus=2 --memory=4 --disk=20 "$@" template:ubuntu-24.04 ;;
  esac
}

echo "==> VMs (user-v2 DHCP leases persist per VM, so IPs survive restarts in any order)"
ensure_vm "$CP" --port-forward='6443:6443,static=true'
ensure_vm "$WORKER"

if [[ -n "${EXTRA_CA:-}" ]]; then
  echo "==> Trusting extra CA: $EXTRA_CA"
  for node in "$CP" "$WORKER"; do
    limactl copy "$EXTRA_CA" "$node:/tmp/corp-root-ca.crt"
    vm "$node" sudo bash -c 'install -m 644 /tmp/corp-root-ca.crt /usr/local/share/ca-certificates/corp-root-ca.crt && update-ca-certificates >/dev/null'
  done
fi

# Fail fast with a clear message instead of a curl/apt error mid-install. The Mac can't tell
# (macOS trusts a corporate proxy CA via the keychain), so the check runs in the VMs.
# No -f: an HTTP error page still proves TLS works; only TLS/network errors fail.
echo "==> HTTPS from the VMs"
HTTPS_HOSTS=(pkgs.k8s.io registry.k8s.io quay.io get.helm.sh github.com) # apt, images, Helm, releases
for node in "$CP" "$WORKER"; do
  # shellcheck disable=SC2016  # $h/$e expand in the VM, not here
  if ! err=$(vm "$node" bash -c 'for h in "$@"; do e=$(curl -sS -o /dev/null --connect-timeout 5 --max-time 15 "https://$h/" 2>&1) || { echo "https://$h: $e"; exit 1; }; done' _ "${HTTPS_HOSTS[@]}"); then
    echo "  FAIL  $node: $err" >&2
    echo "  TLS-inspecting proxy? Re-run with EXTRA_CA=/path/root-ca.pem (the proxy's root CA, PEM)" >&2
    exit 1
  fi
done

echo "==> kubectl alias k + completion"
for node in "$CP" "$WORKER"; do as_root "$node" kubectl-alias.sh; done
echo "==> Helm on $CP"
as_root "$CP" install-helm.sh

if [[ -n "${VMS_ONLY:-}" ]]; then
  echo "==> VMs only: no Kubernetes installed"
  for node in "$CP" "$WORKER"; do
    if vm "$node" sudo test -f /etc/kubernetes/kubelet.conf; then
      echo "  warn  $node already has kubeadm state: run cluster/down.sh first for fresh VMs" >&2
    fi
    echo "  $node  $(vm "$node" ip -4 -o addr show eth0 | awk '{print $4}' | cut -d/ -f1)"
  done
  cat <<EOF
Next: limactl shell $CP (and $WORKER), then follow
  https://kubernetes.io/docs/setup/production-environment/tools/kubeadm/install-kubeadm/
  node-prereqs.sh and cp-init.sh next to this script are a worked solution.
  kubeadm init --apiserver-cert-extra-sans=127.0.0.1 lets kubectl on the Mac use localhost:6443.
EOF
  exit 0
fi

echo "==> Node prerequisites (Kubernetes v$K8S_VERSION)"
for node in "$CP" "$WORKER"; do as_root "$node" node-prereqs.sh "$K8S_VERSION"; done

if vm "$CP" sudo test -f /etc/kubernetes/admin.conf; then
  echo "==> Control plane already initialised"
else
  echo "==> kubeadm init + Cilium"
  as_root "$CP" cp-init.sh "$CP"
fi

if vm "$WORKER" sudo test -f /etc/kubernetes/kubelet.conf; then
  echo "==> Worker already joined"
else
  echo "==> Joining worker"
  # shellcheck disable=SC2046  # the join command must be word-split
  vm "$WORKER" sudo $(vm "$CP" sudo kubeadm token create --print-join-command) --node-name "$WORKER"
fi

echo "==> Kubeconfig -> $KUBECONFIG_OUT (context: cks)"
mkdir -p "$(dirname "$KUBECONFIG_OUT")"
( umask 077
  vm "$CP" sudo cat /etc/kubernetes/admin.conf \
    | sed -E 's#server: https://[^:/]+:6443#server: https://127.0.0.1:6443#' > "$KUBECONFIG_OUT" )
kubectl --kubeconfig "$KUBECONFIG_OUT" config rename-context kubernetes-admin@kubernetes cks >/dev/null

kubectl --kubeconfig "$KUBECONFIG_OUT" wait --for=condition=Ready node --all --timeout=5m
kubectl --kubeconfig "$KUBECONFIG_OUT" get nodes -o wide
