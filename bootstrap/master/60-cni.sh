#!/usr/bin/env bash
# Installs Calico and points it at the configured pod subnet and node NIC.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
. "$HERE/../lib/common.sh"
load_config
require_node_identity
require_root

[[ "$NODE_ROLE" == "master" ]] || die "this script only runs on the master node"
export KUBECONFIG=/etc/kubernetes/admin.conf

manifest_url="${CALICO_MANIFEST_URL:-https://raw.githubusercontent.com/projectcalico/calico/${CALICO_VERSION}/manifests/calico.yaml}"
manifest=/tmp/calico.yaml

info "downloading Calico $CALICO_VERSION from $manifest_url"
curl -fsSL --retry 3 --retry-delay 2 -o "$manifest" "$manifest_url" ||
  die "could not download the Calico manifest; set CALICO_MANIFEST_URL to a reachable copy"

# The default pool in the manifest is 192.168.0.0/16, which has to match podSubnet.
if grep -q 'value: "192.168.0.0/16"' "$manifest"; then
  sed -i "s#value: \"192.168.0.0/16\"#value: \"${POD_SUBNET}\"#" "$manifest"
  info "Calico IP pool set to $POD_SUBNET"
else
  warn "the default CALICO_IPV4POOL_CIDR value was not found; check the manifest by hand"
fi

# Without an explicit interface Calico can pick the loopback address and
# cross-node traffic fails.
if ! grep -q 'IP_AUTODETECTION_METHOD' "$manifest"; then
  awk -v iface="$NODE_IFACE" '
    { print }
    /- name: CLUSTER_TYPE/ && !done { want = 1; next }
    want && /value:/ && !done {
      match($0, /^[ \t]*/)
      indent = substr($0, 1, RLENGTH)
      print indent "- name: IP_AUTODETECTION_METHOD"
      print indent "  value: \"interface=" iface "\""
      want = 0
      done = 1
    }
  ' "$manifest" >"${manifest}.patched"
  mv "${manifest}.patched" "$manifest"
fi

grep -q "interface=${NODE_IFACE}" "$manifest" ||
  die "could not add IP_AUTODETECTION_METHOD to the Calico manifest"

kubectl apply -f "$manifest"

info "waiting for calico-node"
kubectl -n kube-system rollout status daemonset/calico-node --timeout=300s
kubectl -n kube-system rollout status deployment/calico-kube-controllers --timeout=300s

info "waiting for the control plane node to become Ready"
kubectl wait --for=condition=Ready node --all --timeout=300s || warn "nodes are not Ready yet; check kubectl get pods -n kube-system"

pool_cidr="$(kubectl get ippool default -o jsonpath='{.spec.cidr}' 2>/dev/null || true)"
if [[ "$pool_cidr" == "$POD_SUBNET" ]]; then
  info "Calico IP pool matches podSubnet ($pool_cidr)"
else
  warn "Calico IP pool is '${pool_cidr:-unknown}' but podSubnet is $POD_SUBNET"
fi

info "CNI ready"
