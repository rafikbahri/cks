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

Add:
```sh
k -n secure-app annotate ingress web traefik.ingress.kubernetes.io/router.entrypoints=websecure
```

Change an existing one (fails without `--overwrite`):
```sh
k -n secure-app annotate ingress web traefik.ingress.kubernetes.io/router.entrypoints=web,websecure --overwrite
```

Remove: key + trailing `-`
```sh
k -n secure-app annotate ingress web traefik.ingress.kubernetes.io/router.entrypoints-
```

List:
```sh
k -n secure-app get ingress web -o jsonpath='{.metadata.annotations}'
```

An unknown or misspelled annotation is accepted and silently ignored: check the controller's docs.

## Traefik Ingress annotations

Find the controller first:
```sh
k get ingressclass                              # CONTROLLER column: traefik.io/ingress-controller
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
