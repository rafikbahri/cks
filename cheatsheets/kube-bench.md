# kube-bench cheatsheet

Commands run as root on a node. Install with `cluster/install-kube-bench.sh` (see the cluster README).

kube-bench 0.16.0 maps Kubernetes up to 1.34, so on 1.37 pass `--benchmark cis-1.12`.

## Run

```sh
kube-bench run --targets master,controlplane,etcd,policies --benchmark cis-1.12   # control plane node
kube-bench run --targets node --benchmark cis-1.12                                # worker node
```

| Check ID starts with | `--targets` |
|---|---|
| 1 | `master` |
| 2 | `etcd` |
| 3 | `controlplane` |
| 4 | `node` |
| 5 | `policies` |

## Only the failures

```sh
kube-bench run --targets master --benchmark cis-1.12 | grep '^\[FAIL\]'
```

## One check: details and remediation

```sh
kube-bench run --targets master --benchmark cis-1.12 --check 1.3.2
```

Re-run the same command after fixing to confirm the PASS.

## Benchmarks

```sh
ls /etc/kube-bench/cfg                                                             # installed benchmarks
sed -n '/^version_mapping:/,/^target_mapping:/p' /etc/kube-bench/cfg/config.yaml   # Kubernetes version -> benchmark
```

This silences the "Kubernetes version was not auto-detected" warning:

```sh
export KUBECONFIG=/etc/kubernetes/admin.conf
```
