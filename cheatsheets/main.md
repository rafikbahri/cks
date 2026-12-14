# Useful tips

## All flags of a control plane component

Each binary prints its flags with `--help`; `kubectl exec` runs it directly, no shell needed in the image. Pod names end with the node name.

```sh
kubectl -n kube-system exec kube-apiserver-cks-cp -- kube-apiserver --help
kubectl -n kube-system exec kube-controller-manager-cks-cp -- kube-controller-manager --help
kubectl -n kube-system exec kube-scheduler-cks-cp -- kube-scheduler --help
kubectl -n kube-system exec etcd-cks-cp -- etcd --help
kubectl -n kube-system exec ds/kube-proxy -- kube-proxy --help
kubelet --help                                  # on the node
```

Search with grep:

```sh
kubectl -n kube-system exec kube-apiserver-cks-cp -- kube-apiserver --help | grep -A2 -- --kubelet-certificate-authority
```

API server down? `kubectl exec` goes through it, so use the node (root). For a component still running:

```sh
crictl exec $(crictl ps --name kube-scheduler -q) kube-scheduler --help
```

For the API server itself (its container keeps exiting), run its image in a throwaway container:

```sh
crictl images | grep apiserver                  # exact image, also the image: line in the manifest
ctr -n k8s.io run --rm registry.k8s.io/kube-apiserver:v1.37.3 tmp kube-apiserver --help
```

Same flags in the docs: `https://kubernetes.io/docs/reference/command-line-tools-reference/<component>/`

## Restart the API server

The kubelet restarts it by itself when its manifest changes, not when a file the manifest points to changes (encryption, admission or authentication config). Then stop its container: the kubelet starts a new one, from the same manifest.

```sh
sudo crictl stop $(sudo crictl ps --name kube-apiserver -q)
sudo crictl ps -a --name kube-apiserver     # new container, ATTEMPT one higher, the old one Exited
k get --raw /readyz                          # repeat until ok
```

## Taints and tolerations

```sh
k taint nodes cks-worker key=value:NoSchedule   # add (effects: NoSchedule, PreferNoSchedule, NoExecute)
k taint nodes cks-worker key=value:NoSchedule-  # remove: same taint + trailing -
k get nodes -o custom-columns=NAME:.metadata.name,TAINTS:.spec.taints
k describe node cks-worker | grep -A1 -i taints
```

The control plane is tainted `node-role.kubernetes.io/control-plane:NoSchedule`. No generator for tolerations: generate the Pod, then add them under `spec`:

```sh
k run web --image nginx --dry-run=client -o yaml > pod.yaml
k explain pod.spec.tolerations
```

```yaml
  tolerations:
  - key: key
    operator: Equal                             # or Exists (no value)
    value: value
    effect: NoSchedule
```

## The UID an image runs as

`runAsNonRoot: true` needs a numeric user. The kubelet refuses a name with `image has non-numeric user (curl_user), cannot verify user is non-root`. Run the image once as its own user, to read the UID: no `securityContext`, in a namespace that doesn't enforce `restricted` (it would refuse the Pod).

```sh
# prints the image's user, then deletes the Pod
k -n default run uidcheck --image curlimages/curl:8.22.0 --restart=Never --rm -i --command -- id
```

```
uid=100(curl_user) gid=101(curl_group) groups=101(curl_group)
```

Then set `runAsUser: 100` in the Pod's `securityContext`.

- `--command -- id` replaces the image's command: the image needs `id` (distroless images don't have it).
- The container can exit before kubectl attaches to it. kubectl then prints `couldn't attach to pod/uidcheck, falling back to streaming logs`, and the line twice: harmless.

## Pod Security: `enforce=privileged`

The label `pod-security.kubernetes.io/enforce=privileged` turns Pod Security off for a namespace: the `privileged` level has no rules, so every Pod is accepted. With no label and no cluster-wide default, a namespace already behaves this way.

Used for:

- **Opting out of a stricter cluster-wide default**, set in the API server's admission configuration.
- **Making the choice explicit**: "privileged on purpose", not "forgot to label".
- **Allowing everything while still seeing violations**, with `warn` and `audit` labels at a stricter level.

In such a namespace, whoever can create a Pod can become root on the node. Keep it for infrastructure workloads, and restrict with RBAC who can create Pods there and who can change the namespace's labels.

## Rewrite objects through a pipe: `k replace -f -`

`-f -` reads the manifest from stdin. `replace` sends the whole object, and only works on one that exists: the opposite of `create`.

```sh
# change an existing Secret with a generator: create alone fails with AlreadyExists
# give every key: replace drops the ones left out
k -n bank create secret generic db-creds --from-literal=username=app --from-literal=password=demo-Rotated1 --dry-run=client -o yaml | k replace -f -
```

```sh
# write every Secret again, unchanged: stored with the first provider of the encryption config
k get secrets -A -o json | k replace -f -
```

After changing the encryption config, the second one encrypts the Secrets that exist, or decrypts them with `identity` first. Then check in etcd: [Secrets practice](../practice/microservice-vulnerabilities/secrets.md), task 5 and the cleanup.

It works on any resource: the API server stores each object again, with its current settings. Worth it for the resources in the encryption config's `resources:` list, like `k get configmaps -A -o json | k replace -f -` if `configmaps` is in it.

- **Deployments:** no rollout. The `generation` goes up, but the ReplicaSet and its Pods stay the same.
- **Pods:** same UID, no restart.
- **Admission runs again:** Pod Security can warn about objects that were already there.

To change a Pod, `--force`: most of a Pod's spec can't change, so kubectl deletes the Pod, then creates it from the file.

```sh
k get pod web -o yaml > pod.yaml
vi pod.yaml
k replace --force -f pod.yaml
```

Without `--force`, a change to the command is refused with `pod updates may not change fields other than spec.containers[*].image, ...`: the message lists what can change in place. With it, the Pod gets a new UID.

## Find files by name

`-iname` ignores case, `-type d` directories, `-type f` files.

For Kubernetes config (manifests, certs, kubeconfigs), use
```sh
find /etc -iname "*kube*" -type d
```

For kubelet related files, use
```sh
find /var -iname "*kubelet*" -type d
```

For an audit policy or encryption config, use
```sh
find / -iname "*audit*.yaml"
find / -iname "*encryption*"
```

For files changed in the last 30 minutes, use
```sh
find /etc -mmin -30
```

## Annotations

```sh
# add an annotation
k -n secure-app annotate ingress web traefik.ingress.kubernetes.io/router.entrypoints=websecure
```

```sh
# change an existing one (fails without --overwrite)
k -n secure-app annotate ingress web traefik.ingress.kubernetes.io/router.entrypoints=web,websecure --overwrite
```

```sh
# remove one: key + trailing -
k -n secure-app annotate ingress web traefik.ingress.kubernetes.io/router.entrypoints-
```

```sh
# list the annotations
k -n secure-app get ingress web -o jsonpath='{.metadata.annotations}'
```

An unknown or misspelled annotation is accepted and silently ignored: check the controller's docs.

## Traefik Ingress annotations

```sh
# which controller runs (CONTROLLER column: traefik.io/ingress-controller)
k get ingressclass
```

On the Ingress:

| Annotation | Value | Effect |
|---|---|---|
| `traefik.ingress.kubernetes.io/router.entrypoints` | `websecure` | serve on HTTPS only (HTTP gets a 404) |
| `traefik.ingress.kubernetes.io/router.tls` | `"true"` | TLS on the router without a `tls:` block |
| `traefik.ingress.kubernetes.io/router.tls.options` | `<ns>-<name>@kubernetescrd` | apply a `TLSOption`, e.g. TLS 1.3 only |
| `traefik.ingress.kubernetes.io/router.middlewares` | `<ns>-<name>@kubernetescrd` | apply `Middleware`s (comma-separated), e.g. a redirect |

On the backend **Service** (not the Ingress):

| Annotation | Value | Effect |
|---|---|---|
| `traefik.ingress.kubernetes.io/service.serversscheme` | `https` | talk HTTPS to the backend Pods |

All of them: [Traefik: Kubernetes Ingress annotations](https://doc.traefik.io/traefik/reference/routing-configuration/kubernetes/ingress/)
