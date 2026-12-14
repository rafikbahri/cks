# Practice: AppArmor and seccomp

CKS domain **System Hardening**: "Appropriately use kernel hardening tools such as AppArmor, seccomp". Load an AppArmor profile on a node and apply it to a Pod, write a seccomp profile, give every new Pod of a node the default seccomp profile, and recognize the mistakes that keep a Pod from starting or from stopping.

Written on 2026-12-14 for Kubernetes v1.37. Run on the lab on 2026-12-14: every check gives the result shown. Statements marked *(docs)* come from the Kubernetes docs linked below and weren't run.

## How they work

Both are Linux kernel features. The container runtime applies them when it starts the container; Kubernetes only says which profile to use.

| | AppArmor | seccomp |
|---|---|---|
| Limits | file access by path, signals, capabilities, network | system calls |
| The profile lives | on the node, loaded in the kernel with `apparmor_parser` | on the node, as a JSON file under `/var/lib/kubelet/seccomp/` |
| Pod field | `securityContext.appArmorProfile` | `securityContext.seccompProfile` |
| `type: Localhost` with `localhostProfile:` | the profile's **name** | a **path**, relative to `/var/lib/kubelet/seccomp/` |
| Other types | `RuntimeDefault`, `Unconfined` *(docs)* | `RuntimeDefault` (Pod Security practice), `Unconfined` *(docs)* |
| A Pod without the field gets | the runtime's profile, `cri-containerd.apparmor.d` | nothing, unless the kubelet has `seccompDefault: true` |
| Seen from the container | `/proc/1/attr/current` | `Seccomp:` in `/proc/1/status`: `0` none, `2` a filter |

Both fields also exist at the Pod level, for every container *(docs)*. This practice sets them on the container.

A seccomp profile has a default action and exceptions:

| Action | The system call |
|---|---|
| `SCMP_ACT_ALLOW` | runs |
| `SCMP_ACT_ERRNO` | fails with `EPERM`: `Operation not permitted` |
| `SCMP_ACT_LOG` | runs, and the kernel logs it |

**Two shells.** The profiles go on the node that runs the Pods, cks-worker; `k` runs on the control plane. Each block says where it runs.

```sh
limactl shell cks-worker     # the profiles, the kubelet, the kernel log
limactl shell cks-cp         # k
```

## Setup

```sh
# on cks-cp
k create ns harden
```

Check: `k get ns harden` shows it `Active`.

Every Pod of this practice runs `busybox:1.37` with `sleep 1d`, on cks-worker, with a `nodeSelector`: the profiles are only there.

## Tasks

Do them in order; each has a check. Solutions are at the end.

1. **Audit.** On cks-worker: is AppArmor on, and is there a seccomp profile directory? Then create a Pod `plain`, with no `securityContext`. Which AppArmor profile and which seccomp mode does it get?
   Check: AppArmor is enabled (`Y`), `/var/lib/kubelet/seccomp` doesn't exist. `plain` runs under `cri-containerd.apparmor.d (enforce)` and has `Seccomp: 0`.

2. **Load an AppArmor profile.** On cks-worker, write `/etc/apparmor.d/deny-write` with a profile `k8s-deny-write`: every file access allowed, except writes, which are denied and logged. It must also let `runc` stop the container. Load it.
   Check: `aa-status` lists `k8s-deny-write`.

3. **Apply it.** Create a Pod `deny-write` with this profile. Write a file, read a file, then delete the Pod.
   Check: the container runs under `k8s-deny-write (enforce)`. `touch /tmp/test` gives `Permission denied`, `cat /etc/hostname` works, and the kernel log on cks-worker has `apparmor="DENIED" operation="mknod" ... name="/tmp/test"`. The delete ends in about 30 s.

4. **A seccomp profile.** On cks-worker, write `/var/lib/kubelet/seccomp/profiles/deny-mkdir.json`: every system call allowed, except the ones that create a directory. Create a Pod `no-mkdir` with it.
   Check: `mkdir /tmp/d` gives `Operation not permitted`, `touch /tmp/f` works, and the container has `Seccomp: 2`.

5. **Seccomp for every Pod of the node.** Turn on `seccompDefault` in the kubelet of cks-worker. Create a Pod `plain2`, with no `securityContext`, like `plain`.
   Check: `plain2` has `Seccomp: 2`, `plain` still has `Seccomp: 0`, and `plain2`'s `securityContext` is empty in the API.

6. **Diagnose.** Explain each result:
   - a. A Pod with `localhostProfile: deny-write` stays in `CreateContainerError`. The profile is loaded.
   - b. A Pod with a `Localhost` seccomp profile stays in `CreateContainerError`. The same Pod works on another node.
   - c. With a profile like the one of task 2 but without its `signal` line, `k delete pod` never ends: the Pod stays `Terminating`. Why? Fix it without deleting the Pod's profile.
   - d. A colleague's profile has `deny /** w,`. Writes fail, but the kernel log shows nothing. Why?
   - e. On cks-worker, a seccomp profile that denies only `mkdir` blocks nothing: `mkdir` works. Why? How do you find which system call a command makes?

## Solutions

<details>
<summary>1. Audit</summary>

```sh
# on cks-worker
cat /sys/module/apparmor/parameters/enabled
sudo aa-status | head -3
sudo ls /var/lib/kubelet/seccomp
```

`Y`; `apparmor module is loaded.`, then the number of profiles loaded and in enforce mode (`118` and `24` on the lab); `No such file or directory`.

```sh
# on cks-cp: a Pod without securityContext, on cks-worker
k apply -f - <<'EOF'
apiVersion: v1
kind: Pod
metadata:
  name: plain
  namespace: harden
spec:
  nodeSelector:
    kubernetes.io/hostname: cks-worker     # the profiles are only on cks-worker
  containers:
  - name: app
    image: busybox:1.37
    command: ["sleep", "1d"]
EOF
k -n harden wait --for=condition=Ready pod/plain
k -n harden exec plain -- cat /proc/1/attr/current
k -n harden exec plain -- grep Seccomp /proc/1/status
```

`cri-containerd.apparmor.d (enforce)`: containerd's default profile, for every container that doesn't ask for another. `Seccomp: 0` and `Seccomp_filters: 0`: no seccomp at all. Without a `seccompProfile`, and without `seccompDefault` in the kubelet, the container runs `Unconfined`.
</details>

<details>
<summary>2. Load an AppArmor profile</summary>

```sh
# on cks-worker
sudo tee /etc/apparmor.d/deny-write >/dev/null <<'EOF'
#include <tunables/global>

profile k8s-deny-write flags=(attach_disconnected) {
  #include <abstractions/base>

  file,                         # every file access...
  signal (receive) peer=runc,   # runc stops the container

  audit deny /** w,             # ...except writes: denied, and logged
}
EOF
sudo apparmor_parser /etc/apparmor.d/deny-write
sudo aa-status | grep k8s-deny-write
```

`k8s-deny-write`, in the list of profiles in enforce mode.

- **The profile's name is the word after `profile`**, `k8s-deny-write`, not the file's name, `deny-write`. Pods use the name (task 6a).
- **`signal (receive) peer=runc`:** on this node, Ubuntu 24.04 runs `runc` under its own AppArmor label, `runc`. Without this line, the container can't receive runc's signals, not even `SIGKILL` (task 6c).
- **`audit deny`**, not `deny`: a `deny` rule alone denies without logging (task 6d).
- **To change a loaded profile**, edit the file and replace it: `sudo apparmor_parser -r /etc/apparmor.d/deny-write`. To unload it: `-R`.
</details>

<details>
<summary>3. Apply it</summary>

```sh
# on cks-cp
k apply -f - <<'EOF'
apiVersion: v1
kind: Pod
metadata:
  name: deny-write
  namespace: harden
spec:
  nodeSelector:
    kubernetes.io/hostname: cks-worker
  containers:
  - name: app
    image: busybox:1.37
    command: ["sleep", "1d"]
    securityContext:
      appArmorProfile:
        type: Localhost
        localhostProfile: k8s-deny-write   # the profile's name
EOF
k -n harden wait --for=condition=Ready pod/deny-write
k -n harden exec deny-write -- cat /proc/1/attr/current
k -n harden exec deny-write -- touch /tmp/test
k -n harden exec deny-write -- cat /etc/hostname
k -n harden exec deny-write -- sh -c 'echo hi > /dev/null'
```

`k8s-deny-write (enforce)`; `touch: /tmp/test: Permission denied`; the hostname; and `sh: can't create /dev/null: Permission denied`: `/**` covers `/dev` too.

```sh
# on cks-worker: the denials in the kernel log
sudo journalctl -k --since -5min | grep 'apparmor="DENIED"' | grep k8s-deny-write
```

Two lines, for example `apparmor="DENIED" operation="mknod" class="file" profile="k8s-deny-write" name="/tmp/test" ... comm="touch" requested_mask="c"`, then `operation="open" ... name="/dev/null" comm="sh" requested_mask="wc"`. `c` is create, `w` write.

```sh
# on cks-cp
k -n harden delete pod deny-write
```

Done in 32 s on the lab: `sleep` runs as PID 1 and ignores `SIGTERM`, so the kubelet waits for the 30 s grace period, then runc kills it. Without the `signal` line, it would never end (task 6c).
</details>

<details>
<summary>4. A seccomp profile</summary>

```sh
# on cks-worker
sudo mkdir -p /var/lib/kubelet/seccomp/profiles
sudo tee /var/lib/kubelet/seccomp/profiles/deny-mkdir.json >/dev/null <<'EOF'
{
  "defaultAction": "SCMP_ACT_ALLOW",
  "syscalls": [
    { "names": ["mkdir", "mkdirat"], "action": "SCMP_ACT_ERRNO" }
  ]
}
EOF
```

Every system call is allowed (`defaultAction`), except the two listed, which fail. Both, because the one a program calls depends on the architecture (task 6e).

```sh
# on cks-cp
k apply -f - <<'EOF'
apiVersion: v1
kind: Pod
metadata:
  name: no-mkdir
  namespace: harden
spec:
  nodeSelector:
    kubernetes.io/hostname: cks-worker
  containers:
  - name: app
    image: busybox:1.37
    command: ["sleep", "1d"]
    securityContext:
      seccompProfile:
        type: Localhost
        localhostProfile: profiles/deny-mkdir.json   # relative to /var/lib/kubelet/seccomp/
EOF
k -n harden wait --for=condition=Ready pod/no-mkdir
k -n harden exec no-mkdir -- mkdir /tmp/d
k -n harden exec no-mkdir -- touch /tmp/f
k -n harden exec no-mkdir -- grep Seccomp /proc/1/status
```

`mkdir: can't create directory '/tmp/d': Operation not permitted`; `touch` works; `Seccomp: 2` and `Seccomp_filters: 1`.

Seccomp denials aren't in the kernel log: `SCMP_ACT_ERRNO` only makes the call fail. To log, use `SCMP_ACT_LOG` (task 6e).
</details>

<details>
<summary>5. Seccomp for every Pod of the node</summary>

```sh
# on cks-worker: not set yet?
sudo grep -i seccomp /var/lib/kubelet/config.yaml
# back up the kubelet config, add the setting, restart the kubelet
sudo cp /var/lib/kubelet/config.yaml /root/kubelet-config.yaml.bak
echo "seccompDefault: true" | sudo tee -a /var/lib/kubelet/config.yaml
sudo systemctl restart kubelet
systemctl is-active kubelet
```

Nothing; then `seccompDefault: true`, the line `tee` adds; then `active`.

```sh
# on cks-cp: wait for the node, then plain2: the YAML of plain, with the name plain2
k wait --for=condition=Ready node/cks-worker
k apply -f - <<'EOF'
apiVersion: v1
kind: Pod
metadata:
  name: plain2
  namespace: harden
spec:
  nodeSelector:
    kubernetes.io/hostname: cks-worker
  containers:
  - name: app
    image: busybox:1.37
    command: ["sleep", "1d"]
EOF
k -n harden wait --for=condition=Ready pod/plain2
k -n harden exec plain2 -- grep Seccomp: /proc/1/status
k -n harden exec plain -- grep Seccomp: /proc/1/status
k -n harden get pod plain2 -o jsonpath='{.spec.securityContext}'
```

`Seccomp: 2` for `plain2`, `Seccomp: 0` for `plain`, and `{}`.

- **Only for the containers created after the restart:** `plain` keeps running without seccomp.
- **Only on this node:** each kubelet has its own config.
- **Invisible in the API:** the kubelet applies `RuntimeDefault` without changing the Pod. Pod Security checks the spec, so `plain2` still violates `restricted` *(docs)*.
</details>

<details>
<summary>6. Diagnose</summary>

a. The Pod uses the file's name:

```yaml
    securityContext:
      appArmorProfile:
        type: Localhost
        localhostProfile: deny-write     # the file's name
```

```sh
# on cks-cp
k -n harden get pod aa-filename
k -n harden get events --field-selector involvedObject.name=aa-filename
```

`CreateContainerError`, and the event `Failed`: `Error: failed to get container spec opts: failed to generate apparmor spec opts: apparmor profile not found deny-write`. `localhostProfile` takes the profile's name, as `aa-status` lists it: `k8s-deny-write`.

b. The JSON file isn't on the node that runs the Pod. On the lab, with `localhostProfile: profiles/nope.json`: `CreateContainerError`, and the event `Error: failed to create containerd container: cannot load seccomp profile "/var/lib/kubelet/seccomp/profiles/nope.json": open /var/lib/kubelet/seccomp/profiles/nope.json: no such file or directory`. The profile must be on every node where the Pod can run, or the Pod pinned to the nodes that have it. The same goes for AppArmor profiles: loaded on each node.

c. AppArmor also controls signals. To see it, take the line out and replace the profile, then start a Pod with it and delete the Pod:

```sh
# on cks-worker: the profile without its signal line
sudo sed -i '/signal (receive)/d' /etc/apparmor.d/deny-write
sudo apparmor_parser -r /etc/apparmor.d/deny-write
```

```sh
# on cks-cp: stuck, with the YAML of task 3 and the name stuck
k -n harden delete pod stuck --wait=false
k -n harden get pod stuck              # 45 s later: still Terminating
```

```sh
# on cks-worker
sudo journalctl -k --since -5min | grep 'operation="signal"'
```

`Terminating` after 45 s, and lines like `apparmor="DENIED" operation="signal" class="signal" profile="k8s-deny-write" comm="runc" requested_mask="receive" denied_mask="receive" signal=kill peer="runc"`: the container refuses runc's `SIGKILL`. The `peer` says which label to allow.

The fix: put the line back (the `tee` of task 2), and replace the profile. The running container switches to the new version:

```sh
# on cks-worker
sudo apparmor_parser -r /etc/apparmor.d/deny-write
```

```sh
# on cks-cp
k -n harden wait --for=delete pod/stuck --timeout=120s
```

Gone 42 s after the replace on the lab. Unloading the profile (`-R`) also frees the Pod, but leaves the profile unloaded.

d. In AppArmor, a `deny` rule denies without logging. With `deny /** w,`, on the lab: `touch: /tmp/test: Permission denied`, and `0` `DENIED` lines for the profile. With `audit deny /** w,`, every denial is logged (task 3). What no rule allows is denied and logged anyway: the signals of c.

e. cks-worker is `aarch64`: there's no `mkdir` system call, only `mkdirat`. A name that doesn't exist on the architecture is ignored: the Pod starts, `Seccomp: 2`, and `mkdir` works. To see which system call a command makes, log it:

```sh
# on cks-worker
sudo tee /var/lib/kubelet/seccomp/profiles/log-mkdir.json >/dev/null <<'EOF'
{
  "defaultAction": "SCMP_ACT_ALLOW",
  "syscalls": [
    { "names": ["mkdir", "mkdirat"], "action": "SCMP_ACT_LOG" }
  ]
}
EOF
```

Start a Pod `log-mkdir` with `localhostProfile: profiles/log-mkdir.json`, run `mkdir /tmp/logged` in it, then read the kernel log:

```sh
# on cks-worker
sudo journalctl -k --since -5min | grep type=1326
```

One line: `type=1326 ... comm="mkdir" exe="/bin/mkdir" sig=0 arch=c00000b7 syscall=34 compat=0 ... code=0x7ffc0000`. `type=1326` is a seccomp record, `arch=c00000b7` aarch64, `syscall=34` `mkdirat` on aarch64 (the only one of the two that exists there), `code=0x7ffc0000` the action `SCMP_ACT_LOG`. On amd64, `mkdir` also exists as a system call: list both.

Log only the calls you suspect. On the lab, with `"defaultAction": "SCMP_ACT_LOG"`, the log got 10 lines, all from `runc:[2:INIT]` starting the container, then `kauditd_printk_skb: 496 callbacks suppressed`. Without `auditd`, the kernel prints at most 10 audit lines every 5 s (`/proc/sys/kernel/printk_ratelimit` and `printk_ratelimit_burst`).
</details>

## Gotchas

- **The profiles live on the nodes.** Load the AppArmor profile and copy the seccomp file on every node where the Pod can run, or pin the Pod (task 6b).
- **`localhostProfile`: a name for AppArmor, a path for seccomp.** AppArmor: the word after `profile`. Seccomp: relative to `/var/lib/kubelet/seccomp/` (tasks 3, 4, 6a).
- **No seccomp by default.** `Seccomp: 0`, until the Pod sets a `seccompProfile` or the kubelet has `seccompDefault: true` (tasks 1, 5).
- **`seccompDefault`: per node, new containers only, not in the API** (task 5).
- **AppArmor controls signals too.** A profile without a `signal` rule leaves its Pods `Terminating` forever. Read the `peer` of the `DENIED` line: `runc` on the lab (task 6c).
- **`deny` is silent, `audit deny` logs** (task 6d).
- **`/**` includes `/dev/null`:** a profile that denies every write breaks `> /dev/null` (task 3).
- **`apparmor_parser -r` replaces a profile**, and running containers switch to it. `-R` unloads it (task 6c).
- **System call names depend on the architecture.** List `mkdir` and `mkdirat`, `open` and `openat` (task 6e).
- **`SCMP_ACT_LOG` without `auditd`: 10 lines every 5 s.** Log a few calls, not all of them (task 6e).
- **Where to look.** `CreateContainerError`: the Pod's events. AppArmor denials and seccomp logs: `journalctl -k` on the node. There's no `crictl` on cks-worker in this lab, and none is needed.
- **Annotations are the old way** *(docs)*: `container.apparmor.security.beta.kubernetes.io/<container>` was replaced by the `appArmorProfile` field. Use the field.

## Cleanup

```sh
# on cks-cp: the Pods first
k delete ns harden
```

```sh
# on cks-worker: once the Pods are gone, the profiles, then the kubelet config from before
sudo apparmor_parser -R /etc/apparmor.d/deny-write
sudo rm /etc/apparmor.d/deny-write
sudo rm -r /var/lib/kubelet/seccomp
sudo cp /root/kubelet-config.yaml.bak /var/lib/kubelet/config.yaml
sudo systemctl restart kubelet
sudo rm /root/kubelet-config.yaml.bak
```

Check: `sudo aa-status | grep -c k8s-deny-write` gives `0`, `sudo grep -c -i seccompDefault /var/lib/kubelet/config.yaml` gives `0`, and `systemctl is-active kubelet` gives `active`.

## References

- [Kubernetes: Restrict a Container's Access to Resources with AppArmor](https://kubernetes.io/docs/tutorials/security/apparmor/)
- [Kubernetes: Restrict a Container's Syscalls with seccomp](https://kubernetes.io/docs/tutorials/security/seccomp/)
- [Kubernetes: Kubelet configuration (v1beta1), `seccompDefault`](https://kubernetes.io/docs/reference/config-api/kubelet-config.v1beta1/)
- [Kubernetes: Pod Security Standards](https://kubernetes.io/docs/concepts/security/pod-security-standards/)
- [AppArmor](https://apparmor.net/)
