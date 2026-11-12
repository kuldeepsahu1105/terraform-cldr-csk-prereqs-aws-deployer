#!/usr/bin/env bash
# Manages the three AWC core entry points: console, Knox, and registry. It is a
# safe wrapper around sync-public-records.sh with the established inventory.
#
# Modes:
#   route53  Preview or sync the three public A records to the bastion.
#   caddy    Generate one awc.caddyfile for the supplied internal target.
#   all      Run both operations.
#
# Start with `all ... --dry-run` to review changes before writing.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

usage() {
  cat <<'EOF'
Synchronizes the fixed AWC core inventory to Route53 and/or Caddy.

Usage:
  sync-awc-core.sh <route53|caddy|all> --base-domain DOMAIN
    --prefix LABEL [options]

Manages the AWC core public names:
  console.<prefix>.<base-domain>
  knox.<prefix>.<base-domain>
  registry.<prefix>.<base-domain>

Required by mode:
  route53: --bastion-ip IPv4
  caddy:   --target HOSTNAME
  all:     --bastion-ip IPv4 --target HOSTNAME

All other supported options are passed to sync-public-records.sh, including
--hosted-zone-id, --ttl, --out-dir, --caddy-main-config, --caddy-service,
--profile, --yes, --dry-run, and explicit --tls-insecure-skip-verify.
The default TTL is 300. AWS credentials use normal CLI environment, config,
SSO, role, or web-identity resolution; --profile selects a named profile.

Examples:
  # Preview the three public A records and Caddy snippet.
  sync-awc-core.sh all \
    --base-domain example.com \
    --prefix awc \
    --bastion-ip 192.0.2.10 \
    --target awc.internal.example.com \
    --dry-run

  # Apply Route53 writes and update/reload the live Caddy configuration.
  sudo -E sync-awc-core.sh all \
    --base-domain example.com \
    --prefix awc \
    --bastion-ip 192.0.2.10 \
    --target awc.internal.example.com

Safety:
  Dry-run performs AWS reads but makes no Route53 changes, file writes, or
  reloads. Without --dry-run, Route53 writes need no additional confirmation.
  A custom --out-dir only generates
  awc.caddyfile; the live directory validates the main config and runs one
  systemctl reload so the generated routes take effect.
  TLS verification is enabled by default. --tls-insecure-skip-verify permits
  man-in-the-middle attacks and should only be a temporary exception.

Where to run:
  route53 mode may run from any trusted AWS-authenticated host. Custom
  --out-dir generation may run anywhere. Live caddy/all must run on the
  bastion or other host that runs Caddy and imports the live snippet directory.
  Custom-output files require a later deploy, validation, and reload.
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

# The established AWC core inventory is intentionally fixed here so operators
# cannot accidentally omit one of the three required public entry points.
exec "${SCRIPT_DIR}/sync-public-records.sh" \
  "${args[@]}" \
  --record console \
  --record knox \
  --record registry \
  --caddy-file awc.caddyfile
