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

The control plane is tainted `node-role.kubernetes.io/control-plane:NoSchedule`. No generator for tolerations: `k run ... --dry-run=client -o yaml`, then add under `spec` (`k explain pod.spec.tolerations`):

```yaml
  tolerations:
  - key: key
    operator: Equal                             # or Exists (no value)
    value: value
    effect: NoSchedule
```

## Find files by name

```sh
# everything with "kube" in its name, case-insensitive, root filesystem only, no permission errors
find / -xdev -iname '*kube*' 2>/dev/null
# directories only
find / -xdev -iname '*kube*' -type d 2>/dev/null
# files only
find / -xdev -iname '*kube*' -type f 2>/dev/null
# config directories only (/etc/kubernetes, /var/lib/kubelet, ...)
find /etc /var/lib -iname '*kube*' -type d 2>/dev/null
# config files only
find /etc -iname '*kube*' -type f 2>/dev/null
# name contains "audit" and ends in .yaml
find / -xdev -iname '*audit*' -name '*.yaml' 2>/dev/null
# YAML files changed in the last 30 minutes (what did I just edit?)
find /etc /tmp -name '*.yaml' -mmin -30 2>/dev/null
```
