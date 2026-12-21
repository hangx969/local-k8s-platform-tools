#!/usr/bin/env bash
# Removes the Kubernetes state from a node so the bootstrap can start over.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
. "$HERE/../lib/common.sh"
require_root

if have kubeadm; then
  kubeadm reset -f || warn "kubeadm reset reported an error"
else
  info "kubeadm is not installed, skipping the reset"
fi

rm -rf /etc/kubernetes /var/lib/etcd /var/lib/kubelet /etc/cni /opt/cni "$HOME/.kube"
systemctl daemon-reload || true
systemctl restart containerd 2>/dev/null || true

if [[ "${PURGE_CONTAINERD:-false}" == "true" ]]; then
  systemctl stop containerd 2>/dev/null || true
  rm -rf /var/lib/containerd
  systemctl start containerd 2>/dev/null || true
  info "containerd data removed"
fi

info "node cleaned; the OS baseline, containerd and packages are left in place"
