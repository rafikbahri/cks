# Practice: Properly set up Ingress with TLS

CKS domain **Cluster Setup**. Expose an app over HTTPS with an Ingress, then make it *properly* secure: no plain HTTP, modern TLS only, and know how to tell when the controller is not serving your certificate.

Verified on this lab on 2026-11-30: Kubernetes v1.37.3, Cilium 1.20.3 with kube-proxy, Traefik v3.8 (Helm chart 43.0.0).

## Why Traefik

- ingress-nginx is retired ([announcement](https://kubernetes.io/blog/2025/11/11/ingress-nginx-retirement/)): no more releases or security fixes.
- Cilium's own Ingress needs `kubeProxyReplacement=true`; this cluster runs kube-proxy.
- Traefik is maintained, runs as is on this cluster, and reads standard `Ingress` objects. In the exam a controller is usually preinstalled: the `Ingress` and `Secret` parts are the same whatever the controller.

No LoadBalancer in the lab, so Traefik listens on NodePorts **30080** (HTTP) and **30443** (HTTPS) on every node.

**Everything runs on the control plane**, as the `lima` user. The node IPs are not reachable from the Mac.

```sh
limactl shell cks-cp
```

## Setup

Helm, checksum-verified (once per node):

```sh
VER=v4.3.2 ARCH=$(dpkg --print-architecture)
curl -fsSL --remote-name-all "https://get.helm.sh/helm-${VER}-linux-${ARCH}.tar.gz"{,.sha256sum}
sha256sum --check "helm-${VER}-linux-${ARCH}.tar.gz.sha256sum"
sudo tar -xzf "helm-${VER}-linux-${ARCH}.tar.gz" -C /usr/local/bin --strip-components=1 --no-same-owner "linux-${ARCH}/helm"
helm version
```

Traefik:

```sh
helm install traefik traefik --repo https://traefik.github.io/charts --version 43.0.0 \
  -n traefik --create-namespace \
  --set service.spec.type=NodePort --set ports.web.nodePort=30080 --set ports.websecure.nodePort=30443 \
  --set ingressClass.isDefaultClass=false --wait
k get ingressclass                              # traefik
```

`isDefaultClass=false`: every Ingress must name its class, like in the exam.

The worker IP used in the checks:

```sh
W=$(k get node cks-worker -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}')
```

## Tasks

Do them in order; each has a check. Solutions are at the end.

1. **App.** In a new namespace `secure-app`, run a Deployment `web` (image `nginx:1.29`, port 80) and a ClusterIP Service `web` on port 80.

2. **Certificate.** Create a self-signed certificate and key (`tls.crt`, `tls.key`) for the host `app.cks.local`, valid 365 days, with the host in the **Subject Alternative Name**.
   Check: shows `DNS:app.cks.local`.
   ```sh
   openssl x509 -in tls.crt -noout -ext subjectAltName
   ```

3. **Secret.** Store them in a TLS Secret `app-tls` in `secure-app`.
   Check: type is `kubernetes.io/tls`.
   ```sh
   k -n secure-app get secret app-tls
   ```

4. **Ingress.** Create an Ingress `web` in `secure-app`: class `traefik`, host `app.cks.local`, path `/` (Prefix) to Service `web:80`, TLS with Secret `app-tls`.
   Check: HTTPS returns 200 **with certificate verification** and the served certificate is yours:
   ```sh
   curl -s --resolve app.cks.local:30443:$W --cacert tls.crt -o /dev/null -w "%{http_code}\n" https://app.cks.local:30443/
   openssl s_client -connect $W:30443 -servername app.cks.local </dev/null 2>/dev/null | openssl x509 -noout -subject
   ```

5. **No plain HTTP.** This returns **200**: TLS on the Ingress does not stop the app being served unencrypted.
   ```sh
   curl -s --resolve app.cks.local:30080:$W -o /dev/null -w "%{http_code}\n" http://app.cks.local:30080/
   ```
   Fix it twice:
   - a. Only for this Ingress: HTTP must return **404**, HTTPS still 200.
   - b. Undo a., then for the whole controller: HTTP must return **301** with `Location: https://app.cks.local/`.

6. **Modern TLS only.** Refuse TLS 1.2 for this Ingress, accept TLS 1.3.
   Check: TLS 1.2 fails with `alert protocol version`, TLS 1.3 connects.
   ```sh
   openssl s_client -connect $W:30443 -servername app.cks.local -tls1_2 </dev/null
   openssl s_client -connect $W:30443 -servername app.cks.local -tls1_3 </dev/null
   ```

7. **Diagnose.** Explain each result, then fix the second:
   - a. This shows `CN = TRAEFIK DEFAULT CERT`:
     ```sh
     openssl s_client -connect $W:30443 -servername other.cks.local </dev/null 2>/dev/null | openssl x509 -noout -subject
     ```
   - b. Create an Ingress `web2` for host `app2.cks.local` with TLS Secret `app2-tls`, where `app2-tls` exists only in namespace `default`. Which certificate does `app2.cks.local` get, and where is the error reported?

**Bonus.** Serve a second host `api.cks.local` from the same Ingress with its own certificate, and show with `-servername` that each host gets its own certificate (SNI).

## Solutions

<details>
<summary>1. App</summary>

```sh
k create ns secure-app
k -n secure-app create deployment web --image nginx:1.29 --port 80
k -n secure-app expose deployment web --port 80
```
</details>

<details>
<summary>2. Certificate</summary>

```sh
openssl req -x509 -newkey rsa:2048 -nodes -days 365 -keyout tls.key -out tls.crt \
  -subj "/CN=app.cks.local" -addext "subjectAltName=DNS:app.cks.local"
```

Clients check the SAN, not the CN: a certificate without the SAN fails verification.
</details>

<details>
<summary>3. Secret</summary>

```sh
k -n secure-app create secret tls app-tls --cert tls.crt --key tls.key
```
</details>

<details>
<summary>4. Ingress</summary>

`kubectl create ingress` generates the `tls:` block too:

```sh
k -n secure-app create ingress web --class traefik --rule "app.cks.local/*=web:80,tls=app-tls"
```

`/*` gives `pathType: Prefix`. Without the `*` (`app.cks.local/=web:80`) the path is `Exact`: `/` works, `/index.html` is a 404. Quote the rule so the shell leaves `*` alone.

Same as:

```yaml
spec:
  ingressClassName: traefik
  rules:
  - host: app.cks.local
    http:
      paths:
      - path: /
        pathType: Prefix
        backend:
          service:
            name: web
            port:
              number: 80
  tls:
  - hosts:
    - app.cks.local
    secretName: app-tls
```
</details>

<details>
<summary>5. No plain HTTP</summary>

a. Bind the Ingress to the HTTPS entrypoint only:

```sh
k -n secure-app annotate ingress web traefik.ingress.kubernetes.io/router.entrypoints=websecure
```

b. Remove it:

```sh
k -n secure-app annotate ingress web traefik.ingress.kubernetes.io/router.entrypoints-
```

Then redirect the whole HTTP entrypoint:

```sh
helm upgrade traefik traefik --repo https://traefik.github.io/charts --version 43.0.0 -n traefik --reuse-values \
  --set ports.web.http.redirections.entryPoint.to=websecure \
  --set ports.web.http.redirections.entryPoint.scheme=https \
  --set ports.web.http.redirections.entryPoint.permanent=true --wait
```

```sh
curl -s --resolve app.cks.local:30080:$W -o /dev/null -w "%{http_code} %{redirect_url}\n" http://app.cks.local:30080/
```

Check the `Location`, don't follow it: it points to port 443, which nothing answers on in this NodePort lab. Right after the upgrade, wait a few seconds for the old Traefik Pod to go.
</details>

<details>
<summary>6. Modern TLS only</summary>

Traefik's `TLSOption` resource, referenced by an annotation as `<namespace>-<name>@kubernetescrd`:

```yaml
apiVersion: traefik.io/v1alpha1
kind: TLSOption
metadata:
  name: modern
  namespace: secure-app
spec:
  minVersion: VersionTLS13
```

```sh
k -n secure-app annotate ingress web traefik.ingress.kubernetes.io/router.tls.options=secure-app-modern@kubernetescrd
```
</details>

<details>
<summary>7. Diagnose</summary>

a. No Ingress matches the SNI `other.cks.local`, so Traefik answers with its built-in self-signed default certificate. Seeing `TRAEFIK DEFAULT CERT` means *your* Secret is not being used for that request; with `curl` and no `--cacert`/`-k`, it shows as a certificate error.

b. `app2.cks.local` also gets `TRAEFIK DEFAULT CERT`. An Ingress can only use a Secret **in its own namespace**. Nothing on the Ingress says so, this shows no event:

```sh
k -n secure-app describe ingress web2
```

Only the served certificate (or the controller's logs) tells. Fix: create the Secret in `secure-app`.
</details>

<details>
<summary>Bonus: two hosts, two certificates</summary>

```sh
openssl req -x509 -newkey rsa:2048 -nodes -days 365 -keyout api.key -out api.crt \
  -subj "/CN=api.cks.local" -addext "subjectAltName=DNS:api.cks.local"
k -n secure-app create secret tls api-tls --cert api.crt --key api.key
k -n secure-app edit ingress web    # add a rule for api.cks.local and a second tls entry with api-tls
openssl s_client -connect $W:30443 -servername api.cks.local </dev/null 2>/dev/null | openssl x509 -noout -subject
```
</details>

## Gotchas

### A made-up or wrong-controller annotation is silently ignored

`ingressclass.kubernetes.io/force-ssl-redirect: "true"` on the Ingress does nothing for task 5: plain HTTP still returns 200, with no error and no event.

- `ingressclass.kubernetes.io/` has one annotation only, `is-default-class`, and it goes on an **IngressClass**, not an Ingress.
- `force-ssl-redirect` is ingress-nginx's (`nginx.ingress.kubernetes.io/force-ssl-redirect`), a retired controller.
- Controllers ignore annotations they don't know.

Redirect and TLS annotations belong to the controller. Check which one runs, then look its annotations up in its docs:

```sh
k get ingressclass                              # CONTROLLER column
```

Kubernetes' own annotations: [Well-Known Labels, Annotations and Taints](https://kubernetes.io/docs/reference/labels-annotations-taints/).

## Cleanup

```sh
k delete ns secure-app
helm uninstall traefik -n traefik && k delete ns traefik
```

Helm keeps Traefik's CRDs (`*.traefik.io`); they are harmless without the controller.

## References

- [Kubernetes: Ingress TLS](https://kubernetes.io/docs/concepts/services-networking/ingress/#tls)
- [Kubernetes: TLS Secrets](https://kubernetes.io/docs/concepts/configuration/secret/#tls-secrets)
- [Traefik: Kubernetes Ingress provider](https://doc.traefik.io/traefik/reference/install-configuration/providers/kubernetes/kubernetes-ingress/)
- [Traefik Helm chart](https://github.com/traefik/traefik-helm-chart)
