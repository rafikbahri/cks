#!/usr/bin/env bash
# kubectl completion and the `k` alias, as in the official quick reference:
# https://kubernetes.io/docs/reference/kubectl/quick-reference/#kubectl-autocomplete
# Runs as root on every node, for root and the default VM user. Safe to re-run.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
VM_USER="${SUDO_USER:-lima}"

# The doc's prerequisite
if ! dpkg -s bash-completion >/dev/null 2>&1; then
  apt-get update -qq && apt-get install -y -qq bash-completion >/dev/null
fi

# command -v guard: with VMS_ONLY, kubectl is not installed yet
BLOCK='# kubectl autocomplete and alias: https://kubernetes.io/docs/reference/kubectl/quick-reference/
command -v kubectl >/dev/null && source <(kubectl completion bash)
alias k=kubectl
complete -o default -F __start_kubectl k'

for home in /root "$(getent passwd "$VM_USER" | cut -d: -f6)"; do
  grep -qx 'alias k=kubectl' "$home/.bashrc" 2>/dev/null || printf '\n%s\n' "$BLOCK" >> "$home/.bashrc"
  # https://kubernetes.io/docs/tasks/tools/install-kubectl-linux/#enable-shell-autocompletion
  grep -qE '^\s*(\.|source) .*bash_completion' "$home/.bashrc" \
    || echo 'source /usr/share/bash-completion/bash_completion' >> "$home/.bashrc"
done
echo "[$(hostname)] k alias + kubectl completion for root and $VM_USER"
