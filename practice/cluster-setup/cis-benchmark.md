# Practice: Review and fix the cluster with the CIS benchmark

CKS domain **Cluster Setup**: "Use CIS benchmark to review the security configuration of Kubernetes components", "Protect node metadata and endpoints", "Verify platform binaries before deploying". Run kube-bench, fix what it finds in the control plane's static Pods and the kubelet's config, close the kubelet API, and check binaries against the release checksums. Node metadata (the cloud metadata endpoint) is in the [NetworkPolicy practice](network-policies.md), task 6.

Verified on this lab on 2026-12-07: Kubernetes v1.37.3 (kubeadm), kube-bench 0.17.0, benchmark `cis-2.0`: the scans of kubeadm's defaults, the file paths and the binary checksums. **Not run yet: the break step and the fixes.** Their expected results come from the Kubernetes docs linked below.

## Where kubeadm keeps the settings

| Component | Settings | Applied by |
|---|---|---|
| kube-apiserver, kube-controller-manager, kube-scheduler, etcd | flags in the static Pod manifests `/etc/kubernetes/manifests/<component>.yaml` | the kubelet: it recreates the Pod when the file changes |
| kubelet | `/var/lib/kubelet/config.yaml` (`KubeletConfiguration`), a few flags in `/var/lib/kubelet/kubeadm-flags.env` | `sudo systemctl restart kubelet` |

kube-bench reads the flags of the running processes and the config files, and compares them with the benchmark.

**Runs on both nodes**, as the `lima` user, `sudo` for root commands. `kubectl` works on the control plane only. One terminal per node:

```sh
# control plane, then worker in a second terminal
limactl shell cks-cp
limactl shell cks-worker
```

## Setup

Tools, from the Mac in this repo (safe to re-run):

```sh
# kube-bench on both nodes, crictl on the control plane
for n in cks-cp cks-worker; do limactl shell --workdir / $n sudo bash -s < cluster/install-kube-bench.sh; done
limactl shell --workdir / cks-cp sudo bash -s < cluster/install-crictl.sh
```

Backups, **outside** `/etc/kubernetes/manifests` (see [Gotchas](#gotchas)):

```sh
# on cks-cp
sudo mkdir -p /root/cis-backup
sudo cp -p /etc/kubernetes/manifests/*.yaml /var/lib/kubelet/config.yaml /root/cis-backup/
```

```sh
# on cks-worker
sudo mkdir -p /root/cis-backup
sudo cp -p /var/lib/kubelet/config.yaml /root/cis-backup/
```

kubeadm's defaults already pass the checks that exam clusters usually fail. Break them:

```sh
# on cks-cp: the API server authorizes every request
sudo sed -i 's/--authorization-mode=Node,RBAC/--authorization-mode=AlwaysAllow/' /etc/kubernetes/manifests/kube-apiserver.yaml
```

```sh
# on cks-worker: kubelet API open to anonymous users, plus the unauthenticated read-only port
sudo sed -i -e '/anonymous:/{n;s/enabled: false/enabled: true/}' -e 's/mode: Webhook/mode: AlwaysAllow/' -e '$a readOnlyPort: 10255' /var/lib/kubelet/config.yaml
sudo systemctl restart kubelet
```

The API server restarts. On `cks-cp`, wait until it answers again:

```sh
# CREATED says seconds ago, then the API answers ok
sudo crictl ps --name kube-apiserver
k get --raw /readyz; echo
```

The worker's IP, for the checks run from `cks-cp`:

```sh
# worker InternalIP
W=$(k get node cks-worker -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}')
```

## Tasks

Do them in order; each has a check. Solutions are at the end.

1. **Scan.** Run kube-bench on each node, with the benchmark for this cluster's version, and show only the failures. Control plane: targets `master` and `etcd`. Worker: target `node`.
   Check: on `cks-cp` the FAILs include 1.2.6, 1.2.7, 1.2.8 (authorization) and 1.2.15, 1.3.2, 1.4.1 (profiling). On `cks-worker`: 4.1.1, 4.1.9, 4.2.1, 4.2.2. Where is 4.2.4, the read-only port?

2. **API server authorization.** Every ServiceAccount can read every Secret:
   ```sh
   # a ServiceAccount without any RBAC
   k auth can-i list secrets -A --as system:serviceaccount:default:default
   ```
   Fix 1.2.6 to 1.2.8.
   Check: the same command answers `no`, and the three checks PASS.

3. **Profiling.** Turn profiling off in the API server, the controller manager and the scheduler (1.2.15, 1.3.2, 1.4.1).
   Check: the three checks PASS, and every control-plane Pod is `Running`:
   ```sh
   # control-plane Pods
   k -n kube-system get pod -l tier=control-plane
   ```

4. **Kubelet API.** From `cks-cp`, anyone can list the worker's Pods without credentials:
   ```sh
   # kubelet API (HTTPS) and read-only port (HTTP)
   curl -sk https://$W:10250/pods | head -c 200; echo
   curl -s http://$W:10255/pods | head -c 200; echo
   ```
   Fix 4.2.1, 4.2.2 and 4.2.4 on the worker.
   Check: 10250 answers `Unauthorized`, 10255 refuses the connection, and `k logs` still works for a Pod on the worker:
   ```sh
   # the Cilium agent on cks-worker
   k -n kube-system logs --tail 1 $(k -n kube-system get pod -l k8s-app=cilium --field-selector spec.nodeName=cks-worker -o name)
   ```

5. **Ownership and permissions.** Fix 1.1.12 (etcd data directory) on `cks-cp`, and 4.1.1 and 4.1.9 (kubelet files) on both nodes.
   Check: the checks PASS, and etcd is still `Running`.

6. **Platform binaries.**
   - a. Are `kubelet`, `kubeadm` and `kubectl` on `cks-cp` the official builds of the version the node runs?
   - b. One of these copies of `kubectl` was altered. Find it with the release checksum and delete it.
     ```sh
     # three copies of kubectl, one altered at random
     sudo mkdir -p /opt/candidates
     for i in 1 2 3; do sudo cp /usr/bin/kubectl /opt/candidates/kubectl-$i; done
     echo | sudo tee -a /opt/candidates/kubectl-$((RANDOM % 3 + 1)) >/dev/null
     ```
   Check: a. three `OK`. b. two files left in `/opt/candidates`, both `OK`.

7. **Diagnose.** Explain each result:
   - a. 1.2.5 FAILs. Set `--kubelet-certificate-authority=/etc/kubernetes/pki/ca.crt` on the API server, as the remediation says: `k logs` now fails for every Pod. Why, and what would fix 1.2.5 without breaking logs? Remove the flag afterwards.
   - b. 1.2.16 asks for `--audit-log-path`. Adding just that flag makes the check PASS. What does the API server write to that file?
   - c. After a manifest edit (try `--profiling=flase`), `k` answers `connection refused` for minutes. Where is the error?

## Solutions

<details>
<summary>1. Scan</summary>

```sh
# cks-cp: control plane (1.x) and etcd (2.x)
sudo kube-bench run --targets master,etcd --benchmark cis-2.0 | grep '^\[FAIL\]'
```

```sh
# cks-worker: kubelet (4.x), warnings included
sudo kube-bench run --targets node --benchmark cis-2.0 | grep -E '^\[(FAIL|WARN)\]'
```

kube-bench picks the benchmark from the Kubernetes version, but 0.17.0 maps versions only up to 1.35. On 1.37 without `--benchmark`, it assumes 1.18 and loads an old benchmark with other numbers: there, 4.2.6 is `--protect-kernel-defaults`.

```sh
# Kubernetes version -> benchmark
sed -n '/^version_mapping:/,/^target_mapping:/p' /etc/kube-bench/cfg/config.yaml | grep '"1\.'
```

4.2.4 is a WARN, not a FAIL: the check isn't scored, so kube-bench reports its failure as a warning. Read the WARNs too.

```sh
# one check, with its remediation
sudo kube-bench run --targets master --benchmark cis-2.0 --check 1.2.6
```
</details>

<details>
<summary>2. API server authorization</summary>

```sh
# set --authorization-mode=Node,RBAC
sudo vi /etc/kubernetes/manifests/kube-apiserver.yaml
```

```sh
# wait for the new container, then for the API
sudo crictl ps --name kube-apiserver
k get --raw /readyz; echo
```

```sh
# the three checks
sudo kube-bench run --targets master --benchmark cis-2.0 --check 1.2.6,1.2.7,1.2.8
```

`AlwaysAllow` skips authorization: any authenticated caller, every ServiceAccount token included, may do anything. `Node` limits kubelets to what their own Pods need, `RBAC` handles everyone else. `Node,RBAC` is kubeadm's default.
</details>

<details>
<summary>3. Profiling</summary>

In each manifest, add the flag to the command list, under `- kube-apiserver`, `- kube-controller-manager` or `- kube-scheduler`:

```yaml
    - --profiling=false
```

```sh
# one component at a time: edit, wait until it runs again, then the next
sudo vi /etc/kubernetes/manifests/kube-apiserver.yaml
sudo vi /etc/kubernetes/manifests/kube-controller-manager.yaml
sudo vi /etc/kubernetes/manifests/kube-scheduler.yaml
```

```sh
# the three checks
sudo kube-bench run --targets master --benchmark cis-2.0 --check 1.2.15,1.3.2,1.4.1
```

Profiling serves `/debug/pprof`: runtime internals, useful for debugging, not needed in production.
</details>

<details>
<summary>4. Kubelet API</summary>

On `cks-worker`, in `/var/lib/kubelet/config.yaml`:

```yaml
authentication:
  anonymous:
    enabled: false
...
authorization:
  mode: Webhook
```

and delete the `readOnlyPort: 10255` line: the default, 0, disables the port.

```sh
# the kubelet reads its config only when it starts
sudo systemctl restart kubelet
```

```sh
# the three checks
sudo kube-bench run --targets node --benchmark cis-2.0 --check 4.2.1,4.2.2,4.2.4
```

Port 10250 is the kubelet's API: besides `/pods`, it serves container logs and runs commands in containers. With anonymous access and `AlwaysAllow`, anyone who reaches the node can use all of it. Port 10255 serves the read-only part with no authentication at all.

- `anonymous.enabled: false`: requests without credentials get **401** Unauthorized.
- `mode: Webhook`: the kubelet asks the API server whether the caller may do it. With only this one fixed, anonymous requests get **403** Forbidden.

`k logs` and `k exec` keep working: the API server calls the kubelet with its own client certificate (`--kubelet-client-certificate`).
</details>

<details>
<summary>5. Ownership and permissions</summary>

The remediation for 1.1.12 says `chown etcd:etcd`, but kubeadm creates no `etcd` user:

```sh
# on cks-cp: a system user for etcd, then the data directory
sudo useradd --system --no-create-home --shell /usr/sbin/nologin etcd
sudo chown -R etcd:etcd /var/lib/etcd
```

The directory is already `700`; the benchmark also wants a dedicated owner. kubeadm's etcd runs as root, so it keeps working.

```sh
# on both nodes: the kubelet unit file and config
sudo chmod 600 /lib/systemd/system/kubelet.service /var/lib/kubelet/config.yaml
```

4.1.1 checks the unit file, not kubeadm's drop-in `kubelet.service.d/10-kubeadm.conf`. `-v 3` shows which files kube-bench reads:

```sh
# the kubelet files kube-bench uses
sudo kube-bench run --targets node --benchmark cis-2.0 --check 4.1.1 -v 3 2>&1 | grep 'kubelet uses'
```

```sh
# 1.1.12, on cks-cp
sudo kube-bench run --targets master --benchmark cis-2.0 --check 1.1.12
```

```sh
# 4.1.1 and 4.1.9, on both nodes
sudo kube-bench run --targets node --benchmark cis-2.0 --check 4.1.1,4.1.9
```
</details>

<details>
<summary>6. Platform binaries</summary>

```sh
# the release and architecture the node runs, e.g. v1.37.3 arm64
V=$(kubelet --version | cut -d' ' -f2); A=$(dpkg --print-architecture); echo $V $A
```

a. Each release binary has its checksum next to it on `dl.k8s.io`. The `.sha512` file holds only the hash: add the file name for `--check`.

```sh
# each installed binary against its release checksum
for b in kubelet kubeadm kubectl; do
  curl -fsSLO "https://dl.k8s.io/release/$V/bin/linux/$A/$b.sha512"
  echo "$(cat $b.sha512)  $(command -v $b)" | sha512sum --check
done
```

On this lab the binaries from the `pkgs.k8s.io` apt packages match the release checksums.

b.

```sh
# each candidate against the kubectl checksum from a.
for f in /opt/candidates/*; do echo "$(cat kubectl.sha512)  $f" | sha512sum --check; done
```

```sh
# delete the one that FAILED, for example
sudo rm /opt/candidates/kubectl-2
```

On kubeadm, the control-plane components run from container images: the binaries on a node are the kubelet, kubeadm and kubectl.
</details>

<details>
<summary>7. Diagnose</summary>

a. With the flag, the API server verifies each kubelet's serving certificate against the cluster CA. kubeadm's kubelets serve a self-signed certificate, issued by their own CA:

```sh
# issuer: <node>-ca@..., not kubernetes
sudo openssl x509 -in /var/lib/kubelet/pki/kubelet.crt -noout -issuer
```

So every call from the API server to a kubelet fails: `logs`, `exec`, `port-forward`. The fix, in order: each kubelet requests a serving certificate from the cluster CA (`serverTLSBootstrap: true`), you approve the requests, then you add the flag. Step by step in [TLS between the API server and the kubelets](tls.md).

b. Nothing. About `--audit-policy-file`, the [Auditing](https://kubernetes.io/docs/tasks/debug/debug-cluster/audit/) page says: "If the flag is omitted, no events are logged". Without a `hostPath` volume, the file would also stay inside the container. kube-bench checks that the flag is set, not that auditing works.

c. The kubelet keeps restarting an API server container that exits right away. Its logs say why:

```sh
# exited API server containers, then the logs of one
sudo crictl ps -a --name kube-apiserver
sudo crictl logs <container-id>
```

The logs also stay in `/var/log/pods/kube-system_kube-apiserver-cks-cp_*/kube-apiserver/` once the container is gone. If no container shows up at all, the manifest itself doesn't parse: the kubelet says so in `sudo journalctl -u kubelet -f`. Fix the typo, or restore the backup.
</details>

## Not fixed here

| Check | Why | Where |
|---|---|---|
| 1.2.5 `--kubelet-certificate-authority` | needs kubelet serving certificates from the cluster CA first | task 7a, [tls.md](tls.md) |
| 1.2.16 to 1.2.19 audit log | needs an audit policy and volumes, not just flags | Monitoring, Logging and Runtime Security |
| 1.2.30 `--service-account-extend-token-expiration` | with the default `true`, tokens injected into Pods are extended up to 1 year | Cluster Hardening (ServiceAccounts) |
| WARNs | manual checks: read each one. Some are topics of their own: 4.2.14 seccomp default, 5.x policies | System Hardening, Cluster Hardening |

## Gotchas

- **Pass `--benchmark`.** kube-bench 0.17.0 maps Kubernetes up to 1.35. On 1.37 it assumes 1.18 with only a warning, and the check numbers no longer match.
- **Back up outside `/etc/kubernetes/manifests`.** The kubelet reads every file there whose name doesn't start with a dot: `kube-apiserver.yaml.bak` is read as a manifest too.
- **Static Pods restart on their own, the kubelet doesn't.** Save a manifest and the kubelet recreates the Pod. Change `/var/lib/kubelet/config.yaml` and nothing happens until `systemctl restart kubelet`.
- **One component at a time.** While the API server restarts, `kubectl` fails. Check it's back (`crictl ps`, `k get --raw /readyz`) before the next edit, so you know which edit broke what.
- **Remediations are generic.** They name paths and users your cluster may not have (the `etcd` user). `-v 3` shows the files kube-bench actually checked.
- **PASS means the setting is there, not that it works** (task 7b).

## Cleanup

Keep the fixes: they're what a hardened kubeadm cluster looks like. Remove the candidates:

```sh
# on cks-cp
sudo rm -r /opt/candidates
```

To practise again from scratch, restore kubeadm's defaults, then redo the break step:

```sh
# on cks-cp
sudo cp /root/cis-backup/kube-apiserver.yaml /root/cis-backup/kube-controller-manager.yaml /root/cis-backup/kube-scheduler.yaml /etc/kubernetes/manifests/
sudo chown -R root:root /var/lib/etcd && sudo userdel etcd
sudo chmod 644 /lib/systemd/system/kubelet.service /var/lib/kubelet/config.yaml
```

```sh
# on cks-worker
sudo cp /root/cis-backup/config.yaml /var/lib/kubelet/config.yaml && sudo systemctl restart kubelet
sudo chmod 644 /lib/systemd/system/kubelet.service /var/lib/kubelet/config.yaml
```

## References

- [CIS Kubernetes Benchmark](https://www.cisecurity.org/benchmark/kubernetes)
- [kube-bench](https://github.com/aquasecurity/kube-bench)
- [Kubernetes: Kubelet authentication/authorization](https://kubernetes.io/docs/reference/access-authn-authz/kubelet-authn-authz/)
- [Kubernetes: Kubelet configuration (v1beta1)](https://kubernetes.io/docs/reference/config-api/kubelet-config.v1beta1/)
- [Kubernetes: kube-apiserver flags](https://kubernetes.io/docs/reference/command-line-tools-reference/kube-apiserver/)
- [Kubernetes: Create static Pods](https://kubernetes.io/docs/tasks/configure-pod-container/static-pod/)
- [Kubernetes: Kubelet serving certificates with kubeadm](https://kubernetes.io/docs/tasks/administer-cluster/kubeadm/kubeadm-certs/#kubelet-serving-certs)
- [Kubernetes: Auditing](https://kubernetes.io/docs/tasks/debug/debug-cluster/audit/)
- [Kubernetes: Install kubectl on Linux (checksum)](https://kubernetes.io/docs/tasks/tools/install-kubectl-linux/)
