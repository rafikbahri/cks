# Practice: Restrict Pod traffic with NetworkPolicies

CKS domain **Cluster Setup**, "Use network security policies to restrict cluster level access". Native `networking.k8s.io/v1` NetworkPolicies only: no `CiliumNetworkPolicy`, no CRDs.

Verified on this lab on 2026-12-01: Kubernetes v1.37.3, Cilium v1.20.3 (VXLAN, with kube-proxy).

## Why native NetworkPolicies

- They are the Kubernetes API: any CNI with policy support enforces them. CNI resources (`CiliumNetworkPolicy`, Calico's `GlobalNetworkPolicy`) add deny rules, cluster-wide scope or L7 rules, but only work on that CNI.
- Cilium is only the enforcer here. Where the spec leaves the behaviour to the CNI (traffic from the node, `ipBlock` and Pod IPs), the results below are Cilium's: see [Gotchas](#gotchas).
- The API server stores a NetworkPolicy whatever the CNI: one without policy support accepts it and ignores it.

**Everything runs on the control plane**, as the `lima` user.

```sh
# open a shell on the control plane
limactl shell cks-cp
```

## Setup

Three namespaces: `shop` (the app), `monitoring` (a trusted scraper), `other` (untrusted). `api` listens on **8080** behind a Service on port **80**. The clients are busybox Pods that sleep; the checks `exec` into them.

```sh
# namespaces
k create ns shop
k create ns monitoring
k create ns other
```

```sh
# api: nginx listening on 8080, Service port 80 -> 8080
k -n shop create deployment api --image nginxinc/nginx-unprivileged:1.29 --port 8080
k -n shop expose deployment api --port 80 --target-port 8080
```

```sh
# clients, told apart by their app label
k -n shop run frontend --image busybox:1.36 --labels app=frontend -- sleep 1d
k -n shop run client --image busybox:1.36 --labels app=client -- sleep 1d
k -n monitoring run prometheus --image busybox:1.36 --labels app=prometheus -- sleep 1d
k -n monitoring run grafana --image busybox:1.36 --labels app=grafana -- sleep 1d
k -n other run prometheus --image busybox:1.36 --labels app=prometheus -- sleep 1d
```

```sh
# wait until everything runs
k -n shop rollout status deploy/api
k wait --for=condition=Ready pod --all -n shop
k wait --for=condition=Ready pod --all -n monitoring
k wait --for=condition=Ready pod --all -n other
```

The check used in every task: can this Pod reach `api` (2 s timeout)?

```sh
# one client
k -n shop exec frontend -- wget -q -O /dev/null -T 2 http://api.shop.svc.cluster.local && echo allowed || echo blocked
```

```sh
# all five clients
for p in shop/frontend shop/client monitoring/prometheus monitoring/grafana other/prometheus; do
  printf '%-22s ' $p; k -n ${p%/*} exec ${p#*/} -- wget -q -O /dev/null -T 2 http://api.shop.svc.cluster.local 2>/dev/null && echo allowed || echo blocked
done
```

Before any policy, all five are `allowed`.

When a check surprises you, read the policy back as Kubernetes stored it:

```sh
# a policy in words (no name: every policy in the namespace)
k -n shop describe netpol api-allow-frontend
```

What to look for:

- `PodSelector: app=api`: the Pods the policy is about. Swapped selectors show up here.
- `Allowing ingress traffic:`, then `To Port: 8080/TCP` and one `From:` block per list item. The selectors inside one block must all match; separate blocks are alternatives.
- `<none> (Selected pods are isolated for ingress connectivity)`: nothing is allowed in that direction.
- `Not affecting egress traffic`: this policy doesn't isolate egress.

`describe` doesn't list the Pods a selector matches. Check the labels with `k -n shop get pod -l app=api`.

## Tasks

Do them in order; each has a check. Solutions are at the end.

1. **Default deny.** In `shop`, block all incoming traffic to every Pod, current and future.
   Check: all five clients `blocked`, even `frontend` and `client` in `shop`.

2. **Frontend to api.** Policy `api-allow-frontend`: Pods labelled `app=frontend` may reach `api`, on the port `api` really listens on.
   Check: `shop/frontend` allowed, `shop/client` blocked.

3. **Monitoring.** Policy `api-allow-prometheus`: Pods labelled `app=prometheus` **in namespace `monitoring` only** may reach `api` on the same port.
   Check: `monitoring/prometheus` allowed, `monitoring/grafana` and `other/prometheus` blocked.

4. **Named port.** Make `api-allow-frontend` use the port name `http` instead of the number. In this order:
   - Change the policy only. Check: `kubectl` reports no error, yet `shop/frontend` is blocked. Why?
   - Then name the `api` container port `http`. Check: `shop/frontend` allowed again, `shop/client` still blocked.

5. **Default deny egress.** In `shop`, block all outgoing traffic. Then allow just enough for `frontend` to call `http://api.shop.svc.cluster.local` by name.
   Check, after the deny: the name lookup fails.
   ```sh
   # DNS from frontend
   k -n shop exec frontend -- nslookup -timeout=2 api.shop.svc.cluster.local
   ```
   Check, after the fix: `frontend` to `api` allowed, the outside world still blocked.
   ```sh
   # frontend to api, by name
   k -n shop exec frontend -- wget -q -O /dev/null -T 2 http://api.shop.svc.cluster.local && echo allowed || echo blocked
   ```
   ```sh
   # frontend to the internet
   k -n shop exec frontend -- nc -z -w 2 1.0.0.1 80 && echo allowed || echo blocked
   ```

6. **Internet, minus one address.** Policy `client-egress-internet`: `client` may reach anything outside the cluster except `1.1.1.1`. It stands in for a cloud metadata endpoint (`169.254.169.254`), which the lab doesn't have.
   Check: `1.0.0.1` allowed, `1.1.1.1` blocked.
   ```sh
   # allowed address
   k -n shop exec client -- nc -z -w 2 1.0.0.1 80 && echo allowed || echo blocked
   ```
   ```sh
   # excepted address
   k -n shop exec client -- nc -z -w 2 1.1.1.1 80 && echo allowed || echo blocked
   ```

7. **Diagnose.** Explain each result:
   - a. Task 3 written like this also lets `monitoring/grafana` in:
     ```yaml
       ingress:
       - from:
         - namespaceSelector:
             matchLabels:
               kubernetes.io/metadata.name: monitoring
         - podSelector:
             matchLabels:
               app: prometheus
     ```
   - b. Task 2 with `port: 80` leaves `frontend` blocked.
   - c. With the default deny in place, the `api` Pod answers 200 from `cks-worker` and times out from `cks-cp`:
     ```sh
     # api Pod IP (the Pod runs on cks-worker)
     k -n shop get pod -l app=api -o wide
     ```
     ```sh
     # from each node (on the Mac, or ssh to the node)
     limactl shell cks-worker curl -s -o /dev/null -m 2 -w '%{http_code}\n' http://<api-pod-ip>:8080/
     limactl shell cks-cp curl -s -o /dev/null -m 2 -w '%{http_code}\n' http://<api-pod-ip>:8080/
     ```
   - d. `k -n shop get netpol` shows `POD-SELECTOR <none>` for `default-deny-ingress`. Does it select no Pods?

## Solutions

<details>
<summary>1. Default deny</summary>

No generator: `kubectl create` has no `networkpolicy`. Copy from the [Network Policies](https://kubernetes.io/docs/concepts/services-networking/network-policies/#default-deny-all-ingress-traffic) page:

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny-ingress
  namespace: shop
spec:
  podSelector: {}
  policyTypes:
  - Ingress
```

```sh
# apply it
k apply -f default-deny-ingress.yaml
```

`podSelector: {}` selects every Pod in the namespace, future ones included. `Ingress` in `policyTypes` with no `ingress:` rules allows nothing in.
</details>

<details>
<summary>2. Frontend to api</summary>

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: api-allow-frontend
  namespace: shop
spec:
  podSelector:
    matchLabels:
      app: api
  policyTypes:
  - Ingress
  ingress:
  - from:
    - podSelector:
        matchLabels:
          app: frontend
    ports:
    - protocol: TCP
      port: 8080
```

The port is the Pod's (8080), not the Service's (80): the policy sees the traffic after the Service has sent it to the Pod.

```sh
# the Pod port behind the Service
k -n shop get svc api -o jsonpath='{.spec.ports[0].targetPort}{"\n"}'
```
</details>

<details>
<summary>3. Monitoring</summary>

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: api-allow-prometheus
  namespace: shop
spec:
  podSelector:
    matchLabels:
      app: api
  policyTypes:
  - Ingress
  ingress:
  - from:
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: monitoring
      podSelector:
        matchLabels:
          app: prometheus
    ports:
    - protocol: TCP
      port: 8080
```

One list item with both selectors: the Pod must match **both**. Every namespace has the `kubernetes.io/metadata.name` label, set by the API server, so `monitoring` needs no extra label:

```sh
# namespace labels
k get ns monitoring --show-labels
```
</details>

<details>
<summary>4. Named port</summary>

Replace the number with the name in `api-allow-frontend`:

```sh
# edit the policy: port: http
k -n shop edit netpol api-allow-frontend
```

```yaml
    ports:
    - protocol: TCP
      port: http
```

The API server accepts any name. For an ingress rule, the name is looked up in the container ports of the Pods the policy selects, here `api`, and its port has no name yet: the rule matches nothing, so `frontend` is blocked.

```sh
# api's container ports: no name
k -n shop get pod -l app=api -o jsonpath='{.items[0].spec.containers[0].ports}{"\n"}'
```

Name the port in the Deployment, with `k -n shop edit deploy api` or:

```sh
# name the container port http (rolls out a new api Pod)
k -n shop patch deployment api --type json -p '[{"op":"add","path":"/spec/template/spec/containers/0/ports/0/name","value":"http"}]'
```

The new `api` Pod has a port named `http`, and `frontend` gets in. The name is resolved on each Pod, so the policy keeps working if `api` moves to another port number under the same name.
</details>

<details>
<summary>5. Default deny egress</summary>

Deny all egress:

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny-egress
  namespace: shop
spec:
  podSelector: {}
  policyTypes:
  - Egress
```

That breaks DNS too. Allow it to CoreDNS, UDP and TCP:

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-dns
  namespace: shop
spec:
  podSelector: {}
  policyTypes:
  - Egress
  egress:
  - to:
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: kube-system
      podSelector:
        matchLabels:
          k8s-app: kube-dns
    ports:
    - protocol: UDP
      port: 53
    - protocol: TCP
      port: 53
```

The name now resolves, but `frontend` still can't connect: its own egress must allow `api` too, on top of `api`'s ingress (task 2).

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: frontend-egress-api
  namespace: shop
spec:
  podSelector:
    matchLabels:
      app: frontend
  policyTypes:
  - Egress
  egress:
  - to:
    - podSelector:
        matchLabels:
          app: api
    ports:
    - protocol: TCP
      port: 8080
```
</details>

<details>
<summary>6. Internet, minus one address</summary>

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: client-egress-internet
  namespace: shop
spec:
  podSelector:
    matchLabels:
      app: client
  policyTypes:
  - Egress
  egress:
  - to:
    - ipBlock:
        cidr: 0.0.0.0/0
        except:
        - 1.1.1.1/32
```

On a cloud cluster, the same policy with `169.254.169.254/32` in `except` blocks the metadata endpoint. `0.0.0.0/0` does not open the cluster's Pods on Cilium: see [Gotchas](#gotchas).
</details>

<details>
<summary>7. Diagnose</summary>

a. Two list items are an **OR**: any Pod in `monitoring`, **or** Pods labelled `app=prometheus` in the policy's own namespace (`shop`). `grafana` matches the first. `other/prometheus` stays blocked: a `podSelector` alone only looks in the policy's namespace. Put both selectors in **one** item (no `-` before `podSelector`) for an AND. `k -n shop describe netpol` shows the difference: two `From:` blocks for the OR, one block with both selectors for the AND.

b. Port 80 is the Service's port. The policy matches the Pod's port, 8080 (or its name, task 4).

c. Cilium always lets a node reach the Pods running on it, so the kubelet's probes keep working: `cks-worker` gets 200. From another node the policy applies: `cks-cp` times out. Test policies from Pods, not from the node.

d. No: `<none>` is how kubectl prints the empty selector `{}`, and `{}` selects **every** Pod in the namespace. `describe` says so: `PodSelector: <none> (Allowing the specific traffic to all pods in this namespace)`.

```sh
# the selector in words
k -n shop describe netpol default-deny-ingress
```
</details>

## Gotchas

- **A selected Pod is isolated, per direction.** A Pod that no policy selects accepts and sends everything. Once any policy selects it with `Ingress` in `policyTypes`, only what a policy allows gets in. `Egress` works the same way, separately.
- **Policies only add allows.** There are no deny rules and no order: a Pod accepts the sum of what all the policies selecting it allow. A "default deny" is just a policy that isolates and allows nothing, so it never wins over `api-allow-frontend` (task 2). To block traffic that a policy allows, change or delete that policy.
- **Both ends count.** If the client is egress-isolated and the server ingress-isolated, both need an allow (task 5).
- **`policyTypes` left out.** `Ingress` is always assumed; `Egress` only if the policy has `egress:` rules. A deny-all-egress policy must list `Egress`.
- **DNS** goes first after a default deny egress, and over UDP **and** TCP 53.
- **`ipBlock` is for addresses outside the cluster.** Whether it matches Pod IPs depends on the CNI: on Cilium it doesn't, so `0.0.0.0/0` does not let a Pod reach other Pods (checked on this lab with the server's ingress open).
- **Test from Pods.** The Pod's own node always gets in on Cilium (task 7c); a check from the node proves nothing.
- **No error for a policy that does nothing.** A wrong label, namespace, port or port name is accepted silently (task 4): read it back with `k describe netpol`, and run a check from an allowed and from a blocked Pod.

## Cleanup

```sh
# remove the practice namespaces, their policies go with them
k delete ns shop monitoring other
```

## References

- [Kubernetes: Network Policies](https://kubernetes.io/docs/concepts/services-networking/network-policies/)
- [Kubernetes: Declare Network Policy](https://kubernetes.io/docs/tasks/administer-cluster/declare-network-policy/)
- [Kubernetes API: NetworkPolicy](https://kubernetes.io/docs/reference/kubernetes-api/policy-resources/network-policy-v1/)
- [Cilium: Network Policy](https://docs.cilium.io/en/stable/security/policy/)
