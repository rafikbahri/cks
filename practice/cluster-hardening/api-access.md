# Practice: Restrict access to the Kubernetes API

CKS domain **Cluster Hardening**: restrict access to the Kubernetes API. Find what clients without credentials may do and cut it down, give a person a certificate the API server trusts, and keep each kubelet on its own node.

Written on 2026-12-08 for Kubernetes v1.37, from the Kubernetes docs linked below and the lab's kubeadm defaults. Run on the lab on 2026-12-08: the audit of task 1, the end state of task 2, tasks 4, 6a, 6b and 6e. **Not run yet: the setup's debug binding, tasks 3 and 5, and 6d.**

Needs `--authorization-mode=Node,RBAC` on the API server, kubeadm's default. If you broke it in the CIS benchmark practice, finish its task 2 first.

## The three gates

Every request to the API server passes three gates, in this order:

| Gate | Question | Refused with | Set by |
|---|---|---|---|
| Authentication | who is calling? | `401` (Unauthorized) | client certificates, tokens, `--anonymous-auth`, `--authentication-config` |
| Authorization | may they do this? | `403` (Forbidden) | `--authorization-mode=Node,RBAC`, Roles and bindings |
| Admission | is this change acceptable? | `403` (Forbidden) | `--enable-admission-plugins`, e.g. `NodeRestriction` |

A request **without** credentials is not refused at the first gate. Anonymous access is on by default: the request becomes the user `system:anonymous`, in the group `system:unauthenticated`, and RBAC decides. A request with **bad** credentials gets `401`.

| Request | Answer |
|---|---|
| no credentials, RBAC allows `system:anonymous` | `200` (OK) |
| no credentials, RBAC doesn't | `403` (Forbidden) |
| invalid token or certificate | `401` (Unauthorized) |

**Everything runs on the control plane** as the `lima` user, except task 5 (worker).

```sh
# open a shell on the control plane
limactl shell cks-cp
```

## Setup

```sh
# a namespace with a Deployment
k create ns dev
k -n dev create deployment web --image nginxinc/nginx-unprivileged:1.29
```

```sh
# someone's debugging leftover: read access for every client without credentials
k create clusterrolebinding debug-anonymous --clusterrole view --group system:unauthenticated
```

Shorthands used in the tasks:

```sh
# the API server, and the CA that signed its certificate
S=https://127.0.0.1:6443
CA=/etc/kubernetes/pki/ca.crt
```

```sh
# the HTTP code of four requests without credentials: health, version, kubeadm's cluster-info, the Pods of dev
anon() { for p in livez version api/v1/namespaces/kube-public/configmaps/cluster-info api/v1/namespaces/dev/pods; do curl -s -o /dev/null -w "%{http_code} /$p\n" --cacert $CA $S/$p; done; }
```

`--cacert` checks the API server's certificate. No client certificate, no token: the API server sees an anonymous request.

## Tasks

Do them in order; each has a check. Solutions are at the end.

1. **Audit.** What may a client without credentials do? Find every binding that grants it something, and what each one is for.
   Check: `anon` prints `200` four times, the Pods of `dev` included.

2. **Remove the leftover.** Clients without credentials keep the health checks, the version and kubeadm's `cluster-info`, nothing else.
   Check: `anon` prints `200`, `200`, `200`, then `403` (Forbidden) for the Pods.

3. **Anonymous only for health checks.** Allow anonymous requests on `/livez`, `/readyz` and `/healthz` only, with an `AuthenticationConfiguration` file passed to the API server with `--authentication-config`. Back up the manifest first.
   Check: `anon` prints `200` for `/livez`, then `401` (Unauthorized) three times. The API server stays `Running`: its own probes call `/livez` and `/readyz` without credentials.

4. **A user with a client certificate.** Jane joins the `developers` group. Give her a certificate signed by the cluster CA, valid 1 day, through the CertificateSigningRequest API, and a kubeconfig context `jane`. Members of `developers` may change everything in `dev` (ClusterRole `edit`), nothing elsewhere.
   Check:
   ```sh
   # Username jane, Groups [developers system:authenticated]
   k --context jane auth whoami
   ```
   ```sh
   # yes, then no
   k --context jane auth can-i create deployments -n dev
   k --context jane auth can-i list pods -n default
   ```
   Then with real requests: `k --context jane -n dev get deployments` lists `web`, `k --context jane get pods -n default` gets `Forbidden` (403).

5. **NodeRestriction.** Check that the admission plugin `NodeRestriction` is enabled. Then, on the worker, with the kubelet's own credentials (`/etc/kubernetes/kubelet.conf`), try to label three things: its own node with `example.com/team=a`, the node `cks-cp` with the same label, and its own node with `node-restriction.kubernetes.io/pci=true`.
   Check: the first works, the other two get `Forbidden` (403).

6. **Diagnose.** Explain each result:
   - a. The RoleBinding of task 4 names the group `developer`. `k --context jane auth whoami` works, every other request of Jane's gets `Forbidden`. Why `403` and not `401`?
   - b. A CertificateSigningRequest for `/CN=ops/O=system:masters` with the signer `kubernetes.io/kube-apiserver-client` is refused as soon as you create it. Why?
   - c. Jane leaves. You delete the CSR `jane` and her kubeconfig context. Can she still use the cluster?
   - d. Someone disables anonymous access with `--anonymous-auth=false` on the API server. A few minutes later, the API server restarts again and again. Why, and what should they have done?
   - e. `k auth can-i get /version --as system:anonymous` doesn't answer `yes` or `no`: it fails with `Forbidden`. Why, and how do you test anonymous access instead?

## Solutions

<details>
<summary>1. Audit</summary>

```sh
# every binding whose subject is the anonymous user or the unauthenticated group
k get clusterrolebindings,rolebindings -A -o wide | grep -E 'system:(anonymous|unauthenticated)'
```

Three bindings:

| Binding | Subject | Grants |
|---|---|---|
| ClusterRoleBinding `system:public-info-viewer` | groups `system:authenticated`, `system:unauthenticated` | built in: `/livez`, `/readyz`, `/healthz`, `/version` |
| RoleBinding `kubeadm:bootstrap-signer-clusterinfo` in `kube-public` | user `system:anonymous` | kubeadm: the ConfigMap `cluster-info` |
| ClusterRoleBinding `debug-anonymous` | group `system:unauthenticated` | `view`: read almost everything, in every namespace |

`kubeadm join` reads `cluster-info` before it has any credentials, to learn the cluster's CA: that's why kubeadm opens it to anonymous clients. The leftover is `debug-anonymous`.

Read one answer in full to see who the API server thinks you are:

```sh
# the reason, with the user name
curl -s --cacert $CA $S/api/v1/namespaces/default/secrets
```

`User "system:anonymous" cannot list resource "secrets"`: `view` doesn't include Secrets.
</details>

<details>
<summary>2. Remove the leftover</summary>

```sh
# RBAC only adds: removing the binding removes the access
k delete clusterrolebinding debug-anonymous
```

`k auth can-i ... --as system:anonymous` can't check this: see task 6e. `anon` is the check.
</details>

<details>
<summary>3. Anonymous only for health checks</summary>

```sh
# the authentication configuration, in its own directory
sudo mkdir -p /etc/kubernetes/authn
sudo tee /etc/kubernetes/authn/config.yaml <<'EOF'
apiVersion: apiserver.config.k8s.io/v1
kind: AuthenticationConfiguration
anonymous:
  enabled: true
  conditions:
  - path: /livez
  - path: /readyz
  - path: /healthz
EOF
```

```sh
# back up the manifest outside manifests/, then edit it
sudo cp /etc/kubernetes/manifests/kube-apiserver.yaml /root/kube-apiserver.yaml.bak
sudo vi /etc/kubernetes/manifests/kube-apiserver.yaml
```

Three additions: the flag, the mount, the volume.

```yaml
spec:
  containers:
  - command:
    - kube-apiserver
    - --authentication-config=/etc/kubernetes/authn/config.yaml     # added
    ...
    volumeMounts:
    - mountPath: /etc/kubernetes/authn                              # added
      name: authn
      readOnly: true
    ...
  volumes:
  - hostPath:                                                       # added
      path: /etc/kubernetes/authn
      type: Directory
    name: authn
```

```sh
# the kubelet restarts the API server: wait until it answers
sudo crictl ps --name kube-apiserver
k get --raw /readyz
```

The API server only reads files it can see inside its container: without the volume, it doesn't start. If it doesn't come back, see the logs: `sudo crictl ps -a --name kube-apiserver`, then `sudo crictl logs <container-id>`.

`anonymous` in the file and `--anonymous-auth` on the command line can't both be set. kubeadm doesn't set the flag.

Requests to other paths without credentials now get `401`, even where RBAC would allow them. `/version` and `cluster-info` included: see the gotcha on `kubeadm join`.
</details>

<details>
<summary>4. A user with a client certificate</summary>

```sh
# a private key, and a certificate request: CN is the user name, O the group
openssl genrsa -out jane.key 3072
openssl req -new -key jane.key -out jane.csr -subj "/CN=jane/O=developers"
```

```sh
# the request, sent to the CertificateSigningRequest API (EOF unquoted: $(...) runs)
k apply -f - <<EOF
apiVersion: certificates.k8s.io/v1
kind: CertificateSigningRequest
metadata:
  name: jane
spec:
  request: $(base64 < jane.csr | tr -d '\n')
  signerName: kubernetes.io/kube-apiserver-client
  expirationSeconds: 86400
  usages:
  - client auth
EOF
```

```sh
# CONDITION Pending, REQUESTEDDURATION 24h: this signer is never approved automatically
k get csr jane
k certificate approve jane
```

```sh
# CONDITION Approved,Issued: save the certificate
k get csr jane -o jsonpath='{.status.certificate}' | base64 -d > jane.crt
openssl x509 -in jane.crt -noout -subject -enddate
```

`subject=O = developers, CN = jane`, and `notAfter` one day from now.

```sh
# a user and a context in your kubeconfig, on the existing cluster "kubernetes"
k config set-credentials jane --client-key jane.key --client-certificate jane.crt --embed-certs=true
k config set-context jane --cluster kubernetes --user jane
```

```sh
# the group's rights in dev only: a RoleBinding to the ClusterRole edit
k -n dev create rolebinding developers-edit --clusterrole edit --group developers
```

The API server has no user objects: Jane exists only as a certificate signed by the cluster CA. Its CN is her user name, each O one of her groups. `--embed-certs=true` copies the key and certificate into the kubeconfig, so it still works if the files move.

Her `whoami` also shows `Extra: authentication.kubernetes.io/credential-id [X509SHA256=...]`: the certificate's fingerprint, the way a token shows its JTI.

Before her certificate exists, test the binding with impersonation: `k auth can-i create deployments -n dev --as jane --as-group developers`.
</details>

<details>
<summary>5. NodeRestriction</summary>

```sh
# on the control plane: kubeadm adds it, it's not in the default list
sudo grep enable-admission-plugins /etc/kubernetes/manifests/kube-apiserver.yaml
```

```sh
# on the worker
limactl shell cks-worker
```

```sh
# the kubelet's kubeconfig: readable by root only
KC='--kubeconfig /etc/kubernetes/kubelet.conf'
sudo kubectl $KC auth whoami
```

`system:node:cks-worker`, group `system:nodes`.

```sh
# allowed: its own node, a label outside kubernetes.io
sudo kubectl $KC label node cks-worker example.com/team=a
```

```sh
# Forbidden: another node, then a reserved prefix on its own node
sudo kubectl $KC label node cks-cp example.com/team=a
sudo kubectl $KC label node cks-worker node-restriction.kubernetes.io/pci=true
```

```sh
# remove the label
sudo kubectl $KC label node cks-worker example.com/team-
```

The Node authorizer lets kubelets write Node objects. `NodeRestriction` narrows that to their own Node, and blocks the labels under `node-restriction.kubernetes.io/` and `node-role.kubernetes.io/`: administrators use them to place sensitive workloads, so a compromised node must not be able to give them to itself. It isn't in the API server's default list of admission plugins: removing it from `--enable-admission-plugins` turns it off.
</details>

<details>
<summary>6. Diagnose</summary>

a. Groups come from the certificate's O fields: Jane is in `developers`, the binding names `developer`. Authentication succeeds (the certificate is valid, so no `401`), then RBAC finds no rule for her: `403`. `whoami` works because every authenticated user may ask who they are.

b. The admission plugin `CertificateSubjectRestriction`, on by default, refuses any CSR for the signer `kubernetes.io/kube-apiserver-client` with the group `system:masters`: `Forbidden` (403), `use of kubernetes.io/kube-apiserver-client signer with system:masters group is not allowed`. The third gate, admission, refused it. That group is bound to `cluster-admin` by the default bindings: a certificate in it is a cluster admin.

c. Yes, until her certificate expires: Kubernetes doesn't support certificate revocation. Deleting the CSR deletes the request, not the certificate, and she has her own copy of the key and certificate. Her rights come from the binding to the group `developers`, which other people still need. What limits the damage: a short `expirationSeconds` (here 1 day), and bindings to the user name when one person must be cut off at once.

d. The API server's liveness, readiness and startup probes call `/livez` and `/readyz` without credentials. With anonymous access off, they get `401`: the probes fail, and the kubelet restarts the container. Task 3 is the way to do it: anonymous on for the health paths only.

e. `can-i` asks the API server with a SelfSubjectAccessReview, sent as the impersonated user. `system:anonymous` isn't allowed to create one, so the question itself is `Forbidden`. Test anonymous access with a real request without credentials: `curl` with `--cacert` only, like `anon`.
</details>

## Gotchas

- **No credentials doesn't mean `401`.** With anonymous access on, the request is `system:anonymous` and RBAC answers `200` or `403`. `401` comes from bad credentials, or from anonymous access being off for that path.
- **Test anonymous access with `curl`**, not `can-i --as system:anonymous` (task 6e).
- **`--anonymous-auth=false` breaks the API server's own probes** (task 6d). Use `anonymous.conditions` in the authentication configuration (task 3). The two can't be set together.
- **`kubeadm join` reads `cluster-info` without credentials.** With anonymous access limited to the health paths (task 3), token-based discovery can't read it: undo task 3 before joining a node.
- **A static Pod only sees mounted paths.** A new file for the API server needs a `hostPath` volume and a `volumeMount`.
- **No certificate revocation.** An issued certificate works until it expires (task 6c). Keep `expirationSeconds` short.
- **Groups are in the certificate.** You can't remove a user from a group: only change the group's bindings, or wait for the certificate to expire.
- **`NodeRestriction` is not a default plugin.** kubeadm adds it with `--enable-admission-plugins`: keep it there.

## Cleanup

```sh
# the namespace, Jane's CSR, user and context, and the files
k delete ns dev
k delete csr jane
k config delete-context jane
k config delete-user jane
rm -f jane.key jane.csr jane.crt
```

```sh
# kubeadm's default back (needed for kubeadm join): the manifest from before task 3
sudo cp /root/kube-apiserver.yaml.bak /etc/kubernetes/manifests/kube-apiserver.yaml
```

## References

- [Kubernetes: Controlling Access to the Kubernetes API](https://kubernetes.io/docs/concepts/security/controlling-access/)
- [Kubernetes: Authenticating, anonymous requests](https://kubernetes.io/docs/reference/access-authn-authz/authentication/#anonymous-requests)
- [Kubernetes: Anonymous authenticator configuration](https://kubernetes.io/docs/reference/access-authn-authz/authentication/#anonymous-authenticator-configuration)
- [Kubernetes: Issue a Certificate for a Kubernetes API Client Using a CertificateSigningRequest](https://kubernetes.io/docs/tasks/tls/certificate-issue-client-csr/)
- [Kubernetes: Admission controllers, NodeRestriction](https://kubernetes.io/docs/reference/access-authn-authz/admission-controllers/#noderestriction)
- [Kubernetes: Node Authorization](https://kubernetes.io/docs/reference/access-authn-authz/node/)
- [Kubernetes: kubeadm implementation details, cluster-info](https://kubernetes.io/docs/reference/setup-tools/kubeadm/implementation-details/#create-the-public-cluster-info-configmap)
