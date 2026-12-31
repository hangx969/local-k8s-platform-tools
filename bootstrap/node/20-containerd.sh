#!/usr/bin/env bash
# Installs and configures containerd as the CRI runtime.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
. "$HERE/../lib/common.sh"
load_config
require_node_identity
require_root
detect_os

# --------------------------------------------------------------------------
# Repository. Rocky 10 needs the rhel path, Rocky 9 the centos path.
# --------------------------------------------------------------------------
case "$OS_MAJOR" in
  10) docker_repo_path="rhel" ;;
  9) docker_repo_path="centos" ;;
  *) die "no Docker CE repository path for $OS_PRETTY" ;;
esac

if dnf repolist 2>/dev/null | grep -q '^docker-ce-stable'; then
  info "Docker CE repository already configured"
else
  yum-config-manager --add-repo "${DOCKER_REPO_BASE}/${docker_repo_path}/docker-ce.repo"
fi
dnf makecache >/dev/null
dnf install -y containerd.io

# --------------------------------------------------------------------------
# Configuration
# --------------------------------------------------------------------------
mkdir -p /etc/containerd
containerd config default >/etc/containerd/config.toml.new

sed -i 's#SystemdCgroup = false#SystemdCgroup = true#' /etc/containerd/config.toml.new
sed -i "s#registry.k8s.io/pause#${PAUSE_IMAGE_REGISTRY}/pause#" /etc/containerd/config.toml.new
# containerd 1.x writes config_path = "", 2.x writes config_path = ''
sed -i -E "s#^([[:space:]]*config_path = )(\"\"|'')#\1\"/etc/containerd/certs.d\"#" /etc/containerd/config.toml.new

grep -q 'SystemdCgroup = true' /etc/containerd/config.toml.new ||
  die "could not enable SystemdCgroup in the containerd configuration"
grep -q 'config_path = "/etc/containerd/certs.d"' /etc/containerd/config.toml.new ||
  die "could not set config_path in the containerd configuration"
if grep -q 'registry.k8s.io/pause' /etc/containerd/config.toml.new; then
  warn "the sandbox image still points at registry.k8s.io; check PAUSE_IMAGE_REGISTRY"
fi

if [[ -f /etc/containerd/config.toml ]] && cmp -s /etc/containerd/config.toml.new /etc/containerd/config.toml; then
  rm -f /etc/containerd/config.toml.new
  info "/etc/containerd/config.toml is already up to date"
else
  if [[ -f /etc/containerd/config.toml ]]; then
    cp -p /etc/containerd/config.toml /etc/containerd/config.toml.bak
  fi
  install -m 0644 /etc/containerd/config.toml.new /etc/containerd/config.toml
  rm -f /etc/containerd/config.toml.new
  info "wrote /etc/containerd/config.toml"
fi

# --------------------------------------------------------------------------
# Registry mirrors. config_path and the mirrors section are mutually
# exclusive, so every mirror goes into certs.d/<registry>/hosts.toml.
# --------------------------------------------------------------------------
write_file /etc/containerd/certs.d/docker.io/hosts.toml <<'EOF'
server = "https://registry-1.docker.io"

[host."https://docker.m.daocloud.io"]
  capabilities = ["pull", "resolve"]
EOF

write_file /etc/containerd/certs.d/registry.k8s.io/hosts.toml <<'EOF'
server = "https://registry.k8s.io"

[host."https://k8s.m.daocloud.io"]
  capabilities = ["pull", "resolve"]
EOF

write_file /etc/containerd/certs.d/gcr.io/hosts.toml <<'EOF'
server = "https://gcr.io"

[host."https://gcr.m.daocloud.io"]
  capabilities = ["pull", "resolve"]
EOF

write_file /etc/containerd/certs.d/ghcr.io/hosts.toml <<'EOF'
server = "https://ghcr.io"

[host."https://ghcr.m.daocloud.io"]
  capabilities = ["pull", "resolve"]
EOF

write_file /etc/containerd/certs.d/quay.io/hosts.toml <<'EOF'
server = "https://quay.io"

[host."https://quay.m.daocloud.io"]
  capabilities = ["pull", "resolve"]
EOF

write_file /etc/containerd/certs.d/mcr.microsoft.com/hosts.toml <<'EOF'
server = "https://mcr.microsoft.com"

[host."https://mcr.m.daocloud.io"]
  capabilities = ["pull", "resolve"]
EOF

if [[ -n "${PRIVATE_REGISTRY:-}" ]]; then
  if [[ "${PRIVATE_REGISTRY_INSECURE:-true}" == "true" ]]; then
    write_file "/etc/containerd/certs.d/${PRIVATE_REGISTRY}/hosts.toml" <<EOF
server = "https://${PRIVATE_REGISTRY}"

[host."https://${PRIVATE_REGISTRY}"]
  capabilities = ["pull", "resolve", "push"]
  skip_verify = true
EOF
  else
    write_file "/etc/containerd/certs.d/${PRIVATE_REGISTRY}/hosts.toml" <<EOF
server = "https://${PRIVATE_REGISTRY}"

[host."https://${PRIVATE_REGISTRY}"]
  capabilities = ["pull", "resolve", "push"]
EOF
  fi
  info "private registry ${PRIVATE_REGISTRY} configured"
fi

# --------------------------------------------------------------------------
# Start and verify
# --------------------------------------------------------------------------
systemctl daemon-reload
systemctl enable --now containerd
systemctl restart containerd

containerd --version
if ctr plugin ls 2>/dev/null | grep -q 'cri'; then
  info "CRI plugin is loaded"
else
  warn "the CRI plugin was not found in ctr plugin ls; check containerd logs"
fi

info "containerd ready on $NODE_NAME"
