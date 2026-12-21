#!/usr/bin/env bash
# Joins a worker to the cluster with the command produced on the master.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
. "$HERE/../lib/common.sh"
load_config
require_node_identity
require_root

[[ "$NODE_ROLE" == "worker" ]] || die "this script only runs on a worker node"

if [[ -f /etc/kubernetes/kubelet.conf && "${FORCE_JOIN:-false}" != "true" ]]; then
  info "$NODE_NAME is already part of the cluster; set FORCE_JOIN=true to rejoin"
  exit 0
fi

join_cmd="${JOIN_CMD:-}"
if [[ -z "$join_cmd" && -n "${JOIN_CMD_FILE:-}" ]]; then
  [[ -r "$JOIN_CMD_FILE" ]] || die "$JOIN_CMD_FILE is not readable"
  join_cmd="$(cat "$JOIN_CMD_FILE")"
fi
[[ -n "$join_cmd" ]] || die "JOIN_CMD or JOIN_CMD_FILE is not set; run this through bootstrap.sh join"

info "joining $NODE_NAME to $MASTER_IP"
bash -c "$join_cmd --ignore-preflight-errors=SystemVerification"
info "$NODE_NAME joined"
