#!/usr/bin/env bash
# Installs kubeadm, kubelet and kubectl from the pinned minor version repository.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
. "$HERE/../lib/common.sh"
load_config
require_node_identity
require_root
detect_os

repo_base="${K8S_REPO_BASE%/}/"

write_file /etc/yum.repos.d/kubernetes.repo <<EOF
[kubernetes]
name=Kubernetes
baseurl=${repo_base}
enabled=1
gpgcheck=1
gpgkey=${repo_base}repodata/repomd.xml.key
EOF

dnf clean all >/dev/null
dnf makecache >/dev/null
dnf install -y kubelet kubeadm kubectl cri-tools

systemctl enable kubelet
info "kubelet enabled (it stays inactive until kubeadm runs)"

write_file /etc/crictl.yaml <<'EOF'
runtime-endpoint: unix:///run/containerd/containerd.sock
image-endpoint: unix:///run/containerd/containerd.sock
timeout: 10
debug: false
EOF

installed="$(kubeadm version -o short)"
info "kubeadm $installed installed"

if [[ -n "${K8S_VERSION:-}" ]]; then
  wanted="${K8S_VERSION#v}"
  have="${installed#v}"
  if [[ "$wanted" != "$have" ]]; then
    die "K8S_VERSION=$K8S_VERSION but the repository installed $installed; align them or clear K8S_VERSION"
  fi
fi

info "Kubernetes packages ready on $NODE_NAME"
