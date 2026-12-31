#!/usr/bin/env bash
# Acceptance checks, run on the master after the bootstrap finishes.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "$HERE/lib/common.sh"
load_config
require_root
export KUBECONFIG=/etc/kubernetes/admin.conf

failures=0
pass() { info "$1"; }
fail() { err "$1"; failures=$((failures + 1)); }

echo "== nodes =="
kubectl get nodes -o wide
not_ready="$(kubectl get nodes --no-headers 2>/dev/null | awk '$2 != "Ready" {print $1}')"
if [[ -z "$not_ready" ]]; then
  pass "every node is Ready"
else
  fail "nodes not Ready: $not_ready"
fi

echo
echo "== kube-system pods =="
kubectl -n kube-system get pods
broken="$(kubectl -n kube-system get pods --no-headers 2>/dev/null |
  awk '$3 != "Running" && $3 != "Completed" {print $1 "(" $3 ")"}')"
if [[ -z "$broken" ]]; then
  pass "all kube-system pods are Running"
else
  fail "pods not running: $broken"
fi

echo
echo "== cluster DNS =="
kubectl delete pod dns-check --ignore-not-found --wait=false >/dev/null 2>&1
if kubectl run dns-check --image=busybox:1.28 --restart=Never --image-pull-policy=IfNotPresent \
  --command -- nslookup kubernetes.default.svc.cluster.local >/dev/null 2>&1; then
  phase=""
  for _ in $(seq 1 30); do
    phase="$(kubectl get pod dns-check -o jsonpath='{.status.phase}' 2>/dev/null || true)"
    [[ "$phase" == "Succeeded" || "$phase" == "Failed" ]] && break
    sleep 3
  done
  if [[ "$phase" == "Succeeded" ]]; then
    pass "in-cluster DNS resolves kubernetes.default.svc.cluster.local"
  else
    fail "the DNS check pod ended in phase '${phase:-unknown}'"
    kubectl logs dns-check 2>/dev/null | sed 's/^/    /'
  fi
  kubectl delete pod dns-check --ignore-not-found --wait=false >/dev/null 2>&1
else
  fail "could not start the DNS check pod"
fi

echo
echo "== metrics-server =="
if kubectl get deployment metrics-server -n kube-system >/dev/null 2>&1; then
  if kubectl top nodes >/dev/null 2>&1; then
    pass "kubectl top works"
  else
    warn "metrics-server is installed but kubectl top is not ready yet"
  fi
else
  info "metrics-server is not installed (INSTALL_METRICS_SERVER=false)"
fi

echo
echo "== CubeFS node labels =="
missing_labels=""
while IFS=: read -r name _ip; do
  [[ -n "$name" ]] || continue
  for component in master metanode datanode objectnode csi; do
    value="$(kubectl get node "$name" -o jsonpath="{.metadata.labels.component\.cubefs\.io/${component}}" 2>/dev/null || true)"
    [[ "$value" == "enabled" ]] || missing_labels="$missing_labels ${name}:${component}"
  done
done < <(all_nodes)
if [[ -z "$missing_labels" ]]; then
  pass "all nodes carry the five component.cubefs.io labels"
else
  fail "missing labels:$missing_labels"
fi

echo
echo "== NFS export =="
if showmount -e localhost 2>/dev/null | grep -q "$NFS_EXPORT_DIR"; then
  pass "$NFS_EXPORT_DIR is exported"
else
  fail "$NFS_EXPORT_DIR is not exported on this node"
fi

echo
if [[ "$failures" -eq 0 ]]; then
  info "all checks passed"
  echo
  echo "Next steps (see the repository README):"
  echo "  1. install Flux: kubectl apply --server-side -f flux/install/flux-system.yaml"
  echo "  2. create the release secrets in the flux-apps namespace"
  echo "  3. start the sync: kubectl apply -k clusters/local/flux-system"
  echo "  4. check the result with scripts/preflight.py"
  exit 0
fi

err "$failures check(s) failed"
exit 1
