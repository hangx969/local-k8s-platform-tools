#!/usr/bin/env bash
# Node labels, metrics-server and helm on the control plane.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
. "$HERE/../lib/common.sh"
load_config
require_node_identity
require_root

[[ "$NODE_ROLE" == "master" ]] || die "this script only runs on the master node"
export KUBECONFIG=/etc/kubernetes/admin.conf

info "waiting for every node to become Ready"
kubectl wait --for=condition=Ready node --all --timeout=300s || warn "some nodes are not Ready; labels are applied on a best effort basis"

# --------------------------------------------------------------------------
# Role and CubeFS labels. scripts/preflight.py expects the five component
# labels on every node.
# --------------------------------------------------------------------------
while IFS=: read -r name _ip; do
  [[ -n "$name" ]] || continue
  kubectl label node "$name" node-role.kubernetes.io/worker=worker --overwrite >/dev/null 2>&1 ||
    warn "could not label $name as worker"
done < <(worker_nodes)

while IFS=: read -r name _ip; do
  [[ -n "$name" ]] || continue
  for component in master metanode datanode objectnode csi; do
    kubectl label node "$name" "component.cubefs.io/${component}=enabled" --overwrite >/dev/null 2>&1 ||
      warn "could not label $name with component.cubefs.io/${component}"
  done
  info "CubeFS component labels set on $name"
done < <(all_nodes)

# --------------------------------------------------------------------------
# metrics-server
# --------------------------------------------------------------------------
if [[ "${INSTALL_METRICS_SERVER:-true}" == "true" ]]; then
  metrics_url="${METRICS_SERVER_MANIFEST_URL:-https://github.com/kubernetes-sigs/metrics-server/releases/download/${METRICS_SERVER_VERSION}/components.yaml}"
  if curl -fsSL --retry 3 --retry-delay 2 -o /tmp/metrics-server.yaml "$metrics_url"; then
    kubectl apply -f /tmp/metrics-server.yaml
    # Lab kubelets use self-signed certificates.
    kubectl -n kube-system patch deployment metrics-server --type=json \
      -p '[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]' >/dev/null 2>&1 ||
      warn "could not add --kubelet-insecure-tls to metrics-server"
    kubectl -n kube-system rollout status deployment/metrics-server --timeout=180s ||
      warn "metrics-server is not ready yet"
  else
    warn "could not download metrics-server from $metrics_url; set METRICS_SERVER_MANIFEST_URL or INSTALL_METRICS_SERVER=false"
  fi
fi

# --------------------------------------------------------------------------
# helm
# --------------------------------------------------------------------------
if [[ "${INSTALL_HELM:-true}" == "true" ]]; then
  helm_url="https://get.helm.sh/helm-${HELM_VERSION}-linux-amd64.tar.gz"
  if curl -fsSL --retry 3 --retry-delay 2 -o /tmp/helm.tar.gz "$helm_url"; then
    tar -xzf /tmp/helm.tar.gz -C /tmp
    install -m 0755 /tmp/linux-amd64/helm /usr/local/bin/helm
    rm -rf /tmp/linux-amd64 /tmp/helm.tar.gz
    info "helm installed: $(helm version --short 2>/dev/null || echo unknown)"
  else
    warn "could not download helm from $helm_url; install it by hand if you need it on the master"
  fi
fi

echo
kubectl get nodes -o wide
info "addons done"
