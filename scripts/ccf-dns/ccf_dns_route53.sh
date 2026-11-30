#!/usr/bin/env bash
#
# ccf_dns_route53.sh
#
# Registers CCF DNS records in BOTH Route53 hosted zones of BASE_DOMAIN:
#
#   Private zone: A ALIAS -> Traefik NLB
#   Public zone:  A ALIAS -> Traefik NLB
#
# Existing records pointing at a different target are corrected in place
# (UPSERT), so nothing is ever duplicated. Both zones are resolved before any
# change is submitted, so a missing zone aborts the run without partial writes.
#
# At the end of every run (including --dry-run), prints a provisioning summary
# for both zones.
#
# Usage:
#   ./ccf_dns_route53.sh              # sync public and private records
#   ./ccf_dns_route53.sh --dry-run    # preview changes and print summary only
#
# Requires: aws cli (Route53 and ELBv2 permissions), jq
#
set -euo pipefail

##############################################################################
# CONFIG
##############################################################################

BASE_DOMAIN="aaneja.clouderapartners.click"
PREFIX="ccf"
REGION="us-east-2"

# Traefik NLB that both zones alias to.
NLB_DNS="k8s-traefik-traefik-1b17b64cd4-3c52470206b3ed5b.elb.us-east-2.amazonaws.com"

DRY_RUN="false"

PUBLIC_HOSTED_ZONE_ID="${PUBLIC_HOSTED_ZONE_ID:-}"     # auto-discovered if blank
PRIVATE_HOSTED_ZONE_ID="${PRIVATE_HOSTED_ZONE_ID:-}"   # auto-discovered if blank
NLB_HOSTED_ZONE_ID="${NLB_HOSTED_ZONE_ID:-}"           # auto-discovered if blank

CLUSTER_DOMAIN="${PREFIX}.${BASE_DOMAIN}"
RECORDS=(
  "app.${CLUSTER_DOMAIN}"
  "api.${CLUSTER_DOMAIN}"
  "hub.${CLUSTER_DOMAIN}"
  "grafana.${CLUSTER_DOMAIN}"
  "prometheus.${CLUSTER_DOMAIN}"
  "eks-proxy.${CLUSTER_DOMAIN}"
  "tekton.${CLUSTER_DOMAIN}"
  "agent.${CLUSTER_DOMAIN}"
  "storybook.${CLUSTER_DOMAIN}"
)

##############################################################################
# HELPERS
##############################################################################
log()  { echo "[$(date '+%H:%M:%S')] $*"; }
die()  { echo "ERROR: $*" >&2; exit 1; }

require_bin() {
  command -v "$1" >/dev/null 2>&1 || die "'$1' is required but not installed."
}

# lookup_zone_id <public|private>  -> prints the zone id
lookup_zone_id() {
  local kind="$1" private_flag="false"
  [[ "$kind" == "private" ]] && private_flag="true"
  local ids count
  ids=$(aws route53 list-hosted-zones-by-name \
    --dns-name "${BASE_DOMAIN}." \
    --query "HostedZones[?Name=='${BASE_DOMAIN}.' && Config.PrivateZone==\`${private_flag}\`].Id" \
    --output text | sed 's|/hostedzone/||g')
  [[ -n "$ids" && "$ids" != "None" ]] \
    || die "Could not resolve ${kind} hosted zone id for ${BASE_DOMAIN}"
  count=$(echo "$ids" | wc -w | tr -d ' ')
  [[ "$count" -eq 1 ]] \
    || die "Found ${count} ${kind} hosted zones named ${BASE_DOMAIN}; set $(echo "$kind" | tr '[:lower:]' '[:upper:]')_HOSTED_ZONE_ID explicitly."
  echo "$ids"
}

resolve_zone_ids() {
  if [[ -z "$PUBLIC_HOSTED_ZONE_ID" ]]; then
    log "Looking up public hosted zone id for ${BASE_DOMAIN}..."
    PUBLIC_HOSTED_ZONE_ID=$(lookup_zone_id public)
  fi
  log "Public hosted zone id:  ${PUBLIC_HOSTED_ZONE_ID}"

  if [[ -z "$PRIVATE_HOSTED_ZONE_ID" ]]; then
    log "Looking up private hosted zone id for ${BASE_DOMAIN}..."
    PRIVATE_HOSTED_ZONE_ID=$(lookup_zone_id private)
  fi
  log "Private hosted zone id: ${PRIVATE_HOSTED_ZONE_ID}"
}

resolve_nlb_hosted_zone_id() {
  if [[ -n "$NLB_HOSTED_ZONE_ID" ]]; then
    return
  fi
  log "Looking up hosted zone id for NLB ${NLB_DNS}..."
  NLB_HOSTED_ZONE_ID=$(aws elbv2 describe-load-balancers \
    --region "${REGION}" \
    --query "LoadBalancers[?DNSName=='${NLB_DNS}'].CanonicalHostedZoneId" \
    --output text)
  [[ -n "$NLB_HOSTED_ZONE_ID" && "$NLB_HOSTED_ZONE_ID" != "None" ]] \
    || die "Could not resolve hosted zone id for NLB ${NLB_DNS}"
  log "NLB hosted zone id: ${NLB_HOSTED_ZONE_ID}"
}

get_existing_a_record() {
  local zone_id="$1" fqdn="$2"
  aws route53 list-resource-record-sets \
    --hosted-zone-id "$zone_id" \
    --query "ResourceRecordSets[?Name=='${fqdn}.' && Type=='A']" \
    --output json
}

submit_change() {
  local zone_id="$1" batch="$2"
  if [[ "$DRY_RUN" == "true" ]]; then
    log "    (dry-run, no change submitted)"
  else
    aws route53 change-resource-record-sets \
      --hosted-zone-id "$zone_id" \
      --change-batch "$batch" >/dev/null
    log "    submitted."
  fi
}

##############################################################################
# ALIAS RECORD (same target in both zones)
##############################################################################
# ensure_alias_record <zone-id> <zone-label> <fqdn>
ensure_alias_record() {
  local zone_id="$1" label="$2" fqdn="$3"
  local existing count action
  existing=$(get_existing_a_record "$zone_id" "$fqdn")
  count=$(echo "$existing" | jq 'length')

  if [[ "$count" -eq 0 ]]; then
    log "  [CREATE] (${label}) ${fqdn} -> ALIAS ${NLB_DNS}"
    action="CREATE"
  else
    local is_alias alias_dns alias_zone current_value
    is_alias=$(echo "$existing" | jq -r '.[0].AliasTarget // empty')
    alias_dns=$(echo "$existing" | jq -r '.[0].AliasTarget.DNSName // empty' | sed 's/\.$//')
    alias_zone=$(echo "$existing" | jq -r '.[0].AliasTarget.HostedZoneId // empty')
    current_value=$(echo "$existing" | jq -r '.[0].ResourceRecords[0].Value // empty')

    if [[ -n "$is_alias" && "$alias_dns" == "$NLB_DNS" && "$alias_zone" == "$NLB_HOSTED_ZONE_ID" ]]; then
      log "  [SKIP]   (${label}) ${fqdn} already ALIAS -> ${NLB_DNS}"
      return 0
    elif [[ -n "$is_alias" ]]; then
      log "  [UPDATE] (${label}) ${fqdn} ALIAS=${alias_dns} -> ${NLB_DNS}"
    elif [[ -n "$current_value" ]]; then
      log "  [UPDATE] (${label}) ${fqdn} A=${current_value} -> ALIAS ${NLB_DNS}"
    else
      log "  [UPDATE] (${label}) ${fqdn} -> ALIAS ${NLB_DNS}"
    fi
    action="UPSERT"
  fi

  local batch
  batch=$(cat <<JSON
{
  "Comment": "Managed by ccf_dns_route53.sh",
  "Changes": [
    {
      "Action": "${action}",
      "ResourceRecordSet": {
        "Name": "${fqdn}.",
        "Type": "A",
        "AliasTarget": {
          "HostedZoneId": "${NLB_HOSTED_ZONE_ID}",
          "DNSName": "${NLB_DNS}",
          "EvaluateTargetHealth": true
        }
      }
    }
  ]
}
JSON
)
  submit_change "$zone_id" "$batch"
}

##############################################################################
# SUMMARY
##############################################################################
print_provisioning_summary() {
  echo ""
  echo "========================================"
  if [[ "$DRY_RUN" == "true" ]]; then
    echo "Planned provisioning summary (dry-run — no changes applied)"
  else
    echo "Provisioning summary"
  fi
  echo "========================================"
  echo "Private zone: ${BASE_DOMAIN} (${PRIVATE_HOSTED_ZONE_ID})"
  echo "Public zone:  ${BASE_DOMAIN} (${PUBLIC_HOSTED_ZONE_ID})"
  echo "Target:       A ALIAS -> ${NLB_DNS}"
  echo ""
  printf "  %-45s  %-8s  %s\n" "HOSTNAME" "ZONE" "VALUE"
  printf "  %-45s  %-8s  %s\n" "--------" "----" "-----"
  for fqdn in "${RECORDS[@]}"; do
    printf "  %-45s  %-8s  %s\n" "${fqdn}" "private" "A ALIAS -> ${NLB_DNS}"
    printf "  %-45s  %-8s  %s\n" "${fqdn}" "public" "A ALIAS -> ${NLB_DNS}"
  done
  echo "========================================"
}

##############################################################################
# MAIN
##############################################################################
sync_zones() {
  require_bin aws
  require_bin jq
  resolve_zone_ids
  resolve_nlb_hosted_zone_id

  log "Syncing PRIVATE zone records..."
  for fqdn in "${RECORDS[@]}"; do
    ensure_alias_record "$PRIVATE_HOSTED_ZONE_ID" private "$fqdn"
  done

  log "Syncing PUBLIC zone records..."
  for fqdn in "${RECORDS[@]}"; do
    ensure_alias_record "$PUBLIC_HOSTED_ZONE_ID" public "$fqdn"
  done

  print_provisioning_summary
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN="true"; shift ;;
    -h|--help)
      cat <<EOF
Usage: $0 [--dry-run]

  Sync CCF Route53 records in both hosted zones of ${BASE_DOMAIN}:
    private zone: A ALIAS -> Traefik NLB
    public zone:  A ALIAS -> Traefik NLB
  Prints a provisioning summary at the end of every run.

Options:
  --dry-run    Preview changes and print summary without applying changes

Environment overrides (skip auto-discovery):
  PUBLIC_HOSTED_ZONE_ID, PRIVATE_HOSTED_ZONE_ID, NLB_HOSTED_ZONE_ID
EOF
      exit 0
      ;;
    *) die "Unknown option: $1 (try --help)" ;;
  esac
done

sync_zones
log "Done."
