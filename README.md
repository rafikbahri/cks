# CKS Prep

Docs, manifests and scripts for the [Certified Kubernetes Security Specialist (CKS)](https://training.linuxfoundation.org/certification/certified-kubernetes-security-specialist/) exam.

## Curriculum coverage

Competencies copied from the [CKS curriculum v1.37](https://github.com/cncf/curriculum/blob/master/CKS_Curriculum.pdf). The status comes from each practice's own status line:

- **Done**: every check run on the lab, on that date.
- **Partly**: some checks run on the lab. The practice lists the others.
- **Draft**: in an open pull request, not merged yet.
- **Not started**: no practice yet.

### Cluster Setup (15%)

| Competency | Practice | Status |
|---|---|---|
| Use Network security policies to restrict cluster level access | [NetworkPolicies](practice/cluster-setup/network-policies.md) | Done, 2026-12-01 |
| Use CIS benchmark to review the security configuration of Kubernetes components (etcd, kubelet, kubedns, kubeapi) | [CIS benchmark, PR #17](https://github.com/rafikbahri/cks/pull/17), [TLS between the API server and the kubelets](practice/cluster-setup/tls.md) | Draft: the scans are run, not the break step and the fixes. `tls.md` has no lab status |
| Properly set up Ingress objects with TLS | [Traefik](practice/cluster-setup/ingress-tls.md), [ingress-nginx](practice/cluster-setup/ingress-nginx-tls.md) | Done, 2026-11-30 |
| Protect node metadata and endpoints | Kubelet API: [CIS benchmark, PR #17](https://github.com/rafikbahri/cks/pull/17), task 4 | Draft. Cloud instance metadata: not covered |
| Verify platform binaries before deploying | Checksums: [CIS benchmark, PR #17](https://github.com/rafikbahri/cks/pull/17), task 6 | Draft |

### Cluster Hardening (15%)

| Competency | Practice | Status |
|---|---|---|
| Use Role Based Access Controls to minimize exposure | [RBAC and ServiceAccounts](practice/cluster-hardening/rbac-serviceaccounts.md) | Done, 2026-12-08 |
| Exercise caution in using service accounts e.g. disable defaults, minimize permissions on newly created ones | [RBAC and ServiceAccounts](practice/cluster-hardening/rbac-serviceaccounts.md) | Done, 2026-12-08 |
| Restrict access to Kubernetes API | [API access](practice/cluster-hardening/api-access.md) | Partly, 2026-12-08. Not run yet: the setup's debug binding, tasks 3 and 5, and 6d |
| Upgrade Kubernetes to avoid vulnerabilities | none | Not started |

### System Hardening (10%)

| Competency | Practice | Status |
|---|---|---|
| Minimize host OS footprint (reduce attack surface) | none | Not started |
| Using least-privilege identity and access management | none | Not started |
| Minimize external access to the network | none | Not started |
| Appropriately use kernel hardening tools such as AppArmor, seccomp | [AppArmor and seccomp](practice/system-hardening/apparmor-seccomp.md) | Done, 2026-12-14 |

### Minimize Microservice Vulnerabilities (20%)

| Competency | Practice | Status |
|---|---|---|
| Use appropriate pod security standards | [Pod Security](practice/microservice-vulnerabilities/pod-security.md) | Done, 2026-12-13 |
| Manage kubernetes secrets | [Secrets](practice/microservice-vulnerabilities/secrets.md) | Done, 2026-12-13 |
| Understand and implement isolation techniques (multi-tenancy, sandboxed containers, etc.) | none | Not started |
| Implement Pod-to-Pod encryption (Cilium, Istio) | none | Not started |

### Supply Chain Security (20%)

| Competency | Practice | Status |
|---|---|---|
| Minimize base image footprint | none | Not started |
| Understand your supply chain (e.g. SBOM, CI/CD, artifact repositories) | none | Not started |
| Secure your supply chain (permitted registries, sign and validate artifacts, etc.) | none | Not started |
| Perform static analysis of user workloads and container images (e.g. Kubesec, KubeLinter) | none | Not started |

### Monitoring, Logging and Runtime Security (20%)

| Competency | Practice | Status |
|---|---|---|
| Perform behavioral analytics to detect malicious activities | none | Not started |
| Detect threats within physical infrastructure, apps, networks, data, users and workloads | none | Not started |
| Investigate and identify phases of attack and bad actors within the environment | none | Not started |
| Ensure immutability of containers at runtime | none | Not started |
| Use Kubernetes audit logs to monitor access | [Audit logs](practice/runtime-security/audit-logs.md) | Done, 2026-12-14 |

## Cheatsheets

- [Useful tips](cheatsheets/main.md)
- [kubeadm](cheatsheets/kubeadm.md)
- [Use the Kubernetes docs](cheatsheets/use-k8s-docs.md)

## Official references

- [Kubernetes docs](https://kubernetes.io/docs/)
- [CKS curriculum](https://github.com/cncf/curriculum)
- [Resources allowed during the exam](https://docs.linuxfoundation.org/tc-docs/certification/certification-resources-allowed)
- [Cilium](https://docs.cilium.io/)
- [Istio](https://istio.io/latest/docs/)
- [Falco](https://falco.org/docs/)
- [AppArmor](https://apparmor.net/) · [K8s AppArmor tutorial](https://kubernetes.io/docs/tutorials/security/apparmor/)
- [Seccomp (K8s tutorial)](https://kubernetes.io/docs/tutorials/security/seccomp/)
- [Trivy](https://trivy.dev/)
- [kube-bench (CIS benchmark)](https://github.com/aquasecurity/kube-bench)
- [gVisor](https://gvisor.dev/docs/)
- [etcd](https://etcd.io/docs/)
