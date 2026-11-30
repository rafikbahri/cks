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

## A made-up or wrong-controller annotation is silently ignored

`ingressclass.kubernetes.io/force-ssl-redirect: "true"` on an Ingress does nothing: plain HTTP still returns 200, with no error and no event.

- `ingressclass.kubernetes.io/` has one annotation only, `is-default-class`, and it goes on an **IngressClass**, not an Ingress.
- `force-ssl-redirect` is ingress-nginx's (`nginx.ingress.kubernetes.io/force-ssl-redirect`), a retired controller.
- Controllers ignore annotations they don't know.

Redirect and TLS annotations belong to the controller. Check which one runs, then look its annotations up in its docs:

```sh
k get ingressclass                              # CONTROLLER column
```

Traefik, HTTPS only (HTTP gets a 404):

```yaml
metadata:
  annotations:
    traefik.ingress.kubernetes.io/router.entrypoints: websecure
```

Kubernetes' own annotations: [Well-Known Labels, Annotations and Taints](https://kubernetes.io/docs/reference/labels-annotations-taints/).
