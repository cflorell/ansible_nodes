#!/usr/bin/env bash
# Scans the container images pinned in the Docker Compose templates. The
# compose files are the source of truth for what runs on the Docker hosts, so
# the scan covers the deployed tags rather than an unrelated image list.
#
# Trivy JSON reports are written under TRIVY_REPORT_DIR (default
# trivy-image-reports) for the CI artifact. The job fails when an image has a
# fixable HIGH or CRITICAL vulnerability, or when an image cannot be scanned.
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
repo_root="$(cd -- "$script_dir/.." && pwd -P)"
cd "$repo_root"

template_dir="playbooks/roles/docker_host/templates"
report_dir="${TRIVY_REPORT_DIR:-trivy-image-reports}"
summary="$report_dir/summary.txt"

if [[ ! -d "$template_dir" ]]; then
  echo "ERROR: compose template directory not found: $template_dir" >&2
  exit 1
fi

for tool in trivy jq; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "ERROR: $tool is required (install Trivy and jq)" >&2
    exit 1
  fi
done

mapfile -t images < <(
  grep -rhE '^[[:space:]]*image:[[:space:]]*' "$template_dir" \
    | sed -E "s/^[[:space:]]*image:[[:space:]]*//; s/^[\"']//; s/[\"']\$//" \
    | grep -vE '\{\{|^$' \
    | sort -u
)

if ((${#images[@]} == 0)); then
  echo "ERROR: no container images found in $template_dir" >&2
  exit 1
fi

mkdir -p "$report_dir"
printf 'Scanning %d image(s) into %s\n' "${#images[@]}" "$report_dir"
: > "$summary"

fail=0
for image in "${images[@]}"; do
  slug="$(printf '%s' "$image" | tr '/:@' '___')"
  report="$report_dir/$slug.json"
  printf '==> %s\n' "$image"

  if ! trivy image \
      --quiet \
      --scanners vuln \
      --severity HIGH,CRITICAL \
      --ignore-unfixed \
      --format json \
      --output "$report" \
      "$image"; then
    printf '%-70s scan failed\n' "$image" | tee -a "$summary"
    fail=1
    continue
  fi

  critical="$(jq '[.Results[]?.Vulnerabilities[]? | select(.Severity == "CRITICAL")] | length' "$report")"
  high="$(jq '[.Results[]?.Vulnerabilities[]? | select(.Severity == "HIGH")] | length' "$report")"
  printf '%-70s CRITICAL=%-3s HIGH=%-3s\n' "$image" "$critical" "$high" | tee -a "$summary"

  if ((critical > 0 || high > 0)); then
    fail=1
  fi
done

if ((fail != 0)); then
  echo "Container image scan found fixable HIGH/CRITICAL vulnerabilities or scan errors." >&2
  exit 1
fi

echo "No fixable HIGH or CRITICAL vulnerabilities found in the pinned images."
