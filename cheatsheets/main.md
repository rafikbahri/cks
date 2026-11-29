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

API server down? On the node, for a running container:

```sh
crictl exec $(crictl ps --name kube-scheduler -q) kube-scheduler --help
```

Same flags in the docs: `https://kubernetes.io/docs/reference/command-line-tools-reference/<component>/`
