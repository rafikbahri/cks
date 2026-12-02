# Practice: Ingress with TLS on ingress-nginx

CKS domain **Cluster Setup**, "Properly set up Ingress objects with TLS", with the controller the exam most likely runs.

Verified on this lab on 2026-11-30: Kubernetes v1.37.3, ingress-nginx controller v1.15.1 (Helm chart 4.15.1).

## Why ingress-nginx

- The CKS list of [resources allowed during the exam](https://docs.linuxfoundation.org/tc-docs/certification/certification-resources-allowed) includes the ingress-nginx docs, and no other Ingress controller's.
- ingress-nginx is [retired](https://kubernetes.io/blog/2025/11/11/ingress-nginx-retirement/) (archived March 2026, no more security fixes): practise it for the exam, don't run it in production. [ingress-tls.md](ingress-tls.md) does the same practice on Traefik.

It behaves differently from Traefik:

| | ingress-nginx | Traefik |
|---|---|---|
| HTTP when the Ingress has `tls:` | redirected to HTTPS (308) by default | still served (200) |
| Default certificate | `Kubernetes Ingress Controller Fake Certificate` | `TRAEFIK DEFAULT CERT` |
| HSTS header | sent by default | not sent |
| Per-Ingress settings | `nginx.ingress.kubernetes.io/*` annotations | `traefik.ingress.kubernetes.io/*` annotations |
| Controller-wide settings | ConfigMap `ingress-nginx-controller` | Helm values, CRDs |

No LoadBalancer in the lab: ingress-nginx listens on NodePorts **32080** (HTTP) and **32443** (HTTPS), so it can run next to Traefik (30080/30443).

**Everything runs on the control plane**, as the `lima` user.

```sh
# open a shell on the control plane
limactl shell cks-cp
```

## Setup

Helm is installed on `cks-cp` by `cluster/up.sh`.

```sh
# install ingress-nginx on NodePorts, not the default class
helm install ingress-nginx ingress-nginx --repo https://kubernetes.github.io/ingress-nginx --version 4.15.1 \
  -n ingress-nginx --create-namespace \
  --set controller.service.type=NodePort \
  --set controller.service.nodePorts.http=32080 --set controller.service.nodePorts.https=32443 \
  --set controller.ingressClassResource.default=false --wait
```

```sh
# the IngressClass to use: nginx (controller k8s.io/ingress-nginx)
k get ingressclass
```

```sh
# worker IP used in the checks
W=$(k get node cks-worker -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}')
```

## Tasks

Do them in order; each has a check. Solutions are at the end.

1. **App.** In a new namespace `nginx-app`, run a Deployment `web` (image `nginx:1.29`, port 80) and a ClusterIP Service `web` on port 80.

2. **Certificate.** Create a self-signed certificate and key (`tls.crt`, `tls.key`) for `shop.cks.local`, valid 365 days, with the host in the Subject Alternative Name.
   Check: shows `DNS:shop.cks.local`.
   ```sh
   # print the certificate's SAN
   openssl x509 -in tls.crt -noout -ext subjectAltName
   ```

3. **Secret.** Store them in a TLS Secret `shop-tls` in `nginx-app`.
   Check: type is `kubernetes.io/tls`.
   ```sh
   # show the Secret and its type
   k -n nginx-app get secret shop-tls
   ```

4. **Ingress.** Create an Ingress `web` in `nginx-app`: class `nginx`, host `shop.cks.local`, path `/` (Prefix) to Service `web:80`, TLS with Secret `shop-tls`.
   Check: 200 with certificate verification, and the served certificate is yours.
   ```sh
   # HTTPS, verified against your certificate
   curl -s --resolve shop.cks.local:32443:$W --cacert tls.crt -o /dev/null -w "%{http_code}\n" https://shop.cks.local:32443/
   ```
   ```sh
   # subject of the certificate served for this host
   openssl s_client -connect $W:32443 -servername shop.cks.local </dev/null 2>/dev/null | openssl x509 -noout -subject
   ```

5. **HTTP to HTTPS.** Plain HTTP is already redirected: this returns **308** to `https://shop.cks.local/`.
   ```sh
   # status and redirect target of a plain HTTP request
   curl -s --resolve shop.cks.local:32080:$W -o /dev/null -w "%{http_code} %{redirect_url}\n" http://shop.cks.local:32080/
   ```
   - a. Turn the redirect off for this Ingress only: HTTP must return **200**. Then turn it back on.
   - b. Create an Ingress `plain` for `plain.cks.local` to `web:80` **without** TLS: HTTP returns 200. Make it redirect to HTTPS anyway: **308**.

6. **Modern TLS only.** Refuse TLS 1.2 on the whole controller, accept TLS 1.3.
   Check: TLS 1.2 fails with `alert protocol version`, TLS 1.3 shows `New, TLSv1.3`.
   ```sh
   # try TLS 1.2
   openssl s_client -connect $W:32443 -servername shop.cks.local -tls1_2 </dev/null
   ```
   ```sh
   # try TLS 1.3
   openssl s_client -connect $W:32443 -servername shop.cks.local -tls1_3 </dev/null
   ```

7. **HSTS.** Check the response headers. What does `strict-transport-security` do, and where is it configured?
   ```sh
   # HSTS header on an HTTPS response
   curl -sI --resolve shop.cks.local:32443:$W --cacert tls.crt https://shop.cks.local:32443/ | grep -i strict-transport
   ```

8. **Diagnose.** Explain each result, then fix the second:
   - a. This shows `CN = Kubernetes Ingress Controller Fake Certificate`:
     ```sh
     # certificate served for a host no Ingress has
     openssl s_client -connect $W:32443 -servername other.cks.local </dev/null 2>/dev/null | openssl x509 -noout -subject
     ```
   - b. Create an Ingress `web2` for `shop2.cks.local` with TLS Secret `shop2-tls`, where `shop2-tls` exists only in namespace `default`. Which certificate does `shop2.cks.local` get, and what do the Ingress events say?

## Solutions

<details>
<summary>1. App</summary>

```sh
# namespace, Deployment, Service
k create ns nginx-app
k -n nginx-app create deployment web --image nginx:1.29 --port 80
k -n nginx-app expose deployment web --port 80
```
</details>

<details>
<summary>2. Certificate</summary>

```sh
# self-signed cert + key with the host in the SAN
openssl req -x509 -newkey rsa:2048 -nodes -days 365 -keyout tls.key -out tls.crt \
  -subj "/CN=shop.cks.local" -addext "subjectAltName=DNS:shop.cks.local"
```
</details>

<details>
<summary>3. Secret</summary>

```sh
# TLS Secret from the cert and key
k -n nginx-app create secret tls shop-tls --cert tls.crt --key tls.key
```
</details>

<details>
<summary>4. Ingress</summary>

```sh
# Ingress with a Prefix path (/*) and TLS
k -n nginx-app create ingress web --class nginx --rule "shop.cks.local/*=web:80,tls=shop-tls"
```
</details>

<details>
<summary>5. HTTP to HTTPS</summary>

ingress-nginx redirects HTTP to HTTPS (308) as soon as an Ingress has `tls:`.

a. Per-Ingress switch:

```sh
# stop redirecting HTTP for this Ingress
k -n nginx-app annotate ingress web nginx.ingress.kubernetes.io/ssl-redirect="false"
```

```sh
# back to the default (redirect)
k -n nginx-app annotate ingress web nginx.ingress.kubernetes.io/ssl-redirect-
```

b. `force-ssl-redirect` redirects even without a `tls:` block (TLS terminated elsewhere):

```sh
# Ingress without TLS
k -n nginx-app create ingress plain --class nginx --rule "plain.cks.local/*=web:80"
```

```sh
# redirect it to HTTPS anyway
k -n nginx-app annotate ingress plain nginx.ingress.kubernetes.io/force-ssl-redirect="true"
```

Both exist controller-wide too, as `ssl-redirect` and `force-ssl-redirect` in the ConfigMap.
</details>

<details>
<summary>6. Modern TLS only</summary>

Controller-wide setting, in the ConfigMap `ingress-nginx-controller` (namespace `ingress-nginx`); default `"TLSv1.2 TLSv1.3"`:

```sh
# allow TLS 1.3 only
k -n ingress-nginx patch cm ingress-nginx-controller --type merge -p '{"data":{"ssl-protocols":"TLSv1.3"}}'
```

Or edit the ConfigMap:

```sh
# open the controller ConfigMap in an editor
k -n ingress-nginx edit cm ingress-nginx-controller
```

and add under `data:`:

```yaml
  ssl-protocols: "TLSv1.3"
```

The controller reloads it on its own, no restart. Wait a few seconds before checking.
</details>

<details>
<summary>7. HSTS</summary>

`strict-transport-security: max-age=31536000; includeSubDomains` tells browsers to use only HTTPS for this host (and its subdomains) for a year, even if the user types `http://`. ingress-nginx sends it by default; the ConfigMap keys are `hsts`, `hsts-max-age` and `hsts-include-subdomains`.
</details>

<details>
<summary>8. Diagnose</summary>

a. No Ingress matches the SNI `other.cks.local`: ingress-nginx answers with its built-in self-signed fake certificate. Seeing it means *your* Secret is not used for that request.

b. `shop2.cks.local` also gets the fake certificate: an Ingress can only use a Secret **in its own namespace**. The Ingress events only show `Normal Sync`, no warning:

```sh
# events of the Ingress: no error
k -n nginx-app describe ingress web2
```

Only the served certificate, or the controller logs, tell. Fix: create the Secret in `nginx-app`.
</details>

## Gotchas

- Annotation values are strings: quote them in YAML (`"true"`, `"false"`).
- The prefix is `nginx.ingress.kubernetes.io/`. `ingressclass.kubernetes.io/force-ssl-redirect` or `traefik.*` annotations are silently ignored by ingress-nginx.
- A ConfigMap key is controller-wide (every Ingress); an annotation is one Ingress.

## Cleanup

```sh
# remove the practice namespace
k delete ns nginx-app
```

```sh
# remove ingress-nginx
helm uninstall ingress-nginx -n ingress-nginx && k delete ns ingress-nginx
```

## References

- [ingress-nginx: annotations](https://kubernetes.github.io/ingress-nginx/user-guide/nginx-configuration/annotations/) (`ssl-redirect`, `force-ssl-redirect`)
- [ingress-nginx: ConfigMap](https://kubernetes.github.io/ingress-nginx/user-guide/nginx-configuration/configmap/) (`ssl-protocols`, `hsts`)
- [Kubernetes: Ingress TLS](https://kubernetes.io/docs/concepts/services-networking/ingress/#tls)
- [Linux Foundation: resources allowed during the exam](https://docs.linuxfoundation.org/tc-docs/certification/certification-resources-allowed)
