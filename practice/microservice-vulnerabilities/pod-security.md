# Practice: Enforce the Pod Security Standards

CKS domain **Minimize Microservice Vulnerabilities**: "Use appropriate pod security standards". Find which namespaces enforce what, test a level before enforcing it, make a workload pass `restricted` with its `securityContext`, then set defaults for the whole cluster.

Written on 2026-12-13 for Kubernetes v1.37, from the Kubernetes docs linked below and the admission plugin's source. Run on the lab on 2026-12-13: every check gives the result shown.

## Levels and modes

The Pod Security Standards define three levels:

| Level | For | Refuses, for example |
|---|---|---|
| `privileged` | system Pods: CNI, kube-proxy, etcd | nothing |
| `baseline` | most apps | `privileged: true`, host namespaces (`hostNetwork`, `hostPID`, `hostIPC`), `hostPath` volumes, `hostPort`, added capabilities outside the default set, `host` in probes and lifecycle hooks |
| `restricted` | security-critical apps, less trusted users | everything `baseline` refuses, and a container that doesn't set `runAsNonRoot: true`, `allowPrivilegeEscalation: false`, `capabilities.drop: ["ALL"]` and a seccomp profile (`RuntimeDefault` or `Localhost`). Volumes other than configMap, csi, downwardAPI, emptyDir, ephemeral, persistentVolumeClaim, projected and secret |

`baseline` lets a container run as root. Only `restricted` refuses it.

The admission plugin `PodSecurity`, on by default, applies a level per namespace, from the namespace's labels:

```yaml
pod-security.kubernetes.io/<MODE>: <LEVEL>            # privileged, baseline or restricted
pod-security.kubernetes.io/<MODE>-version: <VERSION>  # v1.37, or latest (the default)
```

| Mode | A Pod that breaks the level | A Deployment, Job, ... whose Pod template breaks it |
|---|---|---|
| `enforce` | refused: `Forbidden` (403) | created, but its Pods are refused |
| `warn` | created, with a warning | created, with a warning |
| `audit` | created, with an annotation in the audit log | created, with an annotation in the audit log |

- **No label:** the mode is `privileged`, unless the API server's admission configuration sets other defaults (task 6).
- **Only `enforce` set:** `warn` takes the same level and version.
- **Checked when a Pod is created**, and on some updates. A running Pod is never stopped.

**Everything runs on the control plane** as the `lima` user.

```sh
# open a shell on the control plane
limactl shell cks-cp
```

## Setup

```sh
# legacy: an nginx Deployment that runs as root
k create ns legacy
k -n legacy create deployment old-app --image nginx:1.29
```

```sh
# and a log agent that reads the node's /var/log, kept in a file to create it again later
cat > log-agent.yaml <<'EOF'
apiVersion: v1
kind: Pod
metadata:
  name: log-agent
  namespace: legacy
spec:
  containers:
  - name: agent
    image: busybox:1.37
    command: ["sh", "-c", "tail -f /dev/null"]
    volumeMounts:
    - name: logs
      mountPath: /host/var/log
      readOnly: true
  volumes:
  - name: logs
    hostPath:
      path: /var/log
EOF
k apply -f log-agent.yaml
```

```sh
# apps: empty, for a new app
k create ns apps
```

Check: `k -n legacy get pods` shows two Pods `Running`.

## Tasks

Do them in order; each has a check. Solutions are at the end.

1. **Audit.** Which namespaces have Pod Security labels, with which mode and level? What applies to the others?
   Check: no namespace has a label, and the API server has no `--admission-control-config-file`: every mode is `privileged` in every namespace.

2. **Test before enforcing.** Without changing `legacy`, find which of its Pods `baseline` would refuse, then `restricted`.
   Check: for `baseline`, only `log-agent: hostPath volumes`. For `restricted`, both Pods. Afterwards, `k get ns legacy --show-labels` still shows no `pod-security` label.

3. **Enforce `baseline` on `legacy`, warn for `restricted`.** Then try three Pods in `legacy`:
   - `priv`: `busybox:1.37` running `sleep 1d`, with `privileged: true`;
   - `plain`: `nginxinc/nginx-unprivileged:1.29`, with no `securityContext`;
   - `log-agent` again: delete it, then apply `log-agent.yaml`.

   Check: the label prints a warning for `log-agent`, and both Pods keep running. `priv` is refused, `plain` is created with a `restricted` warning, and `log-agent` is refused.

4. **`restricted` for a new app.** Enforce `restricted` on `apps`, pinned to version `v1.37`. Create a Deployment `web` with the image `nginxinc/nginx-unprivileged:1.29`. The Deployment is created, but no Pod runs: find why.
   Check: the Deployment is `0/1`, its ReplicaSet wants 1 Pod and has 0, and the ReplicaSet's `FailedCreate` events say why.

5. **Make it pass.** Write the Deployment's manifest to `web.yaml` with `--dry-run=client -o yaml`, add what `restricted` needs, and replace the Deployment.
   Check: the rollout finishes and one Pod is `Running`. Inside it, `id` shows `uid=101(nginx)`, and `/proc/1/status` shows `CapEff: 0000000000000000`, `NoNewPrivs: 1` and `Seccomp: 2`.

6. **A default for every namespace.** New namespaces get no label, so nothing protects them. Make the API server apply defaults to every namespace without a label: `enforce` `baseline` and `warn` `restricted`, both pinned to `v1.37`. First find which namespace the default would break, and exempt it. Back up the manifest first.
   Check:
   - in a new namespace `team`, without labels, the Pod `priv` of task 3 is refused with `baseline:v1.37`, and `plain` is created with a `restricted:v1.37` warning;
   - in `kube-system`, `priv` passes a server dry run, without a warning;
   - in a new namespace `open` labeled `enforce=privileged`, `priv` passes a server dry run, with a `restricted:v1.37` warning.

7. **Diagnose.** Explain each result:
   - a. In `apps`, a Pod from `nginx:1.29` with the `securityContext` of task 5 is accepted, then stays in `CreateContainerConfigError`. Why? Does `runAsUser: 101` fix it?
   - b. The same Pod with `curlimages/curl:8.22.0` running `sleep 1d` also stays in `CreateContainerConfigError`, with a different message. Why, and what fixes it?
   - c. In task 4, `apps` only had the `enforce` label, yet `k create deployment` printed a warning. Why?
   - d. With task 6's defaults, you add the user `ci` to the exempted users and restart the API server. `ci` can now create the Pod `priv` in `team`. But a Deployment `ci` creates there with the same container stays at `0/1`, and `ci` saw no warning. Why?
   - e. In task 3, `log-agent` broke `baseline` but kept running after the label. When does it stop?

## Solutions

<details>
<summary>1. Audit</summary>

```sh
# one column per mode: empty means no label
k get ns -L pod-security.kubernetes.io/enforce,pod-security.kubernetes.io/warn,pod-security.kubernetes.io/audit
```

```
NAME              STATUS   AGE   ENFORCE   WARN   AUDIT
apps              Active   6s
default           Active   13d
kube-system       Active   13d
legacy            Active   6s
...
```

```sh
# cluster-wide defaults and exemptions would come from this file: no output, not set
sudo grep admission-control-config-file /etc/kubernetes/manifests/kube-apiserver.yaml
```

No label and no admission configuration: `enforce`, `warn` and `audit` are all `privileged`. Any Pod is accepted.
</details>

<details>
<summary>2. Test before enforcing</summary>

```sh
# --dry-run=server: the API server checks the running Pods against the new level, and saves nothing
k label --dry-run=server --overwrite ns legacy pod-security.kubernetes.io/enforce=baseline
```

```
namespace/legacy labeled (server dry run)
Warning: existing pods in namespace "legacy" violate the new PodSecurity enforce level "baseline:latest"
Warning: log-agent: hostPath volumes
```

```sh
k label --dry-run=server --overwrite ns legacy pod-security.kubernetes.io/enforce=restricted
```

```
Warning: existing pods in namespace "legacy" violate the new PodSecurity enforce level "restricted:latest"
Warning: log-agent: allowPrivilegeEscalation != false, unrestricted capabilities, restricted volume types, runAsNonRoot != true, seccompProfile
Warning: old-app-5bf44d9887-wrd86: allowPrivilegeEscalation != false, unrestricted capabilities, runAsNonRoot != true, seccompProfile
namespace/legacy labeled (server dry run)
```

```sh
# nothing saved: only kubernetes.io/metadata.name
k get ns legacy --show-labels
```

`old-app` runs as root and passes `baseline`: `baseline` blocks the known ways out of the container, not root.
</details>

<details>
<summary>3. Enforce baseline, warn for restricted</summary>

```sh
k label --overwrite ns legacy pod-security.kubernetes.io/enforce=baseline pod-security.kubernetes.io/warn=restricted
```

```
namespace/legacy labeled
Warning: existing pods in namespace "legacy" violate the new PodSecurity enforce level "baseline:latest"
Warning: log-agent: hostPath volumes
```

```sh
# both still Running: the label doesn't stop running Pods
k -n legacy get pods
```

```sh
# in a file without a namespace: task 6 uses it again
cat > priv.yaml <<'EOF'
apiVersion: v1
kind: Pod
metadata:
  name: priv
spec:
  containers:
  - name: priv
    image: busybox:1.37
    command: ["sleep", "1d"]
    securityContext:
      privileged: true
EOF
```

```sh
# refused
k -n legacy apply -f priv.yaml
```

```
Error from server (Forbidden): error when creating "priv.yaml": pods "priv" is forbidden: violates PodSecurity "baseline:latest": privileged (container "priv" must not set securityContext.privileged=true)
```

```sh
# created, with a warning: it passes baseline, not restricted
k -n legacy run plain --image nginxinc/nginx-unprivileged:1.29
```

```
Warning: would violate PodSecurity "restricted:latest": allowPrivilegeEscalation != false (container "plain" must set securityContext.allowPrivilegeEscalation=false), unrestricted capabilities (container "plain" must set securityContext.capabilities.drop=["ALL"]), runAsNonRoot != true (pod or container "plain" must set securityContext.runAsNonRoot=true), seccompProfile (pod or container "plain" must set securityContext.seccompProfile.type to "RuntimeDefault" or "Localhost")
pod/plain created
```

The warning lists every field to set: task 5's checklist.

```sh
# the same log agent, created again: refused
k -n legacy delete pod log-agent --now
k apply -f log-agent.yaml
```

```
Error from server (Forbidden): error when creating "log-agent.yaml": pods "log-agent" is forbidden: violates PodSecurity "baseline:latest": hostPath volumes (volume "logs")
```
</details>

<details>
<summary>4. restricted for a new app</summary>

```sh
# pinned: the rules of v1.37, even after an upgrade
k label ns apps pod-security.kubernetes.io/enforce=restricted pod-security.kubernetes.io/enforce-version=v1.37
k -n apps create deployment web --image nginxinc/nginx-unprivileged:1.29
```

```
deployment.apps/web created
Warning: would violate PodSecurity "restricted:v1.37": allowPrivilegeEscalation != false (...), unrestricted capabilities (...), runAsNonRoot != true (...), seccompProfile (...)
```

```sh
k -n apps get deploy,rs,pods
```

```
NAME                  READY   UP-TO-DATE   AVAILABLE   AGE
deployment.apps/web   0/1     0            0           5s

NAME                             DESIRED   CURRENT   READY   AGE
replicaset.apps/web-86c6bddd97   1         0         0       5s
```

No Pod at all. The ReplicaSet tries to create them, and the API server refuses each one:

```sh
k -n apps get events --field-selector reason=FailedCreate
```

```
... Error creating: pods "web-86c6bddd97-gn4r2" is forbidden: violates PodSecurity "restricted:v1.37": allowPrivilegeEscalation != false (container "nginx-unprivileged" must set securityContext.allowPrivilegeEscalation=false), ...
```
</details>

<details>
<summary>5. Make it pass</summary>

```sh
# the manifest kubectl would send, with the namespace
k -n apps create deployment web --image nginxinc/nginx-unprivileged:1.29 --dry-run=client -o yaml > web.yaml
vim web.yaml
```

Add two `securityContext` blocks: one for the Pod, one for the container.

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  labels:
    app: web
  name: web
  namespace: apps
spec:
  replicas: 1
  selector:
    matchLabels:
      app: web
  strategy: {}
  template:
    metadata:
      labels:
        app: web
    spec:
      securityContext:              # added: Pod level, for every container
        runAsNonRoot: true
        seccompProfile:
          type: RuntimeDefault
      containers:
      - image: nginxinc/nginx-unprivileged:1.29
        name: nginx-unprivileged
        resources: {}
        securityContext:            # added: container level only, these fields don't exist on the Pod
          allowPrivilegeEscalation: false
          capabilities:
            drop: ["ALL"]
status: {}
```

```sh
# replace: the Deployment exists, the file is complete
k replace -f web.yaml
k -n apps rollout status deployment web
```

```sh
# a new ReplicaSet with the Pod, the old one at 0
k -n apps get rs,pods
```

```sh
# what the container really gets
k -n apps exec deploy/web -- id
k -n apps exec deploy/web -- grep -E '^(NoNewPrivs|Seccomp|CapEff)' /proc/1/status
```

```
uid=101(nginx) gid=101(nginx) groups=101(nginx)
CapEff:	0000000000000000
NoNewPrivs:	1
Seccomp:	2
Seccomp_filters:	1
```

| Line | Means | From |
|---|---|---|
| `uid=101(nginx)` | not root | the image's user, checked by `runAsNonRoot` |
| `CapEff: 0000000000000000` | no capability | `capabilities.drop: ["ALL"]` |
| `NoNewPrivs: 1` | a setuid binary can't gain rights | `allowPrivilegeEscalation: false` |
| `Seccomp: 2` | a seccomp filter is active | `seccompProfile: RuntimeDefault` |
</details>

<details>
<summary>6. A default for every namespace</summary>

A default only applies where a mode has no label. So test it on the namespaces without an `enforce` label: `!` in a selector means "without this label".

```sh
# what a baseline default would break, where no enforce label overrides it
k label --dry-run=server ns -l '!pod-security.kubernetes.io/enforce' pod-security.kubernetes.io/enforce=baseline
```

```
Warning: existing pods in namespace "kube-system" violate the new PodSecurity enforce level "baseline:latest"
Warning: cilium-5cc85 (and 1 other pod): forbidden AppArmor profile, non-default capabilities, host namespaces, hostPath volumes, hostPort, probe or lifecycle host, privileged, seLinuxOptions, seccompProfile
Warning: cilium-envoy-2bnf7 (and 1 other pod): forbidden AppArmor profile, non-default capabilities, host namespaces, hostPath volumes, hostPort, probe or lifecycle host, seLinuxOptions
Warning: cilium-operator-fdbf9fc48-lppr7: host namespaces, hostPort, probe or lifecycle host
Warning: etcd-cks-cp (and 3 other pods): host namespaces, hostPath volumes, hostPort, probe or lifecycle host
Warning: kube-proxy-4ng2z (and 1 other pod): host namespaces, hostPath volumes, privileged
```

Only `kube-system`: the CNI, kube-proxy and the control plane's static Pods need the node (its network, its files, its ports). Exempt it. `legacy` and `apps` aren't listed: their labels win over any default.

```sh
# the admission configuration, in its own directory
sudo mkdir -p /etc/kubernetes/admission
sudo tee /etc/kubernetes/admission/config.yaml <<'EOF'
apiVersion: apiserver.config.k8s.io/v1
kind: AdmissionConfiguration
plugins:
- name: PodSecurity
  configuration:
    apiVersion: pod-security.admission.config.k8s.io/v1
    kind: PodSecurityConfiguration
    defaults:
      enforce: "baseline"
      enforce-version: "v1.37"
      audit: "privileged"
      audit-version: "latest"
      warn: "restricted"
      warn-version: "v1.37"
    exemptions:
      usernames: []
      runtimeClasses: []
      namespaces: ["kube-system"]
EOF
```

```sh
# back up the manifest outside manifests/, then edit it
sudo cp /etc/kubernetes/manifests/kube-apiserver.yaml /root/kube-apiserver.yaml.pss.bak
sudo vi /etc/kubernetes/manifests/kube-apiserver.yaml
```

Three additions: the flag, the mount, the volume.

```yaml
spec:
  containers:
  - command:
    - kube-apiserver
    ...
    - --enable-admission-plugins=NodeRestriction
    - --admission-control-config-file=/etc/kubernetes/admission/config.yaml   # added
    ...
    volumeMounts:
    - mountPath: /etc/kubernetes/admission                                    # added
      name: admission
      readOnly: true
    ...
  volumes:
  - hostPath:                                                                 # added
      path: /etc/kubernetes/admission
      type: Directory
    name: admission
```

```sh
# the kubelet restarts the API server: wait until it answers
sudo crictl ps --name kube-apiserver
k get --raw /readyz
```

```sh
# a new namespace: wait for its ServiceAccount, the controller manager restarts with the API server
k create ns team
k -n team wait --for=create sa/default --timeout=180s
```

```sh
# no pod-security label, and yet: refused by the default
k get ns team --show-labels
k -n team apply -f priv.yaml
```

```
Error from server (Forbidden): error when creating "priv.yaml": pods "priv" is forbidden: violates PodSecurity "baseline:v1.37": privileged (container "priv" must not set securityContext.privileged=true)
```

```sh
# created, with the warning of the default warn level
k -n team run plain --image nginxinc/nginx-unprivileged:1.29
```

```
Warning: would violate PodSecurity "restricted:v1.37": allowPrivilegeEscalation != false (...), unrestricted capabilities (...), runAsNonRoot != true (...), seccompProfile (...)
pod/plain created
```

```sh
# exempt: accepted, no warning
k -n kube-system apply --dry-run=server -f priv.yaml
```

```
pod/priv created (server dry run)
```

```sh
# a label replaces the default of its own mode only
k create ns open
k label ns open pod-security.kubernetes.io/enforce=privileged
k -n open wait --for=create sa/default --timeout=180s
k -n open apply --dry-run=server -f priv.yaml
```

```
pod/priv created (server dry run)
Warning: would violate PodSecurity "restricted:v1.37": privileged (container "priv" must not set securityContext.privileged=true), ...
```

`enforce` comes from the label (`privileged`), `warn` from the default (`restricted`): the namespace has no `warn` label.
</details>

<details>
<summary>7. Diagnose</summary>

a. `nginx:1.29` has no `USER`: it runs as root. Admission only checks that `runAsNonRoot` is `true`, it can't see the image. The kubelet checks the image's user before starting the container, and refuses:

```
container has runAsNonRoot and image will run as root (pod: "root-image_apps(...)", container: nginx)
```

`runAsUser: 101` passes the kubelet's check, but nginx then fails and restarts again and again (`Error`): the image expects to start as root.

```
nginx: [emerg] mkdir() "/var/cache/nginx/client_temp" failed (13: Permission denied)
```

Use an image built to run as a non-root user, like `nginxinc/nginx-unprivileged` in task 5.

b. The image's user is a name, `curl_user`. The kubelet can't tell if a name is root, so it refuses to start:

```
container has runAsNonRoot and image has non-numeric user (curl_user), cannot verify user is non-root (pod: "named-user_apps(...)", container: curl)
```

Set a numeric user: the UID of `curl_user` in that image. To find it, run the image once as its own user: no `securityContext`, in a namespace that doesn't enforce `restricted` (`apps` would refuse the Pod).

```sh
# prints the image's user, then deletes the Pod
k -n default run uidcheck --image curlimages/curl:8.22.0 --restart=Never --rm -i --command -- id
```

```
uid=100(curl_user) gid=101(curl_group) groups=101(curl_group)
```

The container can exit before kubectl attaches to it. kubectl then prints `couldn't attach to pod/uidcheck, falling back to streaming logs`, and the line twice: harmless.

Add `runAsUser: 100` to the Pod's `securityContext`: the Pod starts, and `id` inside it shows the same line.

c. With `enforce` set and no `warn` label, `warn` takes the `enforce` level and version, and `warn` is checked on Deployments too. That's why the warning says `restricted:v1.37`, the version pinned on `enforce`, while an explicit `warn` label with no version gives `restricted:latest`. Source: `PolicyToEvaluate`, "Default warn to the enforce level when explicitly set to a more restrictive level".

d. An exemption applies to the user who sends the request. `ci` sends the Deployment: exempt, so nothing is checked, not even `warn`. But `ci` doesn't create the Pods: the ReplicaSet controller does, as `system:serviceaccount:kube-system:replicaset-controller`, which isn't exempt. Its Pods are refused, in the ReplicaSet's events:

```
Error creating: pods "priv-deploy-96687b47d-jvg58" is forbidden: violates PodSecurity "baseline:v1.37": privileged (container "priv" must not set securityContext.privileged=true)
```

Don't exempt the controller instead: every user allowed to create a Deployment would be exempt. Exempt a namespace or a runtime class, or label the namespace.

The API server reads the admission configuration when it starts: after changing the file, restart it, for example with `sudo crictl stop $(sudo crictl ps --name kube-apiserver -q)`.

e. `PodSecurity` is an admission plugin: it checks requests, not running Pods. The label only warned. `log-agent` stops when it has to be created again: deleted, evicted, its node drained. The new Pod is refused, like in task 3. A container restarting inside the same Pod creates nothing, so nothing is checked. For a Pod of a Deployment, a rollout creates new Pods: they're refused, and the old ones keep running.
</details>

## Gotchas

- **`enforce` doesn't refuse Deployments**, only their Pods. A Deployment at `0/1` with no Pod: read the ReplicaSet's `FailedCreate` events (task 4).
- **Test a level with `k label --dry-run=server`** before enforcing it: it lists the running Pods that would break, and saves nothing (task 2).
- **`baseline` allows root.** Only `restricted` asks for `runAsNonRoot`.
- **`runAsNonRoot` is checked twice:** by admission (the field is set) and by the kubelet (the image's user). A root image or a named user passes admission, then stays in `CreateContainerConfigError` (task 7a, 7b).
- **Two fields are container-level only:** `allowPrivilegeEscalation` and `capabilities`. Set them on every container, init containers included. `runAsNonRoot` and `seccompProfile` can go on the Pod.
- **Only `NET_BIND_SERVICE`** may be added back under `restricted`, after `drop: ["ALL"]`.
- **Without a version label, a mode uses `latest`.** An upgrade can add controls (Host Probes / Lifecycle Hooks came in v1.34). Pin `<MODE>-version` to choose when.
- **`warn` follows `enforce`** when it has no label (task 7c).
- **A label doesn't stop running Pods** (task 7e).
- **A default isn't a label.** `k get ns --show-labels` doesn't show the defaults of the admission configuration: read the file passed with `--admission-control-config-file` too (tasks 1 and 6).
- **A label replaces the default of its own mode only.** `enforce=privileged` on a namespace still warns for the default `warn` level (task 6).
- **Exempting a user doesn't exempt their Deployments:** the ReplicaSet controller creates the Pods (task 7d).
- **One admission configuration file for every plugin:** `plugins:` is a list. Another plugin's settings, like `ImagePolicyWebhook`'s, go in the same file, not in a second flag.
- **After an API server restart, wait for the controllers.** The controller manager and the scheduler lose their lease and restart too. Until the controller manager is back, a new namespace has no `default` ServiceAccount, and its Pods are refused with `serviceaccount "default" not found`, before Pod Security even looks at them. Wait with `k -n <ns> wait --for=create sa/default`.

## Cleanup

```sh
k delete ns legacy apps team open
rm -f log-agent.yaml web.yaml priv.yaml
```

```sh
# task 6: the manifest from before, then the admission configuration
sudo cp /root/kube-apiserver.yaml.pss.bak /etc/kubernetes/manifests/kube-apiserver.yaml
k get --raw /readyz
sudo rm -r /etc/kubernetes/admission
```

Restore the manifest first: while the flag is there, the API server needs the directory to start.

## References

- [Kubernetes: Pod Security Standards](https://kubernetes.io/docs/concepts/security/pod-security-standards/)
- [Kubernetes: Pod Security Admission](https://kubernetes.io/docs/concepts/security/pod-security-admission/)
- [Kubernetes: Enforce Pod Security Standards with Namespace Labels](https://kubernetes.io/docs/tasks/configure-pod-container/enforce-standards-namespace-labels/)
- [Kubernetes: Configure a Security Context for a Pod or Container](https://kubernetes.io/docs/tasks/configure-pod-container/security-context/)
- [Kubernetes: Enforce Pod Security Standards by Configuring the Built-in Admission Controller](https://kubernetes.io/docs/tasks/configure-pod-container/enforce-standards-admission-controller/)
- [Source: `PolicyToEvaluate`, how `warn` defaults to `enforce`](https://github.com/kubernetes/kubernetes/blob/master/staging/src/k8s.io/pod-security-admission/api/helpers.go)
