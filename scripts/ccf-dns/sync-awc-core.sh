#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

usage() {
  cat <<'EOF'
Usage:
  sync-awc-core.sh <route53|caddy|all> --base-domain DOMAIN
    --prefix LABEL [options]

Manages the AWC core public names:
  console.<prefix>.<base-domain>
  knox.<prefix>.<base-domain>
  registry.<prefix>.<base-domain>

Required by mode:
  --bastion-ip IPv4         route53/all target
  --target HOSTNAME         caddy/all AWC ELB/NLB target

All other supported options are passed to sync-public-records.sh, including
--hosted-zone-id, --ttl, --out-dir, --caddy-main-config, --caddy-service,
--profile, --yes, --dry-run, and explicit --tls-insecure-skip-verify.
EOF
}

[[ $# -gt 0 ]] || { usage >&2; exit 1; }
case "$1" in
  -h|--help) usage; exit 0 ;;
esac

args=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --target)
      [[ $# -ge 2 && -n "$2" ]] || { printf 'ERROR: --target requires a value.\n' >&2; exit 1; }
      args+=(--nlb-dns "$2")
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      args+=("$1")
      shift
      ;;
  esac
done

exec "${SCRIPT_DIR}/sync-public-records.sh" \
  "${args[@]}" \
  --record console \
  --record knox \
  --record registry \
  --caddy-file awc.caddyfile
