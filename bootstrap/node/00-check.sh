#!/usr/bin/env bash
# Reports whether a node is ready for the bootstrap. Run before anything else.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
. "$HERE/../lib/common.sh"
load_config

failures=0

echo "node      : $(hostname)  (name=${NODE_NAME:-unset} ip=${NODE_IP:-unset} role=${NODE_ROLE:-unset})"
# shellcheck disable=SC1091
. /etc/os-release
echo "os        : ${PRETTY_NAME:-unknown}"
echo "kernel    : $(uname -r)"
echo "cpu / mem : $(nproc) cores, $(awk '/^MemTotal/ {printf "%.1f GiB", $2/1024/1024}' /proc/meminfo)"
echo "disk /    : $(df -h / | awk 'NR==2 {print $4 " free of " $2}')"

if detect_os >/dev/null 2>&1; then
  echo "os check  : supported"
else
  err "unsupported OS; this version targets Rocky Linux 9 and 10"
  failures=$((failures + 1))
fi

swap_entries="$(swapon --show 2>/dev/null | wc -l)"
if [[ "$swap_entries" -eq 0 ]]; then
  echo "swap      : off"
else
  warn "swap is still active; the os stage turns it off"
fi

if systemctl is-active chronyd >/dev/null 2>&1; then
  echo "chrony    : active"
else
  warn "chronyd is not running; the os stage enables it"
fi

registry_host="${IMAGE_REPO%%/*}"
if getent hosts "$registry_host" >/dev/null 2>&1; then
  echo "dns       : resolves $registry_host"
else
  err "cannot resolve $registry_host; image pulls will fail"
  failures=$((failures + 1))
fi

first_ns="$(awk '/^nameserver/ {print $2; exit}' /etc/resolv.conf)"
echo "resolver  : first nameserver ${first_ns:-none}"
if [[ "$first_ns" =~ ^(192\.168\.|10\.|172\.(1[6-9]|2[0-9]|3[01])\.) ]]; then
  warn "the first nameserver is a private address; containerd stops at the first nameserver, so put a public DNS first"
fi

# Calico picks its BGP source address from this interface, so a wrong name only
# shows up much later as broken cross-node traffic.
if [[ -z "${NODE_IFACE:-}" ]]; then
  err "NODE_IFACE is not set; the cni stage needs it"
  failures=$((failures + 1))
elif ip link show "$NODE_IFACE" >/dev/null 2>&1; then
  iface_addrs="$(ip -4 -o addr show dev "$NODE_IFACE" | awk '{print $4}' | tr '\n' ' ')"
  echo "iface     : $NODE_IFACE ${iface_addrs:-(no IPv4 address)}"
  if [[ -n "${NODE_IP:-}" && -n "$iface_addrs" ]] && ! printf '%s' "$iface_addrs" | grep -qF "${NODE_IP}/"; then
    warn "$NODE_IP is not assigned to $NODE_IFACE; Calico may bind to the wrong interface"
  fi
else
  err "interface $NODE_IFACE does not exist; check NODE_IFACE with 'ip addr'"
  failures=$((failures + 1))
fi

version_of() {
  case "$1" in
    containerd) containerd --version 2>/dev/null | head -1 ;;
    kubeadm) kubeadm version -o short 2>/dev/null ;;
    kubectl) kubectl version --client -o yaml 2>/dev/null | awk '/gitVersion/ {print $2; exit}' ;;
    helm) helm version --short 2>/dev/null ;;
  esac
}

for binary in containerd kubeadm kubectl helm; do
  if have "$binary"; then
    echo "$binary   : $(version_of "$binary" || echo installed)"
  else
    echo "$binary   : not installed"
  fi
done

if [[ "$failures" -gt 0 ]]; then
  err "$failures blocking problem(s) found"
  exit 1
fi
info "node looks ready"
