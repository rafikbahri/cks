# Practice: Minimize RBAC exposure and ServiceAccount tokens

CKS domain **Cluster Hardening**: "Use Role Based Access Controls to minimize exposure", "Exercise caution in using service accounts e.g. disable defaults, minimize permissions on newly created ones". Find out what a ServiceAccount may do, cut it down to what it needs, replace a token that never expires, and keep tokens out of Pods that don't call the API.

Written on 2026-12-07 for Kubernetes v1.37, from the Kubernetes docs linked below. **Not run on the lab yet.**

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

The check used in tasks 4 and 5, what a Pod's own token may do (200 allowed, 403 denied):

```sh
# list Pods, then Secrets, with the token mounted in app
k -n team-a exec app -- sh -c 'S=/var/run/secrets/kubernetes.io/serviceaccount; for r in pods secrets; do curl -s -o /dev/null -w "$r %{http_code}\n" --cacert $S/ca.crt -H "Authorization: Bearer $(cat $S/token)" https://kubernetes.default.svc/api/v1/namespaces/team-a/$r; done'
```

Before any change: `pods 403`, `secrets 403`.

## Tasks

Do them in order; each has a check. Solutions are at the end.

1. **Audit.** What may `ci` do in `team-a`? May it read Secrets there? And in `default`?
   Check: the full list, then two answers:
   ```sh
   # everything ci may do in team-a
   k auth can-i --list -n team-a --as $CI
   ```

2. **Least privilege.** `ci` only restarts and updates Deployments in `team-a`. Replace `ci-admin` with a Role `ci-deployer`: `get`, `list` and `patch` on Deployments, bound to `ci` by a RoleBinding `ci-deployer`.
   Check: the restart works, the other two are `Forbidden`.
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
   Check, before: the Secret's token belongs to `ci`.
   ```sh
   # whose token is in the Secret?
   T=$(k -n team-a get secret ci-token -o jsonpath='{.data.token}' | base64 -d)
   k auth whoami $API --token "$T"
   ```
   Check, after: the same `whoami` answers `Unauthorized`, and your new token belongs to `ci`.

4. **No token where none is needed.** `app` never calls the API, yet `default`'s token is mounted in it: the check from the setup gets `403`, not `401`, so the API server accepts the token. Make sure Pods running as `default` in `team-a` get no token.
   Check: in a new `app` Pod, the token directory doesn't exist.
   ```sh
   # the token directory in app
   k -n team-a exec app -- ls /var/run/secrets/kubernetes.io/serviceaccount
   ```

5. **Own ServiceAccount.** A Pod `reader` (same image and command as `app`) must list the Pods of `team-a` and nothing else, with its own ServiceAccount `pod-reader`. `default` stays without a token.
   Check: the setup's check, run in `reader` instead of `app`: `pods 200`, `secrets 403`.

6. **Diagnose.** Explain each result:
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

`yes`, then `no`. `admin` is a ClusterRole, but `ci-admin` is a RoleBinding: it grants `admin`'s rules in `team-a` only. `admin` covers Secrets.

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

A binding's `roleRef` can't be changed: editing `ci-admin` to point at `ci-deployer` is refused. Create the new binding, then delete the old one.

`rollout restart` reads the Deployment and patches an annotation into its Pod template: `get` and `patch`. `list` is for `k get deployments`.
</details>

<details>
<summary>3. Long-lived token</summary>

```sh
# delete the Secret: its token stops working
k -n team-a delete secret ci-token
```

```sh
# a token for ci that expires in 1 hour, for the CI system
T2=$(k -n team-a create token ci --duration 1h)
k auth whoami $API --token "$T2"
```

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
```

`automountServiceAccountToken` also exists in the Pod spec, and the Pod's value wins over the ServiceAccount's. On the ServiceAccount, it covers every Pod that uses it, the ones created later included.

`403` meant the token was valid and `default` had no rights yet. One binding added to `default` later, and every Pod in the namespace would have had them.
</details>

<details>
<summary>5. Own ServiceAccount</summary>

```sh
# a ServiceAccount allowed to read Pods only
k -n team-a create serviceaccount pod-reader
k -n team-a create role pod-reader --verb get,list --resource pods
k -n team-a create rolebinding pod-reader --role pod-reader --serviceaccount team-a:pod-reader
```

```sh
# a Pod running as pod-reader: kubectl run has no --serviceaccount flag
k -n team-a run reader --image curlimages/curl:8.22.0 --overrides '{"spec":{"serviceAccountName":"pod-reader"}}' --command -- sleep 1d
```

`pod-reader` has no `automountServiceAccountToken: false`, so `reader` gets its token. Or generate the Pod with `--dry-run=client -o yaml` and add `serviceAccountName: pod-reader` under `spec`.
</details>

<details>
<summary>6. Diagnose</summary>

a. No. `can-i` checks your current namespace, `default`, where `ci` has no Role. Add `-n team-a`.

b. `get secrets` without a name is a `list`, another verb. The Role grants only `get`. Even with `list` added, `resourceNames` only allows it with a field selector naming the object: `--field-selector metadata.name=db`.

c. From [RBAC good practices](https://kubernetes.io/docs/concepts/security/rbac-good-practices/#workload-creation): creating Pods "implicitly grants access to many other resources in that namespace, such as Secrets". `ci` can create a Pod that mounts `db`, or one that runs as any ServiceAccount of `team-a`. `create pods` is worth as much as the namespace's Secrets and ServiceAccounts.

d. No to both. A RoleBinding scopes the ClusterRole to its own namespace, `team-a`. And `view` doesn't include Secrets: reading them would give every ServiceAccount token stored in the namespace.
</details>

## Gotchas

- **RBAC only adds.** To take a right away, find the binding that grants it, then narrow or delete it:
  ```sh
  # every binding in the cluster, with roles and subjects
  k get rolebindings,clusterrolebindings -A -o wide
  ```
- **`roleRef` can't change.** Create the new binding, then delete the old one (task 2).
- **`can-i` uses your current namespace** (task 6a).
- **A ClusterRole in a RoleBinding stays in that namespace** (task 6d).
- **Tokens are mounted when the Pod is created.** `automountServiceAccountToken` changes need new Pods. The Pod's field wins over the ServiceAccount's.
- **403 means the token works.** `401`: the API server rejects the token. `403`: it knows who you are, and the answer is no. A token that gets 403 today is still a credential.
- **`create pods` gives the namespace's Secrets and ServiceAccounts** (task 6c).
- **`--token` on top of the admin kubeconfig still runs as admin**: see [Gotchas](../gotchas.md).

## Cleanup

```sh
# the namespace, with its ServiceAccounts, Roles and bindings
k delete ns team-a
```

## References

- [Kubernetes: Using RBAC Authorization](https://kubernetes.io/docs/reference/access-authn-authz/rbac/)
- [Kubernetes: RBAC good practices](https://kubernetes.io/docs/concepts/security/rbac-good-practices/)
- [Kubernetes: Service Accounts](https://kubernetes.io/docs/concepts/security/service-accounts/)
- [Kubernetes: Configure Service Accounts for Pods](https://kubernetes.io/docs/tasks/configure-pod-container/configure-service-account/)
- [Kubernetes: Managing Service Accounts](https://kubernetes.io/docs/reference/access-authn-authz/service-accounts-admin/)
- [kubectl create token](https://kubernetes.io/docs/reference/kubectl/generated/kubectl_create/kubectl_create_token/)
