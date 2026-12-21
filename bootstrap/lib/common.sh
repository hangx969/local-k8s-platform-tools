#!/usr/bin/env bash
# Shared helpers for the bootstrap scripts. Sourced, never executed directly.

BOOTSTRAP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

log()  { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*"; }
info() { printf '\033[32m[INFO ]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[WARN ]\033[0m %s\n' "$*" >&2; }
err()  { printf '\033[31m[ERROR]\033[0m %s\n' "$*" >&2; }
die()  { err "$*"; exit 1; }

require_root() {
  [[ "$(id -u)" -eq 0 ]] || die "run as root or through sudo"
}

have() {
  command -v "$1" >/dev/null 2>&1
}

# write_file <path> <<'EOF' ... EOF
# Overwrites only when the content differs and keeps one .bak of the previous version.
write_file() {
  local path="$1" tmp
  tmp="$(mktemp)"
  cat >"$tmp"
  if [[ -f "$path" ]] && cmp -s "$tmp" "$path"; then
    rm -f "$tmp"
    info "$path is already up to date"
    return 0
  fi
  if [[ -f "$path" ]]; then
    cp -p "$path" "${path}.bak"
  fi
  install -D -m 0644 "$tmp" "$path"
  rm -f "$tmp"
  info "wrote $path"
}

# ensure_line <file> <line>
ensure_line() {
  local file="$1" line="$2"
  if [[ ! -f "$file" ]] || ! grep -qxF -- "$line" "$file"; then
    printf '%s\n' "$line" >>"$file"
    info "added to $file: $line"
  fi
}

load_config() {
  local env_file="${1:-$BOOTSTRAP_DIR/cluster.env}"
  [[ -r "$env_file" ]] || die "$env_file not found; copy cluster.env.example and edit it"
  # shellcheck disable=SC1090
  . "$env_file"
}

require_node_identity() {
  [[ -n "${NODE_NAME:-}" ]] || die "NODE_NAME is not set"
  [[ -n "${NODE_IP:-}" ]]   || die "NODE_IP is not set"
  [[ -n "${NODE_ROLE:-}" ]] || die "NODE_ROLE is not set (master or worker)"
}

detect_os() {
  [[ -r /etc/os-release ]] || die "/etc/os-release is missing"
  # shellcheck disable=SC1091
  . /etc/os-release
  OS_ID="${ID:-unknown}"
  OS_MAJOR="${VERSION_ID%%.*}"
  OS_PRETTY="${PRETTY_NAME:-$OS_ID $OS_MAJOR}"
  if [[ "$OS_ID" != "rocky" || ( "$OS_MAJOR" != "9" && "$OS_MAJOR" != "10" ) ]]; then
    if [[ "${ALLOW_OTHER_OS:-false}" == "true" ]]; then
      warn "$OS_PRETTY is not Rocky Linux 9 or 10; continuing because ALLOW_OTHER_OS=true"
    else
      die "$OS_PRETTY is not supported; this version targets Rocky Linux 9 and 10"
    fi
  fi
  info "detected $OS_PRETTY"
}

# all_nodes prints "name:ip" pairs, one per line, master first.
all_nodes() {
  printf '%s:%s\n' "$MASTER_NAME" "$MASTER_IP"
  local entry
  for entry in $WORKERS; do
    printf '%s\n' "$entry"
  done
}

worker_nodes() {
  local entry
  for entry in $WORKERS; do
    printf '%s\n' "$entry"
  done
}
