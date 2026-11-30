# TLS between the API server and the kubelets

Fixes kube-bench `1.2.5`: *Ensure that the --kubelet-certificate-authority argument is set as appropriate*.

```sh
kube-bench run --targets master --benchmark cis-1.12 --check 1.2.5
```

Don't add the flag alone. kubeadm kubelets serve a **self-signed** certificate, so once the API server checks it against the cluster CA, `kubectl logs`, `exec` and `port-forward` fail with x509 errors. Give each kubelet a CA-signed serving certificate first, then set the flag.

Doc: [Certificate Management with kubeadm: Enabling signed kubelet serving certificates](https://kubernetes.io/docs/tasks/administer-cluster/kubeadm/kubeadm-certs/#kubelet-serving-certs)

Commands run as root.

## 1. Request a CA-signed serving certificate (every node)

```sh
echo 'serverTLSBootstrap: true' >> /var/lib/kubelet/config.yaml
systemctl restart kubelet
```

For nodes joined later, add `serverTLSBootstrap: true` under `kubelet:` in the cluster-wide config too:

```sh
kubectl -n kube-system edit cm kubelet-config
```

## 2. Approve the CSRs

The controller manager doesn't auto-approve kubelet serving certificates:

```sh
kubectl get csr                                   # one Pending kubernetes.io/kubelet-serving CSR per node
kubectl certificate approve <csr-name>
```

On each node, check the kubelet got it:

```sh
ls -l /var/lib/kubelet/pki/kubelet-server-current.pem
```

## 3. Set the flag on the API server (control plane)

```sh
cp /etc/kubernetes/manifests/kube-apiserver.yaml /root/kube-apiserver.yaml.bak   # backup outside manifests/
vi /etc/kubernetes/manifests/kube-apiserver.yaml
```

```yaml
    - --kubelet-certificate-authority=/etc/kubernetes/pki/ca.crt
```

## 4. Verify

```sh
kubectl -n kube-system logs kube-apiserver-cks-cp --tail 3        # logs go through the kubelet
kube-bench run --targets master --benchmark cis-1.12 --check 1.2.5
```

`x509: certificate signed by unknown authority` on `kubectl logs` means a kubelet still serves its self-signed certificate: look for a pending request and approve it.

```sh
kubectl get csr
```
