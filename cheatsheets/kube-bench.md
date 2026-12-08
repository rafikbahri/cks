# kube-bench cheatsheet

Commands run as root on a node. Install with `cluster/install-kube-bench.sh` (see the cluster README).

kube-bench 0.17.0 maps Kubernetes up to 1.35, so on 1.37 pass `--benchmark cis-2.0`. Without it, kube-bench assumes 1.18 and loads an old benchmark with other check numbers.

## Run

```sh
kube-bench run --targets master,controlplane,etcd,policies --benchmark cis-2.0   # control plane node
kube-bench run --targets node --benchmark cis-2.0                                # worker node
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
kube-bench run --targets master --benchmark cis-2.0 | grep '^\[FAIL\]'
```

## One check: details and remediation

```sh
kube-bench run --targets master --benchmark cis-2.0 --check 1.3.2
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
