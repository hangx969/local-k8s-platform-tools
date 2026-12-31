#!/usr/bin/env bash
# Driver: runs the bootstrap stages on the nodes over ssh.
#
#   ./bootstrap.sh all --config cluster.env
#
# Everything the nodes need is copied to /tmp/lkpt-bootstrap on each node, so
# the node scripts can also be run by hand when something goes wrong.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
. "$HERE/lib/common.sh"

CONFIG="$HERE/cluster.env"
DRY_RUN=false
FORCE=false
STAGE=""
REMOTE_DIR=/tmp/lkpt-bootstrap

usage() {
  cat <<'EOF'
Usage: bootstrap.sh <stage> [options]

Stages:
  check       report whether every node is ready
  os          OS baseline on all nodes
  runtime     containerd on all nodes
  k8s         kubeadm, kubelet and kubectl on all nodes
  nfs         NFS client on all nodes, server and export on the master
  init        kubeadm init on the master
  cni         Calico on the master
  join        join the workers
  addons      labels, metrics-server and helm on the master
  verify      acceptance checks on the master
  all         every stage above, in order
  kubeconfig  copy the admin kubeconfig to bootstrap/out/
  destroy     kubeadm reset on all nodes

Options:
  --config FILE   configuration file (default: bootstrap/cluster.env)
  --dry-run       print the ssh commands instead of running them
  --force         skip the confirmation prompt (destroy)
  -h, --help      show this text
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --config)
      CONFIG="${2:?--config needs a path}"
      shift 2
      ;;
    --dry-run) DRY_RUN=true; shift ;;
    --force) FORCE=true; shift ;;
    -h | --help) usage; exit 0 ;;
    -*) die "unknown option $1" ;;
    *)
      [[ -z "$STAGE" ]] || die "only one stage can be given"
      STAGE="$1"
      shift
      ;;
  esac
done

if [[ -z "$STAGE" ]]; then
  usage
  exit 1
fi

have ssh || die "ssh is required"
have tar || die "tar is required"

load_config "$CONFIG"

SSH_OPTS=(-o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 -p "$SSH_PORT")
if [[ -n "${SSH_KEY:-}" ]]; then
  SSH_OPTS+=(-i "$SSH_KEY")
fi

# No associative arrays or mapfile: macOS ships bash 3.2, which has neither.
SYNCED=" "
WORKER_LIST=()
while IFS= read -r entry; do
  WORKER_LIST+=("$entry")
done < <(worker_nodes)

# --------------------------------------------------------------------------
# Remote helpers
# --------------------------------------------------------------------------
sync_node() {
  local ip="$1"
  if [[ "$SYNCED" == *" $ip "* ]]; then
    return 0
  fi
  SYNCED="${SYNCED}${ip} "
  local remote="mkdir -p ${REMOTE_DIR} && tar -xf - -C ${REMOTE_DIR}"
  local config_cmd="cat > ${REMOTE_DIR}/cluster.env"
  if $DRY_RUN; then
    printf '+ tar -cf - --exclude=./out -C %s . | ssh %s "%s"\n' "$HERE" "$ip" "$remote"
    printf '+ ssh %s "%s" < %s\n' "$ip" "$config_cmd" "$CONFIG"
    return 0
  fi
  log "copying the bootstrap scripts to $ip"
  ssh "${SSH_OPTS[@]}" "${SSH_USER}@${ip}" "$remote" < <(tar -cf - --exclude=./out -C "$HERE" .)
  # The node scripts read cluster.env next to them, so the --config file always
  # has to land there, whatever it is called on this side.
  ssh "${SSH_OPTS[@]}" "${SSH_USER}@${ip}" "$config_cmd" <"$CONFIG"
}

# run_on <name> <ip> <role> <script> [ENV=VALUE ...]
run_on() {
  local name="$1" ip="$2" role="$3" script="$4"
  shift 4
  sync_node "$ip"

  local envs="NODE_NAME=${name} NODE_IP=${ip} NODE_ROLE=${role}"
  local extra
  for extra in "$@"; do
    envs="${envs} ${extra}"
  done

  local prefix=""
  if [[ -n "${REMOTE_SUDO:-}" ]]; then
    prefix="${REMOTE_SUDO} "
  fi
  local cmd="cd ${REMOTE_DIR} && ${prefix}env ${envs} bash ${script}"

  log "==> ${name} (${ip}) ${script}"
  if $DRY_RUN; then
    printf '+ ssh %s %s\n' "$ip" "$cmd"
    return 0
  fi
  ssh -n "${SSH_OPTS[@]}" "${SSH_USER}@${ip}" "$cmd"
}

run_all() {
  local script="$1"
  shift
  run_on "$MASTER_NAME" "$MASTER_IP" master "$script" "$@"
  local entry name ip
  for entry in ${WORKER_LIST[@]+"${WORKER_LIST[@]}"}; do
    name="${entry%%:*}"
    ip="${entry##*:}"
    [[ -n "$name" ]] || continue
    run_on "$name" "$ip" worker "$script" "$@"
  done
}

run_master() {
  local script="$1"
  shift
  run_on "$MASTER_NAME" "$MASTER_IP" master "$script" "$@"
}

fetch_join_command() {
  local cmd="kubeadm token create --print-join-command"
  if [[ -n "${REMOTE_SUDO:-}" ]]; then
    cmd="${REMOTE_SUDO} ${cmd}"
  fi
  if $DRY_RUN; then
    printf '+ ssh %s %s\n' "$MASTER_IP" "$cmd" >&2
    echo "kubeadm join ${MASTER_IP}:6443 --token DRY-RUN --discovery-token-ca-cert-hash sha256:DRY-RUN"
    return 0
  fi
  ssh -n "${SSH_OPTS[@]}" "${SSH_USER}@${MASTER_IP}" "$cmd" | tr -d '\r' | tail -n 1
}

# --------------------------------------------------------------------------
# Stages
# --------------------------------------------------------------------------
stage_check()   { run_all node/00-check.sh; }
stage_os()      { run_all node/10-os.sh; }
stage_runtime() { run_all node/20-containerd.sh; }
stage_k8s()     { run_all node/30-kubeadm.sh; }
stage_nfs()     { run_all node/40-nfs.sh; }
stage_init()    { run_master master/50-init.sh; }
stage_cni()     { run_master master/60-cni.sh; }
stage_addons()  { run_master master/70-addons.sh; }
stage_verify()  { run_master verify.sh; }

stage_join() {
  local join_cmd entry name ip
  join_cmd="$(fetch_join_command)"
  [[ -n "$join_cmd" ]] || die "could not get the join command from $MASTER_IP"

  for entry in ${WORKER_LIST[@]+"${WORKER_LIST[@]}"}; do
    name="${entry%%:*}"
    ip="${entry##*:}"
    [[ -n "$name" ]] || continue
    sync_node "$ip"
    if $DRY_RUN; then
      printf '+ ssh %s "cat > %s/join-command.sh" <<< %s\n' "$ip" "$REMOTE_DIR" "$join_cmd"
    else
      printf '%s\n' "$join_cmd" |
        ssh "${SSH_OPTS[@]}" "${SSH_USER}@${ip}" "cat > ${REMOTE_DIR}/join-command.sh"
    fi
    run_on "$name" "$ip" worker worker/90-join.sh "JOIN_CMD_FILE=${REMOTE_DIR}/join-command.sh"
  done
}

stage_kubeconfig() {
  local cmd="cat /etc/kubernetes/admin.conf"
  if [[ -n "${REMOTE_SUDO:-}" ]]; then
    cmd="${REMOTE_SUDO} ${cmd}"
  fi
  mkdir -p "$HERE/out"
  if $DRY_RUN; then
    printf '+ ssh %s %s > %s/out/kubeconfig\n' "$MASTER_IP" "$cmd" "$HERE"
    return 0
  fi
  ssh -n "${SSH_OPTS[@]}" "${SSH_USER}@${MASTER_IP}" "$cmd" >"$HERE/out/kubeconfig"
  chmod 600 "$HERE/out/kubeconfig" 2>/dev/null || true
  info "wrote $HERE/out/kubeconfig"
}

stage_destroy() {
  if ! $FORCE && ! $DRY_RUN; then
    read -r -p "Reset every node? Type yes to continue: " answer
    [[ "$answer" == "yes" ]] || die "aborted"
  fi
  run_all node/99-destroy.sh "PURGE_CONTAINERD=${PURGE_CONTAINERD:-false}"
}

stage_all() {
  stage_check
  stage_os
  stage_runtime
  stage_k8s
  stage_nfs
  stage_init
  stage_cni
  stage_join
  stage_addons
  stage_verify
}

# --------------------------------------------------------------------------
# Main
# --------------------------------------------------------------------------
echo "bootstrap stage : $STAGE"
echo "master          : ${MASTER_NAME} (${MASTER_IP})"
echo "workers         : ${WORKERS}"
echo "kubernetes      : ${K8S_MINOR} (${K8S_VERSION:-installed kubeadm})"
echo "pod / service   : ${POD_SUBNET} / ${SERVICE_SUBNET}"
if $DRY_RUN; then
  echo "mode            : dry run, nothing is executed"
fi
echo

case "$STAGE" in
  check) stage_check ;;
  os) stage_os ;;
  runtime) stage_runtime ;;
  k8s) stage_k8s ;;
  nfs) stage_nfs ;;
  init) stage_init ;;
  cni) stage_cni ;;
  join) stage_join ;;
  addons) stage_addons ;;
  verify) stage_verify ;;
  all) stage_all ;;
  kubeconfig) stage_kubeconfig ;;
  destroy) stage_destroy ;;
  *) die "unknown stage '$STAGE'; run bootstrap.sh --help" ;;
esac

echo
info "stage '$STAGE' finished"
