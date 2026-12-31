#!/usr/bin/env bash
# NFS client on every node; the master also runs the server and exports the
# directory. The components Flux deploys do not use it.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
. "$HERE/../lib/common.sh"
load_config
require_node_identity
require_root

dnf install -y nfs-utils
systemctl enable --now rpcbind
info "nfs-utils and rpcbind ready on $NODE_NAME"

if [[ "$NODE_ROLE" == "master" ]]; then
  systemctl enable --now nfs-server
  mkdir -p "$NFS_EXPORT_DIR"
  ensure_line /etc/exports "${NFS_EXPORT_DIR} ${NFS_EXPORT_CLIENT}(rw,no_root_squash,sync)"
  exportfs -arv
  if showmount -e localhost >/dev/null 2>&1; then
    info "export visible on $NODE_NAME:"
    showmount -e localhost | sed 's/^/    /'
  else
    warn "showmount could not list the export; check nfs-server status"
  fi
else
  if showmount -e "$MASTER_IP" >/dev/null 2>&1; then
    info "$NODE_NAME can reach the export on $MASTER_IP"
  else
    warn "$NODE_NAME cannot list the export on $MASTER_IP yet; run this stage on the master first"
  fi
fi
