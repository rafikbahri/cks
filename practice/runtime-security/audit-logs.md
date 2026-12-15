# Practice: Kubernetes Audit Logs

CKS domain **Monitoring, Logging and Runtime Security**: "Use Kubernetes audit logs to monitor access". Write an audit policy, turn auditing on in the API server, keep Secret values out of the log, find who did what with `jq`, and recognize the mistakes that keep the API server from starting.

Written on 2026-12-14 for Kubernetes v1.37. Run on the lab on 2026-12-14: every check gives the result shown. Statements marked *(docs)* come from the Kubernetes docs page they link to, and weren't run on the lab.

## How auditing works

The API server writes an event for each request, as its policy says: what to log, and how much. With no policy and no log file, it writes nothing.

The policy is a list of rules. **The first rule that matches a request decides its level.**

| Level | The event contains |
|---|---|
| `None` | no event |
| `Metadata` | who (user, groups, impersonated user), what (verb, resource, namespace, name), when, from where (source IP, user agent), the answer's code, annotations. No object |
| `Request` | the metadata and the object sent, for requests to resources only *([docs](https://kubernetes.io/docs/tasks/debug/debug-cluster/audit/#audit-policy))* |
| `RequestResponse` | the metadata, the object sent and the object returned |

A request goes through stages, and each stage can give an event:

| Stage | When |
|---|---|
| `RequestReceived` | the request has just arrived |
| `ResponseStarted` | the response has started, for requests that last, like `watch` |
| `ResponseComplete` | the response is complete |
| `Panic` | a panic occurred *([docs](https://kubernetes.io/docs/tasks/debug/debug-cluster/audit/))* |

A rule matches on `users`, `userGroups`, `verbs`, `resources`, `namespaces` and `nonResourceURLs` *([docs](https://kubernetes.io/docs/reference/config-api/apiserver-audit.v1/#audit-k8s-io-v1-PolicyRule))*. An entry of `resources` has a `group`, `resources` and `resourceNames` *([docs](https://kubernetes.io/docs/reference/config-api/apiserver-audit.v1/#audit-k8s-io-v1-GroupResources))*. `omitStages` drops stages for the whole policy, as in task 2, or for one rule *([docs](https://kubernetes.io/docs/reference/config-api/apiserver-audit.v1/#audit-k8s-io-v1-PolicyRule))*.

The API server's flags, as `kube-apiserver --help` describes them on the lab:

| Flag | Sets | In this practice |
|---|---|---|
| `--audit-policy-file` | the policy | `/etc/kubernetes/audit/policy.yaml` |
| `--audit-log-path` | the log file | `/var/log/kubernetes/audit/audit.log` |
| `--audit-log-maxage` | days to keep the old files (default 366) | `7` |
| `--audit-log-maxbackup` | old files kept (default 100) | `2` |
| `--audit-log-maxsize` | MB before the file is rotated (default 100) | `50` |

**Everything runs on the control plane** as the `lima` user.

```sh
# open a shell on the control plane
limactl shell cks-cp
```

## Setup

```sh
# store: a Secret, and a ServiceAccount allowed to read and delete Secrets
k create ns store
k -n store create secret generic api-key --from-literal=key=demo-ApiKey7
k -n store create sa ci
k -n store create role secret-manager --verb get,list,delete --resource secrets
k -n store create rolebinding ci-secrets --role secret-manager --serviceaccount store:ci
```

Check: `k -n store get secrets` lists `api-key`.

## Tasks

Do them in order; each has a check. Solutions are at the end.

1. **Audit.** Is auditing on?
   Check: the API server's manifest has no `--audit` flag, and `/var/log/kubernetes` doesn't exist.

2. **Turn auditing on.** Write the policy `/etc/kubernetes/audit/policy.yaml`, with these rules in this order:
   - nothing for the reads (`get`, `list`, `watch`) made by the nodes: the kubelets, users of the group `system:nodes`;
   - Secrets and ConfigMaps at `Metadata`;
   - in `store`, the changes (`create`, `update`, `patch`, `delete`) to Pods and Deployments at `RequestResponse`;
   - everything else at `Metadata`;
   - and no event at the stage `RequestReceived`.

   Log to `/var/log/kubernetes/audit/audit.log`, and keep 2 old files of at most 50 MB, for 7 days. Back up the manifest first.
   Check: the API server is ready again, and `audit.log` holds one JSON event per line, `"kind":"Event"`.

3. **Secrets: audit tells who and what, never the content.** Read `api-key` with `-o yaml`, then create a Secret `db-pass` with `password=demo-DbPass3`. Find both requests in the log.
   Check: two events at `Metadata`, the `get` of `api-key` and the `create` of `db-pass`, by `kubernetes-admin`. Neither value is in the log, in plain text or in base64.

4. **Changes in store, in full.** Create a Deployment `storefront` and a Pod `web`, both from `nginx:1.29`, then delete `web`. Which events are at `RequestResponse`? Who created the Deployment's Pod?
   Check: the `create` of `storefront` and `web` and the `delete` of `web` are at `RequestResponse`, with the objects, and the request that created `web` contains its image, `nginx:1.29`. The Deployment's Pod is created by `system:serviceaccount:kube-system:replicaset-controller`. The scheduler's `binding` and the kubelet's `status` updates are at `Metadata`.

5. **Pod Security's audit mode.** Label `store` with `pod-security.kubernetes.io/audit=restricted`, then create a Pod `web2` from `nginx:1.29`. Where does the violation go?
   Check: the event of `web2`'s creation has the annotation `pod-security.kubernetes.io/audit-violations`, `would violate PodSecurity "restricted:latest": ...`.

6. **Investigate.** Act as `ci`: list the Secrets of `store`, delete `api-key`, then list the Secrets of `kube-system`. Then, from the log only: who deleted `api-key`, when, with which client? What did `ci` do, and what was refused?
   Check: the `delete` has the user `kubernetes-admin`, the impersonated user `system:serviceaccount:store:ci`, the code `200` and a `kubectl` user agent. As `ci`: `list` of the Secrets of `store` (`200`), `delete` of `api-key` (`200`), `get` of `api-key` (`404`), `list` of the Secrets of `kube-system` (`403`, `forbid`).

7. **Diagnose.** Explain each result:
   - a. With the catch-all `- level: Metadata` moved before the `store` rule, a new Pod `web3` in `store` is logged at `Metadata`. Why?
   - b. A colleague puts Secrets at `RequestResponse`, "to see more". What does the log hold after a Secret is created?
   - c. After you add the flags, the API server doesn't come back, and `kubectl` says `The connection to the server <ip>:6443 was refused`. The policy file is on the node. How do you find out why, and what's wrong?
   - d. Some requests have two events, `ResponseStarted` then `ResponseComplete`. Which ones? Why is there no `RequestReceived` event, and no event at the level `None`?

## Solutions

<details>
<summary>1. Audit</summary>

```sh
# count the audit flags in the API server's manifest
sudo grep -c -- --audit /etc/kubernetes/manifests/kube-apiserver.yaml
sudo ls -ld /var/log/kubernetes
```

`0`, then `No such file or directory`: auditing is off.
</details>

<details>
<summary>2. Turn auditing on</summary>

```sh
sudo mkdir -p /etc/kubernetes/audit
sudo tee /etc/kubernetes/audit/policy.yaml >/dev/null <<'EOF'
apiVersion: audit.k8s.io/v1
kind: Policy
omitStages:
- RequestReceived            # one event per request, when the response is sent
rules:                       # the first rule that matches decides
- level: None                # reads made by the kubelets: they read all the time
  userGroups: ["system:nodes"]
  verbs: ["get", "list", "watch"]
- level: Metadata            # Secrets and ConfigMaps: who, what, when, never the content
  resources:
  - group: ""
    resources: ["secrets", "configmaps"]
- level: RequestResponse     # changes to Pods and Deployments in store: with the objects
  namespaces: ["store"]
  verbs: ["create", "update", "patch", "delete"]
  resources:
  - group: ""
    resources: ["pods"]
  - group: "apps"
    resources: ["deployments"]
- level: Metadata            # everything else
EOF
```

The order matters: the Secrets rule comes before the catch-all, or the catch-all would match first (task 7a).

```sh
# back up the manifest outside manifests/, then edit it
sudo cp /etc/kubernetes/manifests/kube-apiserver.yaml /root/kube-apiserver.yaml.audit.bak
sudo vi /etc/kubernetes/manifests/kube-apiserver.yaml
```

Five flags, two mounts, two volumes.

```yaml
spec:
  containers:
  - command:
    - kube-apiserver
    ...
    - --enable-admission-plugins=NodeRestriction
    - --audit-policy-file=/etc/kubernetes/audit/policy.yaml          # added
    - --audit-log-path=/var/log/kubernetes/audit/audit.log           # added
    - --audit-log-maxage=7                                           # added
    - --audit-log-maxbackup=2                                        # added
    - --audit-log-maxsize=50                                         # added
    ...
    volumeMounts:
    - mountPath: /etc/kubernetes/audit                               # added: the policy, read only
      name: audit-policy
      readOnly: true
    - mountPath: /var/log/kubernetes/audit                           # added: the log, writable
      name: audit-log
    ...
  volumes:
  - hostPath:                                                        # added
      path: /etc/kubernetes/audit
      type: Directory
    name: audit-policy
  - hostPath:                                                        # added: created if missing
      path: /var/log/kubernetes/audit
      type: DirectoryOrCreate
    name: audit-log
```

```sh
# compare with the backup
sudo diff /root/kube-apiserver.yaml.audit.bak /etc/kubernetes/manifests/kube-apiserver.yaml
```

Only additions, as `>` lines: the five flags, the two mounts, the two volumes.

```sh
# the kubelet restarts the API server: wait until it's ready
sudo crictl ps --name kube-apiserver
k get --raw /readyz
```

`ok` after 39 s on the lab.

```sh
# a variable for the log, used in the next tasks
LOG=/var/log/kubernetes/audit/audit.log
sudo ls -l /var/log/kubernetes/audit
# the last event, a few of its fields
sudo tail -1 $LOG | jq -c '{kind, apiVersion, level, stage}'
```

`audit.log`, owned by root, `-rw-------`: only root reads it. The event: `{"kind":"Event","apiVersion":"audit.k8s.io/v1","level":"Metadata","stage":"ResponseComplete"}`.
</details>

<details>
<summary>3. Secrets: audit tells who and what, never the content</summary>

```sh
k -n store get secret api-key -o yaml
k -n store create secret generic db-pass --from-literal=password=demo-DbPass3
```

```sh
# the events about the Secrets of store: level, verb, name, user
sudo jq -c 'select(.objectRef.resource=="secrets" and .objectRef.namespace=="store") | [.level, .verb, .objectRef.name, .user.username]' $LOG
```

`["Metadata","get","api-key","kubernetes-admin"]` and `["Metadata","create","db-pass","kubernetes-admin"]`.

```sh
# the two values, in plain text and in base64: count the lines that contain one
sudo grep -c -e demo-ApiKey7 -e demo-DbPass3 -e "$(printf demo-ApiKey7 | base64)" -e "$(printf demo-DbPass3 | base64)" $LOG
```

`0`: the log says who read or wrote which Secret, never its content.
</details>

<details>
<summary>4. Changes in store, in full</summary>

```sh
k -n store create deployment storefront --image nginx:1.29
k -n store run web --image nginx:1.29
k -n store rollout status deploy/storefront
k -n store delete pod web
```

```sh
# the changes to Pods and Deployments in store: level, verb, resource, subresource, name, user, object sent?, object returned?
sudo jq -c 'select(.objectRef.namespace=="store" and (.objectRef.resource=="pods" or .objectRef.resource=="deployments") and (.verb|IN("get","list","watch")|not)) | [.level, .verb, .objectRef.resource, .objectRef.subresource, .objectRef.name, .user.username, (.requestObject != null), (.responseObject != null)]' $LOG
```

On the lab, with the repeated rows merged (the kubelet patches `status` several times):

| Level | Verb | Resource | Name | User |
|---|---|---|---|---|
| `RequestResponse` | `create` | `deployments` | `storefront` | `kubernetes-admin` |
| `RequestResponse` | `create` | `pods` | `web` | `kubernetes-admin` |
| `Metadata` | `update` | `deployments/status` | `storefront` | `system:serviceaccount:kube-system:deployment-controller` |
| `RequestResponse` | `create` | `pods` | `null` | `system:serviceaccount:kube-system:replicaset-controller` |
| `Metadata` | `create` | `pods/binding` | `web`, `storefront-...` | `system:kube-scheduler` |
| `Metadata` | `patch` | `pods/status` | `web`, `storefront-...` | `system:node:cks-worker` |
| `RequestResponse` | `delete` | `pods` | `web` | `kubernetes-admin` |
| `RequestResponse` | `delete` | `pods` | `web` | `system:node:cks-worker` |

- **Only the `RequestResponse` events carry the objects** (`true,true`), the others `false,false`.
- **`pods` doesn't match the subresources:** the scheduler's `pods/binding` and the kubelet's `pods/status` fall to the last rule, `Metadata`. To include them, list them, like `pods/status`, or add `pods/*`, which matches every subresource of pods *([docs](https://kubernetes.io/docs/reference/config-api/apiserver-audit.v1/#audit-k8s-io-v1-GroupResources))*. Keep `pods` in the list for the Pods themselves.
- **The Deployment's Pod** is created by the ReplicaSet controller, with no name in the event: the Pod is created with `generateName`, and the API server picks the name.
- **Two deletes of `web`:** yours starts the graceful deletion, and the kubelet deletes the object once the container has stopped.

```sh
# what was sent to create web: its image
sudo jq -c 'select(.objectRef.resource=="pods" and .objectRef.name=="web" and .verb=="create" and .objectRef.subresource==null) | .requestObject.spec.containers[0].image' $LOG
```

`"nginx:1.29"`.
</details>

<details>
<summary>5. Pod Security's audit mode</summary>

```sh
k label ns store pod-security.kubernetes.io/audit=restricted
k -n store run web2 --image nginx:1.29
```

```sh
# the annotations of web2's creation
sudo jq -c 'select(.objectRef.resource=="pods" and .objectRef.name=="web2" and .verb=="create" and .objectRef.subresource==null) | .annotations' $LOG
```

Four annotations:

- `authorization.k8s.io/decision`: `allow`, and `authorization.k8s.io/reason`: the binding that allowed it;
- `pod-security.kubernetes.io/audit-violations`: `would violate PodSecurity "restricted:latest": allowPrivilegeEscalation != false (...), unrestricted capabilities (...), runAsNonRoot != true (...), seccompProfile (...)`;
- `pod-security.kubernetes.io/enforce-policy`: the level `enforce` applied, `baseline:v1.37` on the lab, from its cluster-wide default (Pod Security practice, task 6).

Pod Security's `audit` mode writes nowhere else: without an audit log, it's lost.
</details>

<details>
<summary>6. Investigate</summary>

```sh
# act as ci
AS="--as system:serviceaccount:store:ci"
k -n store get secrets $AS -o name
k -n store delete secret api-key $AS
k -n kube-system get secrets $AS
```

`api-key` and `db-pass`, then `secret "api-key" deleted`, then refused: `cannot list resource "secrets" in API group "" in the namespace "kube-system"`.

```sh
# who deleted api-key, when, with which client
sudo jq -c 'select(.verb=="delete" and .objectRef.resource=="secrets" and .objectRef.name=="api-key") | {time: .requestReceivedTimestamp, user: .user.username, as: .impersonatedUser.username, agent: .userAgent, code: .responseStatus.code}' $LOG
```

`user` `kubernetes-admin`, `as` `system:serviceaccount:store:ci`, `agent` `kubectl/v1.37.3 (linux/arm64) ...`, `code` `200`, and the time of the request.

With impersonation, `.user` is who sent the request, and `.impersonatedUser` who it acted as. A request sent with ci's own token has `.user` `system:serviceaccount:store:ci` and no `.impersonatedUser`: look at both.

```sh
# everything done as ci: verb, resource, namespace, name, code, decision
sudo jq -c --arg u system:serviceaccount:store:ci 'select(.user.username==$u or .impersonatedUser.username==$u) | [.verb, .objectRef.resource, .objectRef.namespace, .objectRef.name, .responseStatus.code, .annotations["authorization.k8s.io/decision"]]' $LOG
```

| Verb | Resource | Namespace | Name | Code | Decision |
|---|---|---|---|---|---|
| `list` | `secrets` | `store` | | `200` | `allow` |
| `delete` | `secrets` | `store` | `api-key` | `200` | `allow` |
| `get` | `secrets` | `store` | `api-key` | `404` | `allow` |
| `list` | `secrets` | `kube-system` | | `403` | `forbid` |

The `get` with `404` is `kubectl delete` waiting until the Secret is gone. Refused requests: `select(.responseStatus.code==403)`.
</details>

<details>
<summary>7. Diagnose</summary>

To see a and b, put this policy in place of the one of task 2: Secrets at `RequestResponse` first, then the catch-all, then the `store` rule.

```sh
sudo cp /etc/kubernetes/audit/policy.yaml /root/audit-policy.yaml.good
sudo tee /etc/kubernetes/audit/policy.yaml >/dev/null <<'EOF'
apiVersion: audit.k8s.io/v1
kind: Policy
omitStages:
- RequestReceived
rules:
- level: RequestResponse
  resources:
  - group: ""
    resources: ["secrets"]
- level: Metadata
- level: RequestResponse
  namespaces: ["store"]
  verbs: ["create", "update", "patch", "delete"]
  resources:
  - group: ""
    resources: ["pods"]
EOF
# the API server reads the policy when it starts: restart it
sudo crictl stop $(sudo crictl ps --name kube-apiserver -q)
k get --raw /readyz
```

```sh
k -n store create secret generic leak-test --from-literal=key=demo-Leak5
k -n store run web3 --image nginx:1.29
sudo jq -c 'select(.objectRef.namespace=="store" and .verb=="create" and (.objectRef.name=="leak-test" or .objectRef.name=="web3")) | [.level, .objectRef.resource, .objectRef.name]' $LOG
```

`["RequestResponse","secrets","leak-test"]`, then `["Metadata","pods","web3"]`.

a. The catch-all `- level: Metadata` has no condition: it matches every request. Placed before the `store` rule, it matches first, and the `store` rule never applies. Put the specific rules first and the catch-all last.

b. The Secret's value is in the log:

```sh
sudo grep -c "$(printf demo-Leak5 | base64)" $LOG
sudo jq -c 'select(.objectRef.name=="leak-test" and .verb=="create") | .requestObject.data' $LOG
```

`1` line, and the data as it was sent: `{"key":"ZGVtby1MZWFrNQ=="}`, which `base64 -d` turns into `demo-Leak5`. The log becomes a copy of every Secret written, in a file outside etcd, out of reach of encryption at rest. Keep Secrets at `Metadata`.

Put the policy of task 2 back:

```sh
sudo cp /root/audit-policy.yaml.good /etc/kubernetes/audit/policy.yaml
sudo crictl stop $(sudo crictl ps --name kube-apiserver -q)
k get --raw /readyz
sudo rm /root/audit-policy.yaml.good
```

c. The API server runs in a container: it only sees the node's files that are mounted. To see it, remove the `audit-policy` mount and its volume from the manifest, and keep the flags. With the API server down, `kubectl` can't help: ask the container runtime.

```sh
# the API server's containers, newest first: Exited, ATTEMPT going up
sudo crictl ps -a --name kube-apiserver
# the end of the newest one's log
sudo crictl logs $(sudo crictl ps -a --name kube-apiserver --state exited -q | head -1)
```

The containers exit one after the other (`Exited`, `ATTEMPT` `0`, `1`, ...), and the log ends with:
`E1214 08:59:20.165503 1 run.go:72] "command failed" err="loading audit policy file: failed to read file path \"/etc/kubernetes/audit/policy.yaml\": open /etc/kubernetes/audit/policy.yaml: no such file or directory"`

The file is on the node, not in the container. Put the mount and the volume back: the API server is ready again after 18 s on the lab.

d. Count the stages and the levels in the log:

```sh
sudo jq -r '.stage' $LOG | sort | uniq -c
sudo jq -r '.level' $LOG | sort | uniq -c
sudo jq -c 'select(.stage=="ResponseStarted") | [.verb, .objectRef.resource]' $LOG | head -2
```

Stages: only `ResponseComplete` and `ResponseStarted`. Levels: only `Metadata` and `RequestResponse`. The `ResponseStarted` events are `watch` requests, like `["watch","namespaces"]`.

- A `watch` lasts: its response starts when it opens (`ResponseStarted`) and completes when it closes (`ResponseComplete`).
- No `RequestReceived`: `omitStages` drops it. Without it, every request has one more event.
- No `None`: `None` means no event.
</details>

## Gotchas

- **No auditing by default.** It needs a policy and a log file: `--audit-policy-file` and `--audit-log-path` (task 1).
- **The first rule that matches decides.** Specific rules first, the catch-all last (task 7a).
- **`verbs` goes next to `resources`, not inside it.** `verbs`, `namespaces` and `users` are keys of the rule *([docs](https://kubernetes.io/docs/reference/config-api/apiserver-audit.v1/#audit-k8s-io-v1-PolicyRule))*. An entry of `resources` only has `group`, `resources` and `resourceNames` *([docs](https://kubernetes.io/docs/reference/config-api/apiserver-audit.v1/#audit-k8s-io-v1-GroupResources))*. See the `store` rule of task 2. On the lab on 2026-12-15, the API server accepted a `verbs` inside an entry and ignored it: the rule matched every verb.
- **The kubelets' reads: match who reads, not what is read.** The kubelets are users of the group `system:nodes`: `userGroups: ["system:nodes"]`, with `verbs` next to it (task 2). `resources: ["nodes"]` matches the Node objects instead, read or changed by anyone. On the lab on 2026-12-15, with `level: None`, `resources: ["nodes"]` and `verbs` inside the entry:
  - the kubelets' reads stayed in the log: 516 of the 15,780 events;
  - a `patch` of the Node `cks-worker` by `kubernetes-admin` (`k label node --dry-run=server`) left no event, when the same on a namespace was logged at `Metadata`. Changes to Nodes left no trace.
- **`pods` doesn't match `pods/status` or `pods/binding`.** List the subresources, or add `pods/*` next to `pods` *([docs](https://kubernetes.io/docs/reference/config-api/apiserver-audit.v1/#audit-k8s-io-v1-GroupResources))* (task 4).
- **Secrets at `Request` or `RequestResponse` put their values in the log**, in base64 (task 7b). Keep them at `Metadata`.
- **Two mounts:** the policy, read only, and the log directory, writable. Without the policy's mount, the API server doesn't start, and the reason is only in `crictl logs` (task 7c).
- **The API server reads the policy when it starts:** after changing it, restart with `sudo crictl stop $(sudo crictl ps --name kube-apiserver -q)` (task 7).
- **The log is root's:** `-rw-------`, read it with `sudo`.
- **Set the rotation:** by default, 100 old files of 100 MB, kept 366 days (`--audit-log-maxbackup`, `--audit-log-maxsize`, `--audit-log-maxage`).
- **Impersonation:** `.user` sent the request, `.impersonatedUser` is who it acted as. Search both (task 6).
- **`kubectl delete` adds a `get` → `404`** while it waits for the object to be gone (task 6).
- **Objects created with `generateName`** have no name in their creation event (task 4).
- **Pod Security's `audit` mode writes to the audit log**, as annotations: no audit log, no trace (task 5).
- **`jq` on the log:** one JSON object per line. Useful fields: `.verb`, `.user.username`, `.impersonatedUser.username`, `.objectRef.resource`, `.objectRef.namespace`, `.objectRef.name`, `.objectRef.subresource`, `.responseStatus.code`, `.annotations`, `.requestReceivedTimestamp`, `.userAgent`, `.sourceIPs`.

## Cleanup

```sh
# the manifest from before, then the policy, the log and the backup
sudo cp /root/kube-apiserver.yaml.audit.bak /etc/kubernetes/manifests/kube-apiserver.yaml
k get --raw /readyz
sudo rm -r /etc/kubernetes/audit /var/log/kubernetes /root/kube-apiserver.yaml.audit.bak
k delete ns store
```

Wait for `ok` before removing the directories (42 s on the lab): while the flags are there, the API server needs them to start.

## References

- [Kubernetes: Auditing](https://kubernetes.io/docs/tasks/debug/debug-cluster/audit/)
- [Kubernetes: Audit policy configuration (v1)](https://kubernetes.io/docs/reference/config-api/apiserver-audit.v1/)
- [Kubernetes: kube-apiserver flags](https://kubernetes.io/docs/reference/command-line-tools-reference/kube-apiserver/)
- [Kubernetes: Pod Security Admission, modes](https://kubernetes.io/docs/concepts/security/pod-security-admission/)
