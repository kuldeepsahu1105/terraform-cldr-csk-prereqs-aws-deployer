#!/usr/bin/env bash
#
# awc_dns_caddy.sh
#
# Creates DNS records and Caddyfiles for AwC application hostnames.
#
# The 3 records below (console / knox / registry) live under the ccf cluster
# domain but are managed here separately under the name "awc" (an app deployed
# on the ccf portal).
#
# Part 1: Ensures a Route53 A record (pointing at BASTION_IP) exists for each
#         hostname. Existing ALIAS records or A records pointing anywhere
#         other than BASTION_IP are corrected in place (UPSERT), so nothing
#         is ever duplicated. Records are created/updated in the public zone.
#
# Part 2: Generates a single Caddyfile (awc.caddyfile) with one reverse_proxy
#         block per hostname, proxying to the ELB.
#
# At the end of every run (including --dry-run), prints a provisioning summary
# listing every record / Caddy block and its target state.
#
# Usage:
#   ./awc_dns_caddy.sh route53              # sync Route53 A records only
#   ./awc_dns_caddy.sh caddy                # generate config, validate and reload Caddy
#   ./awc_dns_caddy.sh all                  # do both
#   ./awc_dns_caddy.sh route53 --dry-run    # preview changes and print summary
#   ./awc_dns_caddy.sh caddy --out-dir /tmp # write caddyfile elsewhere
#   ./awc_dns_caddy.sh all --dry-run        # preview both and print summary
#
# Requires: aws cli (configured), jq   [jq only needed for route53 mode]
# Live Caddy writes also require caddy, systemctl and sibling caddy_reload.sh.
#
set -euo pipefail

##############################################################################
# CONFIG
##############################################################################
DOMAIN="psecoe.clouderapartners.click"
PREFIX="awc"
BASTION_IP="13.56.158.86"

# ELB hostnames for AwC console. Override this value for each run if needed.
# This URL will be FQDN of internal traefic ingress nlb.
ELB="k8s-istioing-defaulta-eb4c62afb3-353c47cf79a7b788.elb.us-west-1.amazonaws.com"

CADDY_FILE_NAME="kyawc.caddyfile"
CADDY_OUT_DIR="/etc/caddy/Caddyfile.d/"
DRY_RUN="false"
TTL=300
MODE=""

HOSTED_ZONE_ID="${HOSTED_ZONE_ID:-}"   # auto-discovered if left blank

CLUSTER_DOMAIN="${PREFIX}.${DOMAIN}"
RECORDS=(
  "console.${CLUSTER_DOMAIN}"
  "knox.${CLUSTER_DOMAIN}"
  "registry.${CLUSTER_DOMAIN}"
)

##############################################################################
# HELPERS
##############################################################################
log()  { echo "[$(date '+%H:%M:%S')] $*"; }
die()  { echo "ERROR: $*" >&2; exit 1; }

require_bin() {
  command -v "$1" >/dev/null 2>&1 || die "'$1' is required but not installed."
}

resolve_hosted_zone_id() {
  if [[ -n "$HOSTED_ZONE_ID" ]]; then
    return
  fi
  log "Looking up hosted zone id for ${DOMAIN}..."
  HOSTED_ZONE_ID=$(aws route53 list-hosted-zones-by-name \
    --dns-name "${DOMAIN}." --max-items 1 \
    --query "HostedZones[0].Id" --output text | sed 's#/hostedzone/##')
  [[ -n "$HOSTED_ZONE_ID" && "$HOSTED_ZONE_ID" != "None" ]] \
    || die "Could not resolve hosted zone id for ${DOMAIN}"
  log "Hosted zone id: ${HOSTED_ZONE_ID}"
}

print_route53_summary() {
  echo ""
  echo "========================================"
  if [[ "$DRY_RUN" == "true" ]]; then
    echo "Planned Route53 summary (dry-run — no changes applied)"
  else
    echo "Route53 provisioning summary"
  fi
  echo "========================================"
  echo "Zone:   public ${DOMAIN} (${HOSTED_ZONE_ID:-unknown})"
  echo "Target: A -> ${BASTION_IP}  TTL ${TTL}"
  echo ""
  printf "  %-45s  %-6s  %s\n" "HOSTNAME" "TYPE" "VALUE"
  printf "  %-45s  %-6s  %s\n" "--------" "----" "-----"
  for fqdn in "${RECORDS[@]}"; do
    printf "  %-45s  %-6s  %s\n" "${fqdn}" "A" "${BASTION_IP}"
  done
  echo "========================================"
}

print_caddy_summary() {
  local file="${CADDY_OUT_DIR}/${CADDY_FILE_NAME}"
  echo ""
  echo "========================================"
  if [[ "$DRY_RUN" == "true" ]]; then
    echo "Planned Caddy summary (dry-run — no changes applied)"
  else
    echo "Caddy provisioning summary"
  fi
  echo "========================================"
  echo "File:   ${file}"
  echo "Target: reverse_proxy -> https://${ELB}:443"
  echo ""
  printf "  %-45s  %s\n" "HOSTNAME" "REVERSE PROXY TARGET"
  printf "  %-45s  %s\n" "--------" "--------------------"
  for fqdn in "${RECORDS[@]}"; do
    printf "  %-45s  %s\n" "${fqdn}" "https://${ELB}:443"
  done
  echo "========================================"
}

##############################################################################
# PART 1: ROUTE53 SYNC
##############################################################################
get_existing_a_record() {
  local fqdn="$1"
  aws route53 list-resource-record-sets \
    --hosted-zone-id "$HOSTED_ZONE_ID" \
    --query "ResourceRecordSets[?Name=='${fqdn}.' && Type=='A']" \
    --output json
}

ensure_a_record() {
  local fqdn="$1"
  local existing count action
  existing=$(get_existing_a_record "$fqdn")
  count=$(echo "$existing" | jq 'length')

  if [[ "$count" -eq 0 ]]; then
    log "  [CREATE] ${fqdn} -> A ${BASTION_IP}"
    action="CREATE"
  else
    local is_alias current_value
    is_alias=$(echo "$existing" | jq -r '.[0].AliasTarget // empty')
    current_value=$(echo "$existing" | jq -r '.[0].ResourceRecords[0].Value // empty')

    if [[ -n "$is_alias" ]]; then
      log "  [UPDATE] ${fqdn} is currently an ALIAS -> converting to A ${BASTION_IP}"
      action="UPSERT"
    elif [[ "$current_value" != "$BASTION_IP" ]]; then
      log "  [UPDATE] ${fqdn} A=${current_value} -> ${BASTION_IP}"
      action="UPSERT"
    else
      log "  [SKIP]   ${fqdn} already A=${BASTION_IP}"
      return 0
    fi
  fi

  local batch
  batch=$(cat <<JSON
{
  "Comment": "Managed by awc_dns_caddy.sh",
  "Changes": [
    {
      "Action": "${action}",
      "ResourceRecordSet": {
        "Name": "${fqdn}.",
        "Type": "A",
        "TTL": ${TTL},
        "ResourceRecords": [{"Value": "${BASTION_IP}"}]
      }
    }
  ]
}
JSON
)

  if [[ "$DRY_RUN" == "true" ]]; then
    log "    (dry-run, no change submitted)"
  else
    aws route53 change-resource-record-sets \
      --hosted-zone-id "$HOSTED_ZONE_ID" \
      --change-batch "$batch" >/dev/null
    log "    submitted."
  fi
}

sync_route53() {
  require_bin aws
  require_bin jq
  resolve_hosted_zone_id

  for fqdn in "${RECORDS[@]}"; do
    ensure_a_record "$fqdn"
  done

  print_route53_summary
}

##############################################################################
# PART 2: CADDYFILE GENERATION
##############################################################################
write_block() {
  local fqdn="$1"
  cat <<EOF
${fqdn} {
    reverse_proxy https://${ELB}:443 {
        header_up Host ${fqdn}
        header_up X-Forwarded-Proto https

        transport http {
            tls
            tls_insecure_skip_verify
        }
    }
}

EOF
}

generate_caddyfile() {
  local file="${CADDY_OUT_DIR}/${CADDY_FILE_NAME}"

  if [[ "$DRY_RUN" == "true" ]]; then
    log "[DRY-RUN] would write ${file}"
  else
    mkdir -p "$CADDY_OUT_DIR"
    log "[CADDY] writing ${file}"
    : > "$file"
    for fqdn in "${RECORDS[@]}"; do
      write_block "$fqdn" >> "$file"
    done
  fi

  print_caddy_summary
}

##############################################################################
# MAIN
##############################################################################
usage() {
  cat <<EOF
Usage: $0 <route53|caddy|all> [--dry-run] [--out-dir DIR]

  route53          Sync Route53 A records to point at BASTION_IP
  caddy            Generate ${CADDY_FILE_NAME}
  all              Do both

Options:
  --dry-run        Preview changes and print summary without applying changes
  --out-dir DIR    Directory to write the caddyfile to (default: ${CADDY_OUT_DIR})

A provisioning summary is printed at the end of every run.
Live writes to /etc/caddy/Caddyfile.d validate /etc/caddy/Caddyfile and reload
the caddy systemd service. Dry-runs and other output directories do not reload.
EOF
  exit 1
}

[[ $# -ge 1 ]] || usage
MODE="$1"; shift || true

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN="true"; shift ;;
    --out-dir) CADDY_OUT_DIR="$2"; shift 2 ;;
    *) echo "Unknown option: $1"; usage ;;
  esac
done

RELOAD_CADDY="false"
if [[ "$MODE" == "caddy" || "$MODE" == "all" ]]; then
  if [[ "$DRY_RUN" != "true" && "${CADDY_OUT_DIR%/}" == "/etc/caddy/Caddyfile.d" ]]; then
    source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/caddy_reload.sh"
    require_bin caddy
    require_bin systemctl
    RELOAD_CADDY="true"
  fi
fi

case "$MODE" in
  route53) sync_route53 ;;
  caddy)   generate_caddyfile ;;
  all)     sync_route53; generate_caddyfile ;;
  *)       usage ;;
esac

if [[ "$RELOAD_CADDY" == "true" ]]; then
  reload_caddy
fi

log "Done."

##############################################################################
# Expected outcomes (public hosted zone for kytest.clouderapartners.click)
# Reference only — not executed.
##############################################################################
#
# Route53 (A records -> bastion):
#   console.kyawc.kytest.clouderapartners.click   A  54.149.193.27  TTL 300
#   knox.kyawc.kytest.clouderapartners.click      A  54.149.193.27  TTL 300
#   registry.kyawc.kytest.clouderapartners.click  A  54.149.193.27  TTL 300
#
# Caddy (/etc/caddy/Caddyfile.d/kyawc.caddyfile):
#   console.kyawc.kytest.clouderapartners.click   reverse_proxy -> https://k8s-istioing-defaulta-962dbd4f33-887f6d07c87d5544.elb.us-west-2.amazonaws.com:443
#   knox.kyawc.kytest.clouderapartners.click      reverse_proxy -> https://k8s-istioing-defaulta-962dbd4f33-887f6d07c87d5544.elb.us-west-2.amazonaws.com:443
#   registry.kyawc.kytest.clouderapartners.click  reverse_proxy -> https://k8s-istioing-defaulta-962dbd4f33-887f6d07c87d5544.elb.us-west-2.amazonaws.com:443
#
