#!/usr/bin/env bash
# Regenerates the SSH known_hosts file used by CI for the hosts Ansible manages
# from the Kubernetes-executor runner. The file lives in the private secrets
# repo and is linked in through link-private-files.sh.
#
# CI targets the groups in HOMELAB_ANSIBLE_CD_LIMIT (server, nodes, and
# kubernetes). Keep the section list below in sync if that limit changes.
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
repo_root="$(cd -- "$script_dir/.." && pwd -P)"

usage() {
  cat <<'USAGE'
Usage: scripts/update-known-hosts.sh [inventory]

Scans the ansible_host addresses of the server, nodes, and kubernetes groups
and writes ansible_nodes/known_hosts in the private secrets repo. The private
repo is taken from HOMELAB_SECRETS_DIR, then ../private/secrets, then
$HOME/git/private/secrets.

Options:
  -h, --help   Show this help.
USAGE
}

if (($# > 1)); then
  usage >&2
  exit 2
fi

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi

choose_default_secrets_dir() {
  local candidate
  for candidate in \
    "$HOME/git/private/secrets" \
    "$repo_root/../private/secrets"; do
    if [[ -d "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done

  printf '%s\n' "$HOME/git/private/secrets"
}

secrets_dir="${HOMELAB_SECRETS_DIR:-$(choose_default_secrets_dir)}"
inventory="${1:-$repo_root/inventory/hosts}"
target="$secrets_dir/ansible_nodes/known_hosts"

if [[ ! -f "$inventory" ]]; then
  echo "ERROR: inventory not found: $inventory" >&2
  exit 1
fi

mapfile -t hosts < <(
  awk '
    /^\[/ {
      section = $0
      gsub(/^\[|\]$/, "", section)
      sub(/:.*/, "", section)
      wanted = (section == "server" || section == "nodes" ||
                section == "kubernetes_control" ||
                section == "kubernetes_workers")
      next
    }
    wanted && $1 !~ /^#/ && $1 != "" {
      for (i = 1; i <= NF; i++) {
        if ($i ~ /^ansible_host=/) {
          sub(/^ansible_host=/, "", $i)
          print $i
        }
      }
    }
  ' "$inventory" | sort -u
)

if ((${#hosts[@]} == 0)); then
  echo "ERROR: no ansible_host entries found in $inventory" >&2
  exit 1
fi

tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT

failed=()
for host in "${hosts[@]}"; do
  keys="$(ssh-keyscan -T 5 -p 22 "$host" 2>/dev/null | grep -v '^#' || true)"
  if [[ -z "$keys" ]]; then
    echo "WARN: no SSH host keys returned by $host" >&2
    failed+=("$host")
    continue
  fi
  printf '%s\n' "$keys" >> "$tmp"
done

if [[ ! -s "$tmp" ]]; then
  echo "ERROR: no host keys scanned; $target was not changed" >&2
  exit 1
fi

if ((${#failed[@]} > 0)); then
  echo "ERROR: incomplete known_hosts; rerun when these hosts are reachable:" >&2
  printf '  %s\n' "${failed[@]}" >&2
  echo "$target was not changed" >&2
  exit 1
fi

mkdir -p "$(dirname -- "$target")"
LC_ALL=C sort -u "$tmp" > "$target"
chmod 600 "$target"

echo "Wrote $(wc -l < "$target") host key lines to $target"
