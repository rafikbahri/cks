# Gotchas

Things to be careful about.

## `kubectl --token` on top of the admin kubeconfig still runs as admin

The admin kubeconfig holds a **client certificate**. kubectl sends it along with `--token`, and the API server stops at the first authenticator that succeeds: the client certificate wins, the token is ignored.

```sh
curl -k -H "Authorization: Bearer <token>" https://localhost:6443/api/v1/namespaces/   # 403: user "rafik" (token only)
k get ns --token <token>                                                               # works: kubernetes-admin (cert)
k auth whoami --token <token>                                                          # proves it: kubernetes-admin
```

Test a token or a user's RBAC with one of:

```sh
k auth whoami --kubeconfig /dev/null --server https://localhost:6443 --insecure-skip-tls-verify --token <token>
k get ns --kubeconfig /dev/null --server https://localhost:6443 --insecure-skip-tls-verify --token <token>
k auth can-i list namespaces --as rafik
k get ns --as rafik
```
