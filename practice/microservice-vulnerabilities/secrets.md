# Practice: Manage Kubernetes Secrets

CKS domain **Minimize Microservice Vulnerabilities**: "Manage kubernetes secrets". See where a Secret's value can be read, give a ServiceAccount one Secret instead of all of them, compare a Secret in an env var and in a file, then encrypt Secrets at rest in etcd, and turn it off again without losing them.

Written on 2026-12-13 for Kubernetes v1.37. Run on the lab on 2026-12-13: every check gives the result shown. Statements marked *(docs)* come from the Kubernetes docs linked below and weren't run.

## Where a Secret can be read

| Where | What you see | Who |
|---|---|---|
| the API | the value in base64 | whoever RBAC allows to `get` or `list` Secrets (also `watch`, and creating a Pod that uses them *(docs)*) |
| etcd | the value in plain text, unless encryption at rest is configured | whoever has etcd's client certificate, or a copy of etcd's data or a backup |
| a container | the value, in an env var or a file | the processes in the container |

- **base64 is an encoding, not encryption:** `base64 -d` gives the value back.
- **Encryption at rest** is set on the API server, with an `EncryptionConfiguration` file passed with `--encryption-provider-config`. The API server encrypts before writing to etcd and decrypts after reading: clients of the API see no difference.

| Provider | Does |
|---|---|
| `identity` | nothing: plain text. What the API server does without a configuration |
| `aescbc`, `aesgcm`, `secretbox` | encrypts with a key written in the configuration file *(docs)* |
| `kms` | encrypts with a key kept outside the node, by a KMS *(docs)* |

The first provider of the list encrypts every write. To read, the API server takes the provider that matches the value's prefix, like `k8s:enc:aescbc:v1:key1:`.

**Everything runs on the control plane** as the `lima` user.

```sh
# open a shell on the control plane
limactl shell cks-cp
```

## Setup

```sh
# bank: two Secrets
k create ns bank
k -n bank create secret generic db-creds --from-literal=username=app --from-literal=password=demo-Passw0rd
k -n bank create secret generic api-token --from-literal=token=demo-Token42
```

```sh
# reporter: a ServiceAccount that was given list on Secrets
k -n bank create sa reporter
k -n bank create role secret-lister --verb list --resource secrets
k -n bank create rolebinding reporter-list --role secret-lister --serviceaccount bank:reporter
```

Check: `k -n bank get secrets` lists `api-token` and `db-creds`.

## Tasks

Do them in order; each has a check. Solutions are at the end.

1. **Audit.** Is encryption at rest configured? Read the password of `db-creds` through the API, then in etcd: the etcd Pod has `etcdctl`, and its certificates are in `/etc/kubernetes/pki/etcd`.
   Check: the API server has no `--encryption-provider-config`. The API gives `ZGVtby1QYXNzdzByZA==`, which decodes to `demo-Passw0rd`, and the value in etcd contains `demo-Passw0rd` in plain text.

2. **One Secret, not all of them.** `reporter` only needs the username in `db-creds`. With its Role, can it read `db-creds`? What can it read? Replace its Role with one that gives exactly what it needs.
   Check: as `reporter`, `get secret db-creds` works, and `get secret api-token` and `list secrets` are refused.

3. **A Secret in a Pod.** Create a Pod `app` (`busybox:1.37` running `sleep 1d`) that gets the password of `db-creds` twice: as the env var `DB_PASSWORD`, and as files in `/etc/db` that only their owner can read. Then change the password to `demo-Rotated1`.
   Check: `/etc/db/password` is `-r--------`, and the file and the env var both give `demo-Passw0rd`. After the change, the file gives `demo-Rotated1` within about a minute, and the env var still gives `demo-Passw0rd`.

4. **Encrypt Secrets at rest.** Make the API server encrypt Secrets with `aescbc` and a new random key named `key1`, and still read the Secrets stored in plain text. Back up the manifest first. Then create a Secret `session-key` with `key=demo-Session9`.
   Check: in etcd, `session-key` starts with `k8s:enc:aescbc:v1:key1:` and doesn't contain `demo-Session9`, and `db-creds` still contains its password in plain text. Through the API, `session-key` still decodes to `demo-Session9`.

5. **Encrypt the Secrets that exist.** Make every Secret of the cluster encrypted in etcd.
   Check: every key under `/registry/secrets` starts with `k8s:enc:aescbc:v1:key1:`, and `db-creds` no longer contains its password in plain text.

6. **Diagnose.** Explain each result:
   - a. After task 5, `reporter` still reads `demo-Rotated1` from `db-creds`. What does encryption at rest protect?
   - b. With `identity` first and `aescbc` second in the providers, a new Secret is written in plain text, and the API server still reads the encrypted ones. Why?
   - c. To turn encryption off, someone leaves only `- identity: {}` in the providers and restarts the API server. It answers, but never becomes ready, and reading any Secret fails. Why? What still works? How do you turn encryption off without breaking anything?

## Solutions

<details>
<summary>1. Audit</summary>

```sh
# the flag in the API server's manifest: 0, not configured
sudo grep -c -- --encryption-provider-config /etc/kubernetes/manifests/kube-apiserver.yaml
```

```
0
```

```sh
# the API gives base64: anyone who can read it decodes it
k -n bank get secret db-creds -o jsonpath='{.data.password}'; echo
k -n bank get secret db-creds -o jsonpath='{.data.password}' | base64 -d; echo
```

```
ZGVtby1QYXNzdzByZA==
demo-Passw0rd
```

```sh
# etcdctl in the etcd Pod, with etcd's certificate: a function for every task that reads etcd
etcd() { kubectl -n kube-system exec etcd-cks-cp -- etcdctl --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key "$@"; }
```

A shell function lasts as long as the shell: define it again in a new one.

```sh
# a Secret's key in etcd: /registry/secrets/<namespace>/<name>
etcd get /registry/secrets/bank/db-creds --keys-only
```

```
/registry/secrets/bank/db-creds

```

```sh
# the start of the value, unprintable bytes as dots
etcd get /registry/secrets/bank/db-creds --print-value-only | head -c 120 | tr -c '[:print:]' '.'; echo
# lines that contain the password: 1, it's there in plain text
etcd get /registry/secrets/bank/db-creds --print-value-only | grep -ac demo-Passw0rd
```

```
k8s.....v1..Secret........db-creds....bank".*$a6579db8-a044-43a0-bc6c-7e3697eea56a2.8.B...........u..kubectl-create..Upd
1
```

`k8s` then binary: the object in protobuf, not encrypted. In etcd the value isn't even base64: `grep` finds the password as it was typed.
</details>

<details>
<summary>2. One Secret, not all of them</summary>

```sh
# act as reporter
AS="--as system:serviceaccount:bank:reporter"
k -n bank get secret db-creds $AS
```

```
Error from server (Forbidden): secrets "db-creds" is forbidden: User "system:serviceaccount:bank:reporter" cannot get resource "secrets" in API group "" in the namespace "bank"
```

`get` is refused. But `list` returns whole objects, data included:

```sh
k -n bank get secrets $AS -o jsonpath='{range .items[*]}{.metadata.name}: {.data}{"\n"}{end}'
```

```
api-token: {"token":"ZGVtby1Ub2tlbjQy"}
db-creds: {"password":"ZGVtby1QYXNzdzByZA==","username":"YXBw"}
```

`list` on Secrets reads every Secret of the namespace, the ones created later too. Replace it with `get` on one name:

```sh
k -n bank delete rolebinding reporter-list
k -n bank delete role secret-lister
# resourceNames: db-creds only
k -n bank create role db-creds-reader --verb get --resource secrets --resource-name db-creds
k -n bank create rolebinding reporter-db-creds --role db-creds-reader --serviceaccount bank:reporter
```

```sh
k -n bank auth can-i list secrets $AS
k -n bank auth can-i get secret/db-creds $AS
k -n bank auth can-i get secret/api-token $AS
```

```
no
yes
no
```

```sh
k -n bank get secret db-creds $AS -o jsonpath='{.data.username}' | base64 -d; echo
k -n bank get secrets $AS
```

```
app
Error from server (Forbidden): secrets is forbidden: User "system:serviceaccount:bank:reporter" cannot list resource "secrets" in API group "" in the namespace "bank"
```
</details>

<details>
<summary>3. A Secret in a Pod</summary>

```sh
cat > app.yaml <<'EOF'
apiVersion: v1
kind: Pod
metadata:
  name: app
  namespace: bank
spec:
  containers:
  - name: app
    image: busybox:1.37
    command: ["sleep", "1d"]
    env:
    - name: DB_PASSWORD             # the env var: one key of the Secret
      valueFrom:
        secretKeyRef:
          name: db-creds
          key: password
    volumeMounts:
    - name: db
      mountPath: /etc/db
      readOnly: true
  volumes:
  - name: db                        # the files: one per key of the Secret
    secret:
      secretName: db-creds
      defaultMode: 0400             # r-- for the owner, nothing for the others
EOF
k apply -f app.yaml
k -n bank wait --for=condition=Ready pod/app
```

```sh
# -L: the files, not the links the kubelet puts in front of them
k -n bank exec app -- ls -lL /etc/db
k -n bank exec app -- cat /etc/db/password; echo
k -n bank exec app -- printenv DB_PASSWORD
```

```
total 8
-r--------    1 root     root            13 Dec 13 15:55 password
-r--------    1 root     root             3 Dec 13 15:55 username
demo-Passw0rd
demo-Passw0rd
```

```sh
# a new password: create the Secret again, and replace it
k -n bank create secret generic db-creds --from-literal=username=app --from-literal=password=demo-Rotated1 --dry-run=client -o yaml | k replace -f -
```

```sh
# repeat until it changes: 65 s on the lab
k -n bank exec app -- cat /etc/db/password; echo
# never changes
k -n bank exec app -- printenv DB_PASSWORD
```

```
demo-Rotated1
demo-Passw0rd
```

The kubelet updates the files of a Secret volume on its next sync, without restarting anything. An env var is set once, when the container starts: to get the new value, restart the Pod (for a Deployment, `k rollout restart`).
</details>

<details>
<summary>4. Encrypt Secrets at rest</summary>

```sh
# back up the manifest outside manifests/
sudo cp /etc/kubernetes/manifests/kube-apiserver.yaml /root/kube-apiserver.yaml.enc.bak
```

```sh
# a directory only root can open, for the configuration and its key
sudo mkdir -p /etc/kubernetes/enc
sudo chmod 700 /etc/kubernetes/enc
# a random 32-byte key, in base64: written in the file only, never printed
KEY=$(head -c 32 /dev/urandom | base64)
sudo tee /etc/kubernetes/enc/config.yaml >/dev/null <<EOF
apiVersion: apiserver.config.k8s.io/v1
kind: EncryptionConfiguration
resources:
- resources:
  - secrets
  providers:
  - aescbc:
      keys:
      - name: key1
        secret: $KEY
  - identity: {}
EOF
sudo chmod 600 /etc/kubernetes/enc/config.yaml
unset KEY
```

`aescbc` first: it encrypts every write. `identity` second: the API server still reads the Secrets written before, in plain text.

```sh
# the configuration, key hidden
sudo sed 's/secret: .*/secret: <hidden>/' /etc/kubernetes/enc/config.yaml
```

```yaml
apiVersion: apiserver.config.k8s.io/v1
kind: EncryptionConfiguration
resources:
- resources:
  - secrets
  providers:
  - aescbc:
      keys:
      - name: key1
        secret: <hidden>
  - identity: {}
```

```sh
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
    - --encryption-provider-config=/etc/kubernetes/enc/config.yaml   # added
    ...
    volumeMounts:
    - mountPath: /etc/kubernetes/enc                                   # added
      name: enc
      readOnly: true
    ...
  volumes:
  - hostPath:                                                          # added
      path: /etc/kubernetes/enc
      type: Directory
    name: enc
```

```sh
# only the three additions: the line numbers depend on your manifest
sudo diff /root/kube-apiserver.yaml.enc.bak /etc/kubernetes/manifests/kube-apiserver.yaml
```

```
21a22
>     - --encryption-provider-config=/etc/kubernetes/enc/config.yaml
83a85,87
>     - mountPath: /etc/kubernetes/enc
>       name: enc
>       readOnly: true
108a113,116
>   - hostPath:
>       path: /etc/kubernetes/enc
>       type: Directory
>     name: enc
```

```sh
# the kubelet restarts the API server: ready after 45 s on the lab
sudo crictl ps --name kube-apiserver
k get --raw /readyz
```

```sh
# a new Secret
k -n bank create secret generic session-key --from-literal=key=demo-Session9
etcd get /registry/secrets/bank/session-key --print-value-only | head -c 40 | tr -c '[:print:]' '.'; echo
# 0: not in plain text
etcd get /registry/secrets/bank/session-key --print-value-only | grep -ac demo-Session9
# 1: the old Secret is still in plain text
etcd get /registry/secrets/bank/db-creds --print-value-only | grep -ac demo-Rotated1
# the API decrypts
k -n bank get secret session-key -o jsonpath='{.data.key}' | base64 -d; echo
```

```
k8s:enc:aescbc:v1:key1:..[.|......)g..|.
0
1
demo-Session9
```

The prefix names how the value is encrypted: `aescbc`, with the key named `key1`. After it, only encrypted bytes.
</details>

<details>
<summary>5. Encrypt the Secrets that exist</summary>

The configuration only applies to writes. Rewrite every Secret: read them all, then replace each one with itself.

```sh
# one line "secret/<name> replaced" per Secret: 6 on the lab
k get secrets -A -o json | k replace -f -
```

```sh
# every Secret in etcd, and how many start with the prefix of key1
total=0; enc=0
for key in $(etcd get /registry/secrets --prefix --keys-only); do
  total=$((total+1))
  etcd get "$key" --print-value-only | head -c 30 | grep -aq 'k8s:enc:aescbc:v1:key1' && enc=$((enc+1))
done
echo "Secrets in etcd: $total, encrypted with key1: $enc"
```

```
Secrets in etcd: 6, encrypted with key1: 6
```

```sh
etcd get /registry/secrets/bank/db-creds --print-value-only | head -c 40 | tr -c '[:print:]' '.'; echo
etcd get /registry/secrets/bank/db-creds --print-value-only | grep -ac demo-Rotated1
```

```
k8s:enc:aescbc:v1:key1:&;.........B~.`L.
0
```
</details>

<details>
<summary>6. Diagnose</summary>

a. Encryption at rest protects what etcd stores: its files on disk, its backups, someone who reads etcd directly. The API server decrypts for every client allowed to read the Secret:

```sh
k -n bank get secret db-creds --as system:serviceaccount:bank:reporter -o jsonpath='{.data.password}' | base64 -d; echo
```

```
demo-Rotated1
```

Who reads a Secret through the API is RBAC's job (task 2).

b. The first provider encrypts the writes: `identity` writes in plain text. To read, the API server takes the provider that matches the value's prefix: the encrypted Secrets start with `k8s:enc:aescbc:v1:key1:`, and `aescbc` with `key1` is still in the list. The cleanup uses this to decrypt. After its step 1:

```sh
k -n bank create secret generic written-plain --from-literal=key=demo-Plain7
etcd get /registry/secrets/bank/written-plain --print-value-only | head -c 60 | tr -c '[:print:]' '.'; echo
etcd get /registry/secrets/bank/written-plain --print-value-only | grep -ac demo-Plain7
```

```
secret/written-plain created
k8s.....v1..Secret........written-plain....bank".*$b3ff16e0-
1
```

c. Without `aescbc`, no provider matches the prefix `k8s:enc:aescbc:v1:key1:`: no Secret can be read.

To see it, keep the configuration with the key, then leave only `identity`:

```sh
sudo cp -p /etc/kubernetes/enc/config.yaml /etc/kubernetes/enc/aescbc.yaml
sudo tee /etc/kubernetes/enc/config.yaml >/dev/null <<'EOF'
apiVersion: apiserver.config.k8s.io/v1
kind: EncryptionConfiguration
resources:
- resources:
  - secrets
  providers:
  - identity: {}
EOF
# the API server reads the configuration when it starts: restart it
sudo crictl stop $(sudo crictl ps --name kube-apiserver -q)
```

It answers again after 84 s on the lab, never ready:

```sh
k get --raw '/readyz?verbose' 2>&1 | sed 's/\\n/\n/g' | head -8
```

```
Error from server (InternalError): an error on the server ("[+]ping ok
[+]log ok
[+]etcd ok
[+]etcd-readiness ok
[-]informer-sync failed: reason withheld
[+]poststarthook/start-apiserver-admission-initializer ok
[+]poststarthook/generic-apiserver-start-informers ok
[+]poststarthook/priority-and-fairness-config-consumer ok
```

```sh
k -n bank get secret db-creds
k -n bank get secrets
```

```
Error from server (InternalError): Internal error occurred: StorageError: corrupt object, Code: 7, Key: /secrets/bank/db-creds, ResourceVersion: 0, AdditionalErrorMsg: data from the storage is not transformable revision=0: no matching prefix found
Error from server (StorageReadError): failed to read one or more secrets from the storage: StorageError: corrupt object, Code: 7, Key: /registry/secrets/bank/db-creds, ResourceVersion: 0, AdditionalErrorMsg: data from the storage is not transformable revision=0: no matching prefix found
```

```sh
# other resources: fine
k -n bank get sa default -o name
```

```
serviceaccount/default
```

- `no matching prefix found`: the value is encrypted, and no provider of the configuration can decrypt it.
- `informer-sync failed`: the API server keeps its own caches of some resources, Secrets among them, and waits for them before being ready. The Secrets can't be loaded, so it never becomes ready. `reason withheld`: the API server doesn't give the reason to clients.
- Only Secrets fail: the configuration only covers `secrets`.

Put the key back:

```sh
sudo cp -p /etc/kubernetes/enc/aescbc.yaml /etc/kubernetes/enc/config.yaml
sudo crictl stop $(sudo crictl ps --name kube-apiserver -q)
# ok after 45 s on the lab
k get --raw /readyz
k -n bank get secret db-creds -o jsonpath='{.data.username}' | base64 -d; echo
```

```
app
```

The key is the only way to read the encrypted Secrets: lose it, and they're lost. To turn encryption off, decrypt first, then remove the configuration: that's the cleanup.
</details>

## Gotchas

- **base64 isn't encryption** (task 1).
- **No encryption at rest by default.** Secrets are in plain text in etcd, and in every backup of it (task 1).
- **A new configuration only encrypts new writes.** Rewrite every Secret with `k get secrets -A -o json | k replace -f -`, then check in etcd (task 5).
- **The first provider writes, the prefix chooses who reads** (task 6b).
- **Never remove the key while a Secret is still encrypted.** Without it, no Secret can be read, and the API server is never ready (task 6c). Decrypt first: the cleanup.
- **The API server reads the configuration when it starts:** after changing the file, restart it with `sudo crictl stop $(sudo crictl ps --name kube-apiserver -q)`, unless it runs with `--encryption-provider-config-automatic-reload` *(docs)*.
- **Mount the configuration's directory** in the API server's Pod: the flag alone points to a file the container can't see.
- **The key is a file on the control plane.** Directory `700`, file `600`, root only. `kms` keeps the key off the node *(docs)*.
- **Encryption at rest doesn't restrict the API:** RBAC does (task 6a).
- **`list` returns the data of every Secret,** not only their names. Give `get` with `--resource-name` (task 2). `watch` gives the data too *(docs)*.
- **Creating a Pod gives access to the Secrets of its namespace:** the Pod can use any of them, and its owner can read them inside it *(docs)*.
- **Env vars don't follow the Secret:** restart the Pod. Files do, after about a minute (task 3). A Secret mounted with `subPath` doesn't *(docs)*.
- **`defaultMode` is octal in YAML (`0400`), decimal in JSON (`256`)** *(docs)*.
- **etcdctl needs etcd's certificates:** in the etcd Pod, `/etc/kubernetes/pki/etcd/` (task 1).

## Cleanup

Decrypt before removing the configuration. Step 1: `identity` first, `aescbc` second.

```sh
sudo vi /etc/kubernetes/enc/config.yaml
```

```yaml
  providers:
  - identity: {}          # moved first: writes in plain text
  - aescbc:               # still there: reads the encrypted Secrets
      keys:
      - name: key1
        secret: ...
```

```sh
sudo crictl stop $(sudo crictl ps --name kube-apiserver -q)
# ok after 84 s on the lab
k get --raw /readyz
```

Step 2: rewrite every Secret, now in plain text, and check that none is left encrypted.

```sh
k get secrets -A -o json | k replace -f -
```

```sh
total=0; enc=0
for key in $(etcd get /registry/secrets --prefix --keys-only); do
  total=$((total+1))
  etcd get "$key" --print-value-only | head -c 30 | grep -aq 'k8s:enc:aescbc:v1:key1' && enc=$((enc+1))
done
echo "Secrets in etcd: $total, encrypted with key1: $enc"
```

```
Secrets in etcd: 5, encrypted with key1: 0
```

The total depends on your cluster's Secrets: what matters is `encrypted with key1: 0`.

Step 3, only once it says 0: the manifest from before, then the configuration and the key.

```sh
sudo cp /root/kube-apiserver.yaml.enc.bak /etc/kubernetes/manifests/kube-apiserver.yaml
# ok after 45 s on the lab
k get --raw /readyz
sudo rm -r /etc/kubernetes/enc /root/kube-apiserver.yaml.enc.bak
```

Restore the manifest before removing the directory: while the flag is there, the API server needs it to start.

```sh
k delete ns bank
rm -f app.yaml
```

## References

- [Kubernetes: Secrets](https://kubernetes.io/docs/concepts/configuration/secret/)
- [Kubernetes: Good practices for Kubernetes Secrets](https://kubernetes.io/docs/concepts/security/secrets-good-practices/)
- [Kubernetes: Encrypting Confidential Data at Rest](https://kubernetes.io/docs/tasks/administer-cluster/encrypt-data/)
- [Kubernetes: Decrypt Confidential Data that is Already Encrypted at Rest](https://kubernetes.io/docs/tasks/administer-cluster/decrypt-data/)
- [Kubernetes: Using RBAC Authorization, referring to resources by name](https://kubernetes.io/docs/reference/access-authn-authz/rbac/#referring-to-resources)
