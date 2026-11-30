# Use the Kubernetes docs

Config files the API server reads from disk have no generator: `kubectl create`, `kubectl explain` and `--dry-run=client -o yaml` don't know them. Copy them from the docs (allowed during the exam).

| File | Doc page | Copy |
|---|---|---|
| EncryptionConfiguration | [Encrypting Confidential Data at Rest](https://kubernetes.io/docs/tasks/administer-cluster/encrypt-data/) | the `aescbc` example, with a key from the command below |
| Audit policy | [Auditing](https://kubernetes.io/docs/tasks/debug/debug-cluster/audit/) | the example `audit-policy.yaml`, plus the `kube-apiserver` flags and volume mounts |

Encryption key (32 random bytes, base64):

```sh
head -c 32 /dev/urandom | base64
```
