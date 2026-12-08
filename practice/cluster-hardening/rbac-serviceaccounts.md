# Practice: Minimize RBAC exposure and ServiceAccount tokens

CKS domain **Cluster Hardening**: "Use Role Based Access Controls to minimize exposure", "Exercise caution in using service accounts e.g. disable defaults, minimize permissions on newly created ones". Find out what a ServiceAccount may do, cut it down to what it needs, replace a token that never expires, keep tokens out of Pods that don't call the API, and request tokens that are short-lived, meant for one service, or tied to one Pod.

Written on 2026-12-07 for Kubernetes v1.37, from the Kubernetes docs linked below. Run on the lab on 2026-12-08: every check gives the result shown.

Needs `--authorization-mode=Node,RBAC` on the API server, kubeadm's default. If you broke it in the CIS benchmark practice, finish its task 2 first: with `AlwaysAllow`, every check below answers yes.

## How RBAC decides

| Object | Grants |
|---|---|
| `Role` | rules (verbs on resources) in one namespace |
| `ClusterRole` | rules for the whole cluster, or a template reused in namespaces |
| `RoleBinding` | a Role, **or a ClusterRole**, to subjects, in the binding's namespace only |
| `ClusterRoleBinding` | a ClusterRole to subjects, in every namespace |

- Rules only allow. No deny, no order: a subject may do what any of its bindings allows, like [NetworkPolicies](../cluster-setup/network-policies.md#gotchas).
- A ServiceAccount is the subject `system:serviceaccount:<namespace>:<name>`. Every namespace has one called `default`, used by every Pod that doesn't name another.

## Reading the answers

`k auth can-i <verb> <resource> -n <namespace> --as <subject>` asks the API server whether that request would be allowed, without sending it. It answers `yes` or `no` (exit code 0 or 1). With `--list` it prints a table instead: every resource and verb the subject is allowed in the namespace.

A real request gets an HTTP status code. `curl -w '%{http_code}'` prints the number, kubectl turns the errors into messages:

| Code | Name | Means | kubectl prints |
|---|---|---|---|
| `200` | OK | success: authenticated, then allowed | the result |
| `401` | Unauthorized | authentication failed: the API server doesn't accept the credential, so it doesn't know who you are | `error: You must be logged in to the server (Unauthorized)` |
| `403` | Forbidden | authenticated, then denied: it knows who you are, and no RBAC rule allows the request | `Error from server (Forbidden): ...` |

Despite its name, `401` is about **who** you are (authentication), `403` about **what** you may do (authorization). When `can-i` answers `no`, the real request gets `403`.

**Everything runs on the control plane**, as the `lima` user.

```sh
# open a shell on the control plane
limactl shell cks-cp
```

## Setup

```sh
# namespace, a Secret, a Deployment
k create ns team-a
k -n team-a create secret generic db --from-literal password=not-a-real-password
k -n team-a create deployment web --image nginxinc/nginx-unprivileged:1.29
```

```sh
# the CI ServiceAccount, bound to the built-in admin role "to make it work"
k -n team-a create serviceaccount ci
k -n team-a create rolebinding ci-admin --clusterrole admin --serviceaccount team-a:ci
```

```sh
# a long-lived token for ci, the pre-1.24 way: a Secret
k -n team-a apply -f - <<'EOF'
apiVersion: v1
kind: Secret
metadata:
  name: ci-token
  annotations:
    kubernetes.io/service-account.name: ci
type: kubernetes.io/service-account-token
EOF
```

```sh
# an app that never calls the API, running as the namespace's default ServiceAccount
k -n team-a run app --image curlimages/curl:8.22.0 --command -- sleep 1d
k -n team-a wait --for=condition=Ready pod/app
```

Shorthands used in the tasks:

```sh
# ci as an RBAC subject
CI=system:serviceaccount:team-a:ci
```

```sh
# the API server without the admin certificate of ~/.kube/config, to test a token on its own
API='--kubeconfig /dev/null --server https://127.0.0.1:6443 --certificate-authority /etc/kubernetes/pki/ca.crt'
```

`--kubeconfig /dev/null`: with the admin kubeconfig, kubectl also sends the admin's client certificate, and `--token` is ignored. See [Gotchas](../gotchas.md).

The check used in tasks 4 and 5: from inside a Pod, list the Pods, then the Secrets, with the Pod's own token, and print the HTTP code of each answer:

```sh
# list Pods, then Secrets, with the token mounted in app
k -n team-a exec app -- sh -c 'S=/var/run/secrets/kubernetes.io/serviceaccount; for r in pods secrets; do curl -s -o /dev/null -w "$r %{http_code}\n" --cacert $S/ca.crt -H "Authorization: Bearer $(cat $S/token)" https://kubernetes.default.svc/api/v1/namespaces/team-a/$r; done'
```

Before any change: `pods 403`, `secrets 403`. Both `Forbidden`: the API server accepts the token and knows it's `default`, and RBAC gives `default` nothing. A token it rejects would get `401` (Unauthorized).

## Tasks

Do them in order; each has a check. Solutions are at the end.

1. **Audit.** What may `ci` do in `team-a`? May it read Secrets there? And in `default`?
   Check: the full list, then one `k auth can-i` per question, each answering `yes` or `no`:
   ```sh
   # everything ci may do in team-a
   k auth can-i --list -n team-a --as $CI
   ```

2. **Least privilege.** `ci` only restarts and updates Deployments in `team-a`. Replace `ci-admin` with a Role `ci-deployer`: `get`, `list` and `patch` on Deployments, bound to `ci` by a RoleBinding `ci-deployer`.
   Check, first with `can-i`: `yes` for the `patch` a restart needs, `no` for the other two.
   ```sh
   # yes
   k auth can-i patch deployments -n team-a --as $CI
   ```
   ```sh
   # no
   k auth can-i get secrets -n team-a --as $CI
   k auth can-i delete deployments -n team-a --as $CI
   ```
   Then with the real requests: the restart works, the other two get `Forbidden` (403).
   ```sh
   # allowed
   k -n team-a rollout restart deployment web --as $CI
   ```
   ```sh
   # denied
   k -n team-a get secrets --as $CI
   k -n team-a delete deployment web --as $CI
   ```

3. **Long-lived token.** The Secret `ci-token` holds a token for `ci` with no expiry. Remove it, and give the CI system a token valid for 1 hour instead.
   Check, before: the Secret's token belongs to `ci`, `whoami` prints `Username system:serviceaccount:team-a:ci`.
   ```sh
   # whose token is in the Secret?
   T=$(k -n team-a get secret ci-token -o jsonpath='{.data.token}' | base64 -d)
   k auth whoami $API --token "$T"
   ```
   Check, after: wait 10 seconds, then the same `whoami` gets `Unauthorized` (401): the API server no longer accepts the token. Your new token belongs to `ci`.

4. **No token where none is needed.** `app` never calls the API, yet `default`'s token is mounted in it: the check from the setup gets `403` (Forbidden), not `401` (Unauthorized). The API server accepts the token and knows it's `default`, only RBAC stops it. Make sure Pods running as `default` in `team-a` get no token.
   Check: in a new `app` Pod, the token directory doesn't exist (`No such file or directory`).
   ```sh
   # the token directory in app
   k -n team-a exec app -- ls /var/run/secrets/kubernetes.io/serviceaccount
   ```

5. **Own ServiceAccount.** A Pod `reader` (same image and command as `app`) must list the Pods of `team-a` and nothing else, with its own ServiceAccount `pod-reader`. `default` stays without a token.
   `kubectl run` has no flag for the ServiceAccount: generate the Pod's YAML into a file with `--dry-run=client -o yaml`, edit it, apply it.
   Check: `can-i` answers `yes` for Pods, `no` for Secrets:
   ```sh
   # yes, then no
   k auth can-i list pods -n team-a --as system:serviceaccount:team-a:pod-reader
   k auth can-i list secrets -n team-a --as system:serviceaccount:team-a:pod-reader
   ```
   And the setup's check, run in `reader` instead of `app`: `pods 200` (success), `secrets 403` (Forbidden).

6. **TokenRequest API.** Every token with an expiry comes from the TokenRequest API: a `create` on the ServiceAccount's `token` subresource. `k create token` calls it (task 3), and so does the kubelet for each Pod's token. Practice its three settings: lifetime, audience, and the object the token is bound to.

   **a. Lifetime and audience.** A token for `ci`, valid 10 minutes, for another service called `vault`. Get it with `k create token`, then once more by sending the TokenRequest yourself with `k create --raw`.
   Check: its expiry is 10 minutes from now, and the API server rejects it: `whoami` gets `Unauthorized` (401).

   **b. Projected into a Pod.** A Pod `vault-client` (same image and command as `app`), running as `pod-reader`, gets no API token, only a `vault` token valid 10 minutes, in `/var/run/secrets/vault/token`. Generate it with `--dry-run=client -o yaml` into a file and edit it.
   Check: the `vault` token is there, the API token isn't:
   ```sh
   # the first directory lists token, the second doesn't exist
   k -n team-a exec vault-client -- ls /var/run/secrets/vault /var/run/secrets/kubernetes.io/serviceaccount
   ```

   **c. Bound to a Pod.** A token for `pod-reader` that dies with the Pod `reader`.
   Check: `whoami` shows `authentication.kubernetes.io/pod-name [reader]`. Delete `reader`, wait 10 seconds: `Unauthorized` (401).

7. **Diagnose.** Explain each result:
   - a. After task 2, `k auth can-i patch deployments --as $CI` answers `no`. Is the Role wrong?
   - b. A Role allows `get` on `secrets` with `resourceNames: [db]`. `k -n team-a get secret db` works for its subject, `k -n team-a get secrets` is `Forbidden`. Why?
   - c. Someone adds `create` on `pods` to `ci-deployer`. Why can `ci` now get at the `db` Secret, although no rule allows it?
   - d. `k -n team-a create rolebinding ci-view --clusterrole view --serviceaccount team-a:ci`: may `ci` now read every namespace? May it read `db`?

## Solutions

<details>
<summary>1. Audit</summary>

```sh
# the two questions
k auth can-i get secrets -n team-a --as $CI
k auth can-i get secrets -n default --as $CI
```

`yes` in `team-a`, then `no` in `default`. `admin` is a ClusterRole, but `ci-admin` is a RoleBinding: it grants `admin`'s rules in `team-a` only. `admin` covers Secrets.

Who is bound to what, in a namespace:

```sh
# each binding, its role and its subjects
k -n team-a get rolebindings -o wide
```
</details>

<details>
<summary>2. Least privilege</summary>

```sh
# a Role for exactly what ci does, bound to ci
k -n team-a create role ci-deployer --verb get,list,patch --resource deployments
k -n team-a create rolebinding ci-deployer --role ci-deployer --serviceaccount team-a:ci
```

```sh
# then remove the broad binding
k -n team-a delete rolebinding ci-admin
```

A binding's `roleRef` can't be changed: editing `ci-admin` to point at `ci-deployer` is refused with `roleRef: Invalid value: ...: field is immutable`. Create the new binding, then delete the old one.

`rollout restart` reads the Deployment and patches an annotation into its Pod template: `get` and `patch`. `list` is for `k get deployments`.
</details>

<details>
<summary>3. Long-lived token</summary>

```sh
# delete the Secret: its token stops working within 10 seconds
k -n team-a delete secret ci-token
```

Not at once: the API server caches a successful token check for 10 seconds. The `whoami` you ran just before the deletion put the token in that cache, so the same `whoami` right after still answers `ci`.

```sh
# a token for ci that expires in 1 hour, for the CI system
T2=$(k -n team-a create token ci --duration 1h)
k auth whoami $API --token "$T2"
```

Its `whoami` has one more line than the Secret's token: `Extra: authentication.kubernetes.io/credential-id [JTI=...]`. A token from `create token` carries an ID, a Secret's token doesn't.

The new token is stored nowhere in the cluster, so there is no Secret to leak, and it expires on its own. It's bound to the ServiceAccount: deleting `ci` revokes it early.
</details>

<details>
<summary>4. No token where none is needed</summary>

```sh
# no token for Pods running as default, unless their spec asks for one
k -n team-a patch serviceaccount default -p '{"automountServiceAccountToken": false}'
```

```sh
# the token is mounted when a Pod is created: recreate app
k -n team-a delete pod app --now
k -n team-a run app --image curlimages/curl:8.22.0 --command -- sleep 1d
k -n team-a wait --for=condition=Ready pod/app
```

`automountServiceAccountToken` also exists in the Pod spec, and the Pod's value wins over the ServiceAccount's. To set it on one Pod only, generate the YAML with `--dry-run=client -o yaml > app.yaml` and add `automountServiceAccountToken: false` under `spec` (see solution 5). On the ServiceAccount, it covers every Pod that uses it, the ones created later included.

`403` (Forbidden) meant the token was accepted and `default` had no rights yet. One binding added to `default` later, and every Pod in the namespace would have had them.
</details>

<details>
<summary>5. Own ServiceAccount</summary>

```sh
# a ServiceAccount allowed to read Pods only
k -n team-a create serviceaccount pod-reader
k -n team-a create role pod-reader --verb get,list --resource pods
k -n team-a create rolebinding pod-reader --role pod-reader --serviceaccount team-a:pod-reader
```

`kubectl run` has no `--serviceaccount` flag. Write the Pod to a file instead of creating it, then edit the file:

```sh
# the Pod's YAML, not sent to the cluster
k -n team-a run reader --image curlimages/curl:8.22.0 --dry-run=client -o yaml --command -- sleep 1d > reader.yaml
vi reader.yaml
```

Add `serviceAccountName` under `spec`:

```yaml
spec:
  serviceAccountName: pod-reader     # added
  containers:
  - command:
    - sleep
    - 1d
    image: curlimages/curl:8.22.0
    name: reader
```

```sh
# create the Pod from the file
k apply -f reader.yaml
k -n team-a wait --for=condition=Ready pod/reader
```

`--dry-run=client` builds the object without creating it, `-o yaml` prints it. The YAML already holds `namespace: team-a`. It works for every field `run` and `create` have no flag for. In one line, without a file: `--overrides '{"spec":{"serviceAccountName":"pod-reader"}}'`.

`pod-reader` has no `automountServiceAccountToken: false`, so `reader` gets its token.
</details>

<details>
<summary>6. TokenRequest API</summary>

**a. Lifetime and audience**

```sh
# 10 minutes, for vault: the token goes into a variable, not on screen
V=$(k -n team-a create token ci --duration 10m --audience vault)
k auth whoami $API --token "$V"
```

`Unauthorized` (401): the signature is valid, but the token is meant for `vault`, and the API server only accepts tokens meant for itself. Without `--audience`, the token is for the API server.

```sh
# the expiry, without printing the token: -o prints the TokenRequest the API server sends back
k -n team-a create token ci --duration 10m --audience vault -o jsonpath='{.status.expirationTimestamp}{"\n"}'
```

10 minutes is the minimum: `--duration 5m` is refused with `spec.expirationSeconds: Invalid value: 300: may not specify a duration less than 10 minutes`.

The same request by hand: a TokenRequest sent to the `token` subresource of `ci`. The API server sends it back completed with `status.token` and `status.expirationTimestamp`.

```sh
# a TokenRequest for vault, 600 seconds (prints the token)
k create --raw /api/v1/namespaces/team-a/serviceaccounts/ci/token -f - <<'EOF'
{"apiVersion": "authentication.k8s.io/v1", "kind": "TokenRequest", "spec": {"audiences": ["vault"], "expirationSeconds": 600}}
EOF
```

To see that `k create token` makes this same call, raise kubectl's log level:

```sh
# the requests kubectl logs; the token itself goes to /dev/null
k -n team-a create token ci -v 6 2>&1 >/dev/null | grep /token
```

One line: `"Response" verb="POST" url="https://.../api/v1/namespaces/team-a/serviceaccounts/ci/token" status="201 Created"`.

**b. Projected into a Pod**

```sh
# the Pod's YAML, to edit
k -n team-a run vault-client --image curlimages/curl:8.22.0 --dry-run=client -o yaml --command -- sleep 1d > vault-client.yaml
vi vault-client.yaml
```

```yaml
spec:
  serviceAccountName: pod-reader          # added
  automountServiceAccountToken: false     # added: no API token
  containers:
  - command:
    - sleep
    - 1d
    image: curlimages/curl:8.22.0
    name: vault-client
    resources: {}
    volumeMounts:                         # added, down to readOnly
    - name: vault-token
      mountPath: /var/run/secrets/vault
      readOnly: true
  dnsPolicy: ClusterFirst
  restartPolicy: Always
  volumes:                                # added, down to the end
  - name: vault-token
    projected:
      sources:
      - serviceAccountToken:
          path: token
          audience: vault
          expirationSeconds: 600
```

```sh
# create the Pod from the file
k apply -f vault-client.yaml
k -n team-a wait --for=condition=Ready pod/vault-client
```

The kubelet requests the token from the TokenRequest API, writes it to the file, and requests a new one once it is older than 80% of its lifetime (here 8 minutes) or 24 hours. The application must read the file again: a token read once at startup expires. See [Launch a Pod using service account token projection](https://kubernetes.io/docs/tasks/configure-pod-container/configure-service-account/#launch-a-pod-using-service-account-token-projection).

The API token every Pod gets by default works the same way. `reader` has a volume `kube-api-access-...`: a projected `serviceAccountToken` meant for the API server (`expirationSeconds: 3607`), plus the cluster CA (`kube-root-ca.crt`) and the namespace. The API server may extend this injected token up to 1 year: `--service-account-extend-token-expiration`, on by default.

```sh
# reader's default token volume
k -n team-a get pod reader -o yaml | grep -A 20 '^  volumes:'
```

**c. Bound to a Pod**

```sh
# a token for pod-reader, valid as long as the Pod reader exists
R=$(k -n team-a create token pod-reader --bound-object-kind Pod --bound-object-name reader)
k auth whoami $API --token "$R"
```

```sh
# delete the Pod, wait for the API server's token cache, try again
k -n team-a delete pod reader --now
sleep 10
k auth whoami $API --token "$R"
```

`whoami` lists the Pod (`pod-name`, `pod-uid`) and its node (`node-name`, `node-uid`).

The Pod must run as the token's ServiceAccount: a `ci` token bound to `reader` is refused with `cannot bind token for serviceaccount "ci" to pod running with different serviceaccount name.` The tokens the kubelet requests for a Pod are bound to it the same way, so they die with the Pod. `--bound-object-kind` also accepts `Secret` and `Node`.
</details>

<details>
<summary>7. Diagnose</summary>

a. No. `can-i` checks your current namespace, `default`, where `ci` has no Role: `no` is the right answer there. With `-n team-a` it answers `yes`.

b. `get secrets` without a name is a `list`, another verb: the error says `cannot list resource "secrets"`. The Role grants only `get`. Even with `list` added, `resourceNames` only allows it with a field selector naming the object: `--field-selector metadata.name=db`.

c. From [RBAC good practices](https://kubernetes.io/docs/concepts/security/rbac-good-practices/#workload-creation): creating Pods "implicitly grants access to many other resources in that namespace, such as Secrets". `ci` can create a Pod that mounts `db`, or one that runs as any ServiceAccount of `team-a`. `create pods` is worth as much as the namespace's Secrets and ServiceAccounts.

d. No to both. A RoleBinding scopes the ClusterRole to its own namespace, `team-a`. And `view` doesn't include Secrets: reading them would give every ServiceAccount token stored in the namespace. Both of these answer `no`:

```sh
# another namespace, then Secrets
k auth can-i list pods -n default --as $CI
k auth can-i get secrets -n team-a --as $CI
```
</details>

## Gotchas

- **RBAC only adds.** To take a right away, find the binding that grants it, then narrow or delete it:
  ```sh
  # every binding in the cluster, with roles and subjects
  k get rolebindings,clusterrolebindings -A -o wide
  ```
- **`roleRef` can't change.** Create the new binding, then delete the old one (task 2).
- **`can-i` uses your current namespace** (task 7a). A `no` from the wrong namespace looks like a broken Role.
- **A ClusterRole in a RoleBinding stays in that namespace** (task 7d).
- **Tokens are mounted when the Pod is created.** `automountServiceAccountToken` changes need new Pods. The Pod's field wins over the ServiceAccount's.
- **A deleted token works for up to 10 more seconds.** The API server caches successful token checks for 10 seconds, with no flag to change it ([source](https://github.com/kubernetes/kubernetes/blob/release-1.37/pkg/kubeapiserver/options/authentication.go)). Wait before checking a revocation (tasks 3 and 6c).
- **A token is for one audience.** A valid token meant for `vault` gets `401` (Unauthorized) from the API server (task 6a).
- **Projected tokens rotate.** The kubelet writes a new token once the old one is older than 80% of its lifetime: the application must read the file again (task 6b).
- **403 means the token works.** `401` (Unauthorized): the API server rejects the token, it doesn't know who you are. `403` (Forbidden): it knows who you are, and RBAC says no. A token that gets 403 today is still a credential.
- **No flag for a field? Generate, then edit.** `k run ... --dry-run=client -o yaml > pod.yaml`, edit, `k apply -f pod.yaml` (task 5).
- **`create pods` gives the namespace's Secrets and ServiceAccounts** (task 7c).
- **`--token` on top of the admin kubeconfig still runs as admin**: see [Gotchas](../gotchas.md).

## Cleanup

```sh
# the namespace, with its ServiceAccounts, Roles and bindings, and the generated manifests
k delete ns team-a
rm -f reader.yaml vault-client.yaml
```

## References

- [Kubernetes: Using RBAC Authorization](https://kubernetes.io/docs/reference/access-authn-authz/rbac/)
- [Kubernetes: RBAC good practices](https://kubernetes.io/docs/concepts/security/rbac-good-practices/)
- [Kubernetes: Service Accounts](https://kubernetes.io/docs/concepts/security/service-accounts/)
- [Kubernetes: Configure Service Accounts for Pods](https://kubernetes.io/docs/tasks/configure-pod-container/configure-service-account/)
- [Kubernetes: Managing Service Accounts](https://kubernetes.io/docs/reference/access-authn-authz/service-accounts-admin/)
- [kubectl create token](https://kubernetes.io/docs/reference/kubectl/generated/kubectl_create/kubectl_create_token/)
