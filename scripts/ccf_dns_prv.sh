#!/usr/bin/env bash
#
# ccf_dns_prv.sh
#
# Creates private Route53 A ALIAS records for CCF services, pointing each
# hostname at the internal Traefik NLB inside the VPC. Existing records
# pointing at a different target are corrected in place (UPSERT), so nothing
# is ever duplicated.
#
# At the end of every run (including --dry-run), prints a provisioning
# summary listing every record and its target state.
#
# Usage:
#   ./ccf_dns_prv.sh              # sync private Route53 ALIAS records
#   ./ccf_dns_prv.sh --dry-run    # preview changes and print summary only
#
# Requires: aws cli (configured with Route53 and ELBv2 permissions), jq
#
set -euo pipefail

##############################################################################
# CONFIG
##############################################################################

BASE_DOMAIN="phoenix-ai.clouderapartners.click"
PREFIX="ccf"
REGION="us-east-1"

# Internal Traefik NLB inside the VPC.
NLB_DNS="k8s-traefik-traefik-61bf8ad58f-196f8c18c5652efc.elb.us-east-1.amazonaws.com"

DRY_RUN="false"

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

resolve_private_hosted_zone_id() {
  if [[ -n "$PRIVATE_HOSTED_ZONE_ID" ]]; then
    return
  fi
  log "Looking up private hosted zone id for ${BASE_DOMAIN}..."
  PRIVATE_HOSTED_ZONE_ID=$(aws route53 list-hosted-zones-by-name \
    --dns-name "${BASE_DOMAIN}." \
    --query "HostedZones[?Name=='${BASE_DOMAIN}.' && Config.PrivateZone==\`true\`].Id" \
    --output text | sed 's|/hostedzone/||')
  [[ -n "$PRIVATE_HOSTED_ZONE_ID" && "$PRIVATE_HOSTED_ZONE_ID" != "None" ]] \
    || die "Could not resolve private hosted zone id for ${BASE_DOMAIN}"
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

print_provisioning_summary() {
  echo ""
  echo "========================================"
  if [[ "$DRY_RUN" == "true" ]]; then
    echo "Planned provisioning summary (dry-run — no changes applied)"
  else
    echo "Provisioning summary"
  fi
  echo "========================================"
  echo "Zone:   private ${BASE_DOMAIN} (${PRIVATE_HOSTED_ZONE_ID:-unknown})"
  echo "Target: ALIAS -> ${NLB_DNS}"
  echo ""
  printf "  %-45s  %-10s  %s\n" "HOSTNAME" "TYPE" "VALUE"
  printf "  %-45s  %-10s  %s\n" "--------" "----" "-----"
  for fqdn in "${RECORDS[@]}"; do
    printf "  %-45s  %-10s  %s\n" "${fqdn}" "A ALIAS" "-> ${NLB_DNS}"
  done
  echo "========================================"
}

##############################################################################
# ROUTE53 SYNC (private ALIAS records -> Traefik NLB)
##############################################################################
get_existing_a_record() {
  local fqdn="$1"
  aws route53 list-resource-record-sets \
    --hosted-zone-id "$PRIVATE_HOSTED_ZONE_ID" \
    --query "ResourceRecordSets[?Name=='${fqdn}.' && Type=='A']" \
    --output json
}

ensure_alias_record() {
  local fqdn="$1"
  local existing count action
  existing=$(get_existing_a_record "$fqdn")
  count=$(echo "$existing" | jq 'length')

  if [[ "$count" -eq 0 ]]; then
    log "  [CREATE] ${fqdn} -> ALIAS ${NLB_DNS}"
    action="CREATE"
  else
    local is_alias alias_dns alias_zone current_value
    is_alias=$(echo "$existing" | jq -r '.[0].AliasTarget // empty')
    alias_dns=$(echo "$existing" | jq -r '.[0].AliasTarget.DNSName // empty' | sed 's/\.$//')
    alias_zone=$(echo "$existing" | jq -r '.[0].AliasTarget.HostedZoneId // empty')
    current_value=$(echo "$existing" | jq -r '.[0].ResourceRecords[0].Value // empty')

    if [[ -n "$is_alias" && "$alias_dns" == "$NLB_DNS" && "$alias_zone" == "$NLB_HOSTED_ZONE_ID" ]]; then
      log "  [SKIP]   ${fqdn} already ALIAS -> ${NLB_DNS}"
      return 0
    elif [[ -n "$is_alias" ]]; then
      log "  [UPDATE] ${fqdn} ALIAS=${alias_dns} -> ${NLB_DNS}"
      action="UPSERT"
    elif [[ -n "$current_value" ]]; then
      log "  [UPDATE] ${fqdn} A=${current_value} -> ALIAS ${NLB_DNS}"
      action="UPSERT"
    else
      log "  [UPDATE] ${fqdn} -> ALIAS ${NLB_DNS}"
      action="UPSERT"
    fi
  fi

  local batch
  batch=$(cat <<JSON
{
  "Comment": "Managed by ccf_dns_prv.sh",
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

  if [[ "$DRY_RUN" == "true" ]]; then
    log "    (dry-run, no change submitted)"
  else
    aws route53 change-resource-record-sets \
      --hosted-zone-id "$PRIVATE_HOSTED_ZONE_ID" \
      --change-batch "$batch" >/dev/null
    log "    submitted."
  fi
}

sync_route53() {
  require_bin aws
  require_bin jq
  resolve_private_hosted_zone_id
  resolve_nlb_hosted_zone_id

  for fqdn in "${RECORDS[@]}"; do
    ensure_alias_record "$fqdn"
  done

  print_provisioning_summary
}

##############################################################################
# MAIN
##############################################################################
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN="true"; shift ;;
    -h|--help)
      cat <<EOF
Usage: $0 [--dry-run]

  Sync private Route53 ALIAS records for CCF services to the Traefik NLB.
  Prints a provisioning summary at the end of every run.

Options:
  --dry-run    Preview changes and print summary without applying changes
EOF
      exit 0
      ;;
    *) die "Unknown option: $1 (try --help)" ;;
  esac
done

sync_route53
log "Done."

##############################################################################
# Expected outcomes (private hosted zone for phoenix-ai.clouderapartners.click)
# Reference only — not executed.
##############################################################################
#
#   app.ccf.phoenix-ai.clouderapartners.click        A ALIAS -> k8s-traefik-traefik-61bf8ad58f-196f8c18c5652efc.elb.us-east-1.amazonaws.com
#   api.ccf.phoenix-ai.clouderapartners.click        A ALIAS -> k8s-traefik-traefik-61bf8ad58f-196f8c18c5652efc.elb.us-east-1.amazonaws.com
#   hub.ccf.phoenix-ai.clouderapartners.click        A ALIAS -> k8s-traefik-traefik-61bf8ad58f-196f8c18c5652efc.elb.us-east-1.amazonaws.com
#   grafana.ccf.phoenix-ai.clouderapartners.click    A ALIAS -> k8s-traefik-traefik-61bf8ad58f-196f8c18c5652efc.elb.us-east-1.amazonaws.com
#   prometheus.ccf.phoenix-ai.clouderapartners.click A ALIAS -> k8s-traefik-traefik-61bf8ad58f-196f8c18c5652efc.elb.us-east-1.amazonaws.com
#   eks-proxy.ccf.phoenix-ai.clouderapartners.click  A ALIAS -> k8s-traefik-traefik-61bf8ad58f-196f8c18c5652efc.elb.us-east-1.amazonaws.com
#   tekton.ccf.phoenix-ai.clouderapartners.click     A ALIAS -> k8s-traefik-traefik-61bf8ad58f-196f8c18c5652efc.elb.us-east-1.amazonaws.com
#   agent.ccf.phoenix-ai.clouderapartners.click      A ALIAS -> k8s-traefik-traefik-61bf8ad58f-196f8c18c5652efc.elb.us-east-1.amazonaws.com
#   storybook.ccf.phoenix-ai.clouderapartners.click  A ALIAS -> k8s-traefik-traefik-61bf8ad58f-196f8c18c5652efc.elb.us-east-1.amazonaws.com
#
