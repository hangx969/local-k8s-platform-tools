#!/usr/bin/env bash
# OS baseline for every node: repositories, packages, hostname, hosts, swap,
# SELinux, firewall, time sync, kernel modules, sysctl, limits and the CubeFS
# data directory.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
. "$HERE/../lib/common.sh"
load_config
require_node_identity
require_root
detect_os

# --------------------------------------------------------------------------
# Package repositories
# --------------------------------------------------------------------------
if [[ "${USE_ALIYUN_MIRROR:-true}" == "true" ]]; then
  if grep -qE '^(mirrorlist=|#?baseurl=https?://dl\.rockylinux\.org)' /etc/yum.repos.d/rocky-*.repo 2>/dev/null; then
    info "switching the Rocky repositories to the Aliyun mirror"
    sed -i.bak \
      -e 's|^mirrorlist=|#mirrorlist=|' \
      -e 's|^#\?baseurl=https\?://dl\.rockylinux\.org/\$contentdir|baseurl=https://mirrors.aliyun.com/rockylinux|' \
      -e 's|^#\?baseurl=https\?://dl\.rockylinux\.org/pub/rocky|baseurl=https://mirrors.aliyun.com/rockylinux|' \
      /etc/yum.repos.d/rocky-*.repo
  else
    info "Rocky repositories already point at a mirror"
  fi
fi
dnf makecache >/dev/null

# --------------------------------------------------------------------------
# Packages
# --------------------------------------------------------------------------
BASE_PACKAGES=(
  curl wget tar jq vim net-tools bash-completion
  chrony nfs-utils ipvsadm ipset conntrack-tools sysstat libseccomp
  yum-utils device-mapper-persistent-data lvm2 bind-utils psmisc
)
# shellcheck disable=SC2086
dnf install -y "${BASE_PACKAGES[@]}" ${EXTRA_PACKAGES:-}

# --------------------------------------------------------------------------
# Hostname and /etc/hosts
# --------------------------------------------------------------------------
current_hostname="$(hostnamectl --static hostname 2>/dev/null || hostname)"
if [[ "$current_hostname" != "$NODE_NAME" ]]; then
  hostnamectl set-hostname "$NODE_NAME"
  info "hostname set to $NODE_NAME"
else
  info "hostname is already $NODE_NAME"
fi

while IFS=: read -r name ip; do
  [[ -n "$name" ]] || continue
  sed -i "/[[:space:]]${name}\$/d" /etc/hosts
  printf '%s\t%s\n' "$ip" "$name" >>/etc/hosts
done < <(all_nodes)
info "/etc/hosts carries $(all_nodes | wc -l) cluster entries"

# --------------------------------------------------------------------------
# Swap
# --------------------------------------------------------------------------
if swapon --show 2>/dev/null | grep -q .; then
  swapoff -a
  info "swap turned off"
else
  info "swap is already off"
fi
sysctl -w vm.swappiness=0 >/dev/null 2>&1 || true
sed -ri '/^[^#]*swap/s@^@#@' /etc/fstab
systemctl daemon-reload || true

# --------------------------------------------------------------------------
# SELinux and firewall
# --------------------------------------------------------------------------
case "${SELINUX_MODE:-disabled}" in
  disabled | permissive)
    setenforce 0 2>/dev/null || true
    sed -i "s/^SELINUX=.*/SELINUX=${SELINUX_MODE}/" /etc/selinux/config
    info "SELinux set to ${SELINUX_MODE} (disabled takes effect after a reboot)"
    ;;
  *)
    warn "unknown SELINUX_MODE=${SELINUX_MODE}, leaving SELinux untouched"
    ;;
esac

if [[ "${DISABLE_FIREWALL:-true}" == "true" ]]; then
  systemctl disable --now firewalld 2>/dev/null || true
  systemctl disable --now dnsmasq 2>/dev/null || true
  info "firewalld and dnsmasq disabled"
fi

# --------------------------------------------------------------------------
# Time sync
# --------------------------------------------------------------------------
systemctl enable --now chronyd
for server in ${NTP_SERVERS:-}; do
  ensure_line /etc/chrony.conf "server ${server} iburst"
done
systemctl restart chronyd
info "chrony configured with: ${NTP_SERVERS:-default servers}"

# --------------------------------------------------------------------------
# Kernel modules and sysctl
# --------------------------------------------------------------------------
write_file /etc/modules-load.d/k8s.conf <<'EOF'
overlay
br_netfilter
EOF

write_file /etc/modules-load.d/ipvs.conf <<'EOF'
br_netfilter
nf_conntrack
ip_vs
ip_vs_lc
ip_vs_wlc
ip_vs_rr
ip_vs_wrr
ip_vs_lblc
ip_vs_lblcr
ip_vs_dh
ip_vs_sh
ip_vs_fo
ip_vs_nq
ip_vs_sed
ip_vs_ftp
ip_tables
ip_set
xt_set
ipt_set
ipt_rpfilter
ipt_REJECT
ipip
EOF

for module in overlay br_netfilter nf_conntrack ip_vs ip_vs_rr ip_vs_wrr ip_vs_lc \
  ip_vs_wlc ip_vs_lblc ip_vs_lblcr ip_vs_dh ip_vs_sh ip_vs_fo ip_vs_nq ip_vs_sed \
  ip_vs_ftp ip_tables ip_set xt_set ipt_set ipt_rpfilter ipt_REJECT ipip; do
  modprobe "$module" 2>/dev/null || warn "kernel module $module is not available"
done
systemctl restart systemd-modules-load.service 2>/dev/null || true

write_file /etc/sysctl.d/k8s.conf <<'EOF'
net.bridge.bridge-nf-call-ip6tables = 1
net.bridge.bridge-nf-call-iptables = 1
net.ipv4.ip_forward = 1
EOF

if [[ "${ENABLE_SYSCTL_TUNING:-false}" == "true" ]]; then
  write_file /etc/sysctl.d/k8s-tuning.conf <<'EOF'
vm.swappiness = 0
vm.overcommit_memory = 1
vm.panic_on_oom = 0
fs.inotify.max_user_instances = 16384
fs.inotify.max_user_watches = 2097152
fs.file-max = 104857600
fs.nr_open = 104857600
net.netfilter.nf_conntrack_max = 4621440
EOF
fi

sysctl --system >/dev/null
info "sysctl applied"

# --------------------------------------------------------------------------
# File descriptor limits
# --------------------------------------------------------------------------
write_file /etc/security/limits.d/99-bootstrap.conf <<'EOF'
* soft nofile 655360
* hard nofile 655360
* soft nproc 655350
* hard nproc 655350
* soft memlock unlimited
* hard memlock unlimited
EOF

# --------------------------------------------------------------------------
# Directories the platform expects
# --------------------------------------------------------------------------
mkdir -p "$CUBEFS_DATA_DIR"
info "CubeFS data directory ready at $CUBEFS_DATA_DIR"

# --------------------------------------------------------------------------
# DNS sanity check. containerd uses the Go resolver, which stops at the first
# nameserver, so a NAT gateway listed first makes external names fail.
# --------------------------------------------------------------------------
registry_host="${IMAGE_REPO%%/*}"
if getent hosts "$registry_host" >/dev/null 2>&1; then
  info "DNS resolves $registry_host"
else
  warn "cannot resolve $registry_host; image pulls will fail until DNS works"
fi

first_ns="$(awk '/^nameserver/ {print $2; exit}' /etc/resolv.conf)"
if [[ "$first_ns" =~ ^(192\.168\.|10\.|172\.(1[6-9]|2[0-9]|3[01])\.) ]]; then
  warn "the first nameserver is $first_ns (a private address). Put a public DNS such as 114.114.114.114 first, otherwise containerd cannot resolve external registries."
fi

info "OS baseline done on $NODE_NAME ($NODE_IP, $NODE_ROLE)"
