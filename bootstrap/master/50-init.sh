#!/usr/bin/env bash
# Renders the kubeadm configuration and initialises the control plane.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
. "$HERE/../lib/common.sh"
# shellcheck source=../lib/kubeadm-config.sh
. "$HERE/../lib/kubeadm-config.sh"
load_config
require_node_identity
require_root

[[ "$NODE_ROLE" == "master" ]] || die "this script only runs on the master node"

if [[ -f /etc/kubernetes/admin.conf && "${FORCE_INIT:-false}" != "true" ]]; then
  info "the control plane is already initialised; set FORCE_INIT=true to redo it"
  kubeadm token create --print-join-command
  exit 0
fi

if [[ -z "${K8S_VERSION:-}" ]]; then
  K8S_VERSION="$(kubeadm version -o short | sed 's/^v//')"
  info "K8S_VERSION not set, using the installed kubeadm version $K8S_VERSION"
fi

mkdir -p /etc/kubernetes
render_kubeadm_config | write_file /etc/kubernetes/kubeadm.yaml

info "pulling the control plane images from $IMAGE_REPO"
kubeadm config images pull --config /etc/kubernetes/kubeadm.yaml

info "running kubeadm init"
kubeadm init --config /etc/kubernetes/kubeadm.yaml --ignore-preflight-errors=SystemVerification

mkdir -p "$HOME/.kube"
install -m 0600 /etc/kubernetes/admin.conf "$HOME/.kube/config"
info "kubeconfig written to $HOME/.kube/config"

echo
info "join command for the workers:"
kubeadm token create --print-join-command | sed 's/^/    /'
