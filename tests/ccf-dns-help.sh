#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
toolkit="${repo_root}/scripts/ccf-dns"

assert_help() {
  local script="$1"
  shift
  local output
  output="$(bash "${toolkit}/${script}" --help)"
  grep -q '^Usage:' <<< "$output"
  grep -q 'Examples:' <<< "$output"
  grep -q 'Safety:' <<< "$output"
  grep -q 'Where to run:' <<< "$output"
  local expected
  for expected in "$@"; do
    grep -q -- "$expected" <<< "$output"
  done
}

assert_help create-hosted-zones.sh '--dry-run' '--yes' 'Terraform'
assert_help sync-public-records.sh '--dry-run' '--yes' 'systemctl reload' 'normal CLI'
assert_help sync-private-records.sh '--fqdn' '--dry-run' '--yes' 'normal CLI'
assert_help sync-awc-core.sh 'console' 'registry' '--target HOSTNAME' 'systemctl reload'
assert_help sync-awc-data-services.sh '10 services and 29 hostnames' 'Data Services' \
  'not DNSSEC' 'SERVICE=HOSTNAME' 'systemctl reload'
assert_help lib/caddy-reload.sh 'systemctl reload' 'access AWS'

while IFS= read -r script; do
  relative="${script#${toolkit}/}"
  grep -q -- "$relative" < <(printf '%s\n' \
    create-hosted-zones.sh \
    sync-awc-core.sh \
    sync-awc-data-services.sh \
    sync-private-records.sh \
    sync-public-records.sh \
    lib/caddy-reload.sh)
done < <(find "$toolkit" -type f -perm -111 | sort)

grep -q 'policy: upsert-only' "${toolkit}/external-dns-values.example.yaml"
grep -q 'policy: sync' "${toolkit}/README.md"
grep -q 'workload identity' "${toolkit}/README.md"

printf 'CCF/AWC DNS help contract passed\n'
