# CKS lab cluster

2-node kubeadm cluster (`cks-cp` + `cks-worker`) on [Lima](https://lima-vm.io/) VMs: Ubuntu 24.04, containerd 2.x, Kubernetes v1.37 (exam version), Cilium CNI, AppArmor enabled, `k` alias for kubectl with completion (as in the exam), Helm on `cks-cp`.

```sh
brew bundle --file .Brewfile                    # lima + kubectl
cluster/preflight.sh                            # read-only check: macOS, tools, CPU/RAM/disk, port 6443
cluster/up.sh                                   # create or resume; safe to re-run
EXTRA_CA=/path/corp-ca.pem cluster/up.sh        # behind a TLS-inspecting proxy
VMS_ONLY=1 cluster/up.sh                        # just the 2 VMs: do the kubeadm setup yourself

export KUBECONFIG=~/.kube/cks                   # from the Mac (API via localhost:6443)
limactl shell cks-cp                            # or work on the nodes, like in the exam

limactl shell --workdir / cks-cp sudo bash -s < cluster/install-kube-bench.sh   # kube-bench (any node)
```

| Action | Command |
|---|---|
| Install crictl | `limactl shell --workdir / cks-cp sudo bash -s < cluster/install-crictl.sh` (any node) |
| Stop | `limactl stop cks-worker cks-cp` |
| Start | `limactl start cks-cp cks-worker` (node IPs are stable across restarts) |
| Destroy | `cluster/down.sh` (VMs + `~/.kube/cks`; safe to re-run) |

## Access the nodes

```sh
limactl shell cks-cp                            # or cks-worker
ssh -F ~/.lima/cks-cp/ssh.config lima-cks-cp    # plain ssh/scp, e.g. from another terminal
```

You are the `lima` user (passwordless `sudo`). Add `Include ~/.lima/*/ssh.config` to the top of `~/.ssh/config` to drop the `-F`: `ssh lima-cks-worker`.
