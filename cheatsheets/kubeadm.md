# kubeadm cheatsheet

Commands run as root on the node named in each section.

## Join a node

Lost the `kubeadm join` command from `kubeadm init`? Print a fresh one (control plane):

```sh
kubeadm token create --print-join-command
```

Run the printed command on the worker. Add `--node-name <name>` to override the hostname.

### By hand

```sh
kubeadm token list                              # tokens from init expire after 24h
kubeadm token create                            # new token

# CA cert hash
openssl x509 -pubkey -in /etc/kubernetes/pki/ca.crt \
  | openssl rsa -pubin -outform der 2>/dev/null \
  | openssl dgst -sha256 -hex | sed 's/^.* //'

kubeadm join <cp-ip>:6443 --token <token> --discovery-token-ca-cert-hash sha256:<hash>
```

### Extra control-plane node

```sh
kubeadm init phase upload-certs --upload-certs  # prints the certificate key (valid 2h)
# add to the join command: --control-plane --certificate-key <key>
```
