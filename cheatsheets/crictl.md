# crictl cheatsheet

Commands run as root on a node. crictl talks to the container runtime (containerd) directly, so it works when the API server is down.

## Install

```sh
# from the Mac
limactl shell --workdir / cks-cp sudo bash -s < cluster/install-crictl.sh

# by hand: apt (pkgs.k8s.io repo) or the release tarball
apt-get install -y cri-tools
VER=v1.37.0 ARCH=$(dpkg --print-architecture)
curl -fsSLO "https://github.com/kubernetes-sigs/cri-tools/releases/download/${VER}/crictl-${VER}-linux-${ARCH}.tar.gz"
tar -xzf "crictl-${VER}-linux-${ARCH}.tar.gz" -C /usr/local/bin
```

Point it at containerd, or it probes every known socket and warns:

```sh
cat > /etc/crictl.yaml <<'EOF'
runtime-endpoint: unix:///run/containerd/containerd.sock
image-endpoint: unix:///run/containerd/containerd.sock
EOF
```

## Containers and pods

```sh
crictl ps                                       # running containers
crictl ps -a                                    # include exited / crash-looping
crictl ps -a --name kube-apiserver              # filter by container name
crictl pods                                     # pod sandboxes
crictl pods --namespace kube-system --name etcd
crictl inspect <container-id>                   # full spec: args, mounts, user, security context
crictl inspectp <pod-id>
crictl exec -it <container-id> sh
crictl stats                                    # CPU / memory per container
crictl stop <container-id> && crictl rm <container-id>
```

## Logs

```sh
crictl logs <container-id>
crictl logs --tail 20 -f <container-id>
crictl logs --tail 20 $(crictl ps -a --name kube-apiserver -q | head -1)   # latest apiserver attempt
```

## Images

```sh
crictl images
crictl pull nginx:1.27
crictl rmi <image-id>
crictl rmi --prune                              # remove unused images
```

## Static pod won't start (after editing /etc/kubernetes/manifests/)

```sh
crictl ps -a --name kube-apiserver              # container exists? -> crictl logs <id>
journalctl -u kubelet --since "5 min ago" --no-pager | tail -20   # no container -> kubelet error
tail -n 20 /var/log/pods/kube-system_kube-apiserver-*/kube-apiserver/*.log
```

## Restart a static pod to reload its files

After editing a file the component reads at startup (token CSV, audit policy, admission config, certificates). The kubelet restarts the container from the same manifest. `kubectl delete pod` only deletes the mirror pod and restarts nothing; manifest edits are picked up on save.

```sh
crictl stop $(crictl ps --name kube-apiserver -q)
crictl ps --name kube-apiserver                 # new container ID, ATTEMPT +1
kubectl get --raw /readyz                       # "ok" after a few seconds
```

## Security checks (CKS)

```sh
crictl inspect <id> | jq '.info.runtimeSpec.process.user'          # uid/gid the process runs as
crictl inspect <id> | jq '.info.runtimeSpec.process.capabilities'
crictl inspect <id> | jq '.info.runtimeSpec.linux.seccomp.defaultAction'
crictl inspect <id> | jq -r '.info.runtimeSpec.process.apparmorProfile'
crictl inspect <id> | jq '.status.mounts[] | {hostPath, containerPath, readonly}'
```
