#!/usr/bin/env bash
#
# awc_ds_record_creation.sh
#
# Creates DNS records and Caddyfiles for all AwC data-service (DS) hostnames.
#
# Part 1: Ensures a Route53 A record (pointing at the bastion IP) exists for
#         every service hostname listed below. Existing ALIAS records or
#         A records pointing anywhere other than BASTION_IP are corrected
#         in place (UPSERT) so nothing is ever duplicated.
#
# Part 2: Generates one Caddyfile per service under CADDY_OUT_DIR, with one
#         reverse_proxy block per hostname, proxying to that service's ELB.
#
# At the end of every run (including --dry-run), prints a provisioning summary
# listing every record / Caddy block and its target state.
#
# Usage:
#   ./awc_ds_record_creation.sh route53              # sync Route53 A records only
#   ./awc_ds_record_creation.sh caddy                # generate configs, validate and reload Caddy
#   ./awc_ds_record_creation.sh all                  # do both
#   ./awc_ds_record_creation.sh route53 --dry-run    # preview changes and print summary
#   ./awc_ds_record_creation.sh caddy --out-dir /tmp/caddy
#   ./awc_ds_record_creation.sh all --dry-run        # preview both and print summary
#
# Requires: aws cli (configured), jq
# Live Caddy writes also require caddy, systemctl and sibling caddy_reload.sh.
#
set -euo pipefail

##############################################################################
# CONFIG
##############################################################################
DOMAIN="coepse.clouderapartners.click"
BASTION_IP="13.56.14.229"
PREFIX="coepse"

# ELB hostnames for each service. Override these values for each run if needed.
CAI_ING_NLB="k8s-istioing-defaulta-7df51c9644-063df08cfdd3e169.elb.us-west-2.amazonaws.com"
CDE_ING_NLB="k8s-istioing-defaulta-74d86681f9-8612b8aee82d5ed0.elb.us-west-2.amazonaws.com"
CDF_ING_NLB="k8s-istioing-defaulta-61854d68c6-ba0893f2b0679265.elb.us-west-2.amazonaws.com"
CDV_ING_NLB="k8s-istioing-defaulta-6641d0cbfc-ab20d90142c651b5.elb.us-west-2.amazonaws.com"
CDX_ING_NLB="k8s-istioing-defaulta-2ea8513876-cb8e1322d0df03cc.elb.us-west-2.amazonaws.com"
CLE_ING_NLB="k8s-istioing-defaulta-d190bdb7bd-90a9a01ea7260c51.elb.us-west-2.amazonaws.com"
COS_ING_NLB="k8s-istioing-defaulta-e2cae4f948-1eb90ca228d766ce.elb.us-west-2.amazonaws.com"
CSA_ING_NLB="k8s-istioing-defaulta-f5868227ef-3143f7af206fa3a3.elb.us-west-2.amazonaws.com"
CSM_ING_NLB="k8s-istioing-defaulta-1f7559bfc7-cb4bf75cf709c871.elb.us-west-2.amazonaws.com"
CWO_ING_NLB="k8s-istioing-defaulta-17560dba4d-e38bff721b0eda2b.elb.us-west-2.amazonaws.com"

TTL=300
CADDY_OUT_DIR="/etc/caddy/Caddyfile.d/"
DRY_RUN="false"
MODE=""

HOSTED_ZONE_ID="${HOSTED_ZONE_ID:-}"

##############################################################################
# SERVICE -> ELB hostname (used only for the Caddyfile reverse_proxy target)
##############################################################################
declare -A SERVICE_ELB=(
  [cai]="$CAI_ING_NLB"
  [cde]="$CDE_ING_NLB"
  [cdf]="$CDF_ING_NLB"
  [cdv]="$CDV_ING_NLB"
  [cdx]="$CDX_ING_NLB"
  [cle]="$CLE_ING_NLB"
  [cos]="$COS_ING_NLB"
  [csa]="$CSA_ING_NLB"
  [csm]="$CSM_ING_NLB"
  [cwo]="$CWO_ING_NLB"
)

declare -A SERVICE_CLUSTER=(
  [cai]="${PREFIX}-cai-cluster.${DOMAIN}"
  [cde]="${PREFIX}-cde-cluster.${DOMAIN}"
  [cdf]="${PREFIX}-cdf-cluster.${DOMAIN}"
  [cdv]="${PREFIX}-cdv-cluster.${DOMAIN}"
  [cdx]="${PREFIX}-cdx-cluster.${DOMAIN}"
  [cle]="${PREFIX}-cle-cluster.${DOMAIN}"
  [cos]="${PREFIX}-cos-cluster.${DOMAIN}"
  [csa]="${PREFIX}-csa-cluster.${DOMAIN}"
  [csm]="${PREFIX}-csm-cluster.${DOMAIN}"
  [cwo]="${PREFIX}-cwo-cluster.${DOMAIN}"
)

##############################################################################
# SERVICE -> full A-record hostnames (one per line)
##############################################################################
declare -A SERVICE_RECORDS=(
  [cai]="console-${PREFIX}-cai.apps.${PREFIX}-cai-cluster.${DOMAIN}
knox.${PREFIX}-cai-cluster.${DOMAIN}
vault-${PREFIX}-cai.apps.${PREFIX}-cai-cluster.${DOMAIN}"
  [cde]="console-${PREFIX}-cde.apps.${PREFIX}-cde-cluster.${DOMAIN}
knox.${PREFIX}-cde-cluster.${DOMAIN}
vault-${PREFIX}-cde.apps.${PREFIX}-cde-cluster.${DOMAIN}"
  [cdf]="cdf.console-${PREFIX}-cdf.apps.${PREFIX}-cdf-cluster.${DOMAIN}
console-${PREFIX}-cdf.apps.${PREFIX}-cdf-cluster.${DOMAIN}
knox.${PREFIX}-cdf-cluster.${DOMAIN}
vault-${PREFIX}-cdf.apps.${PREFIX}-cdf-cluster.${DOMAIN}"
  [cdv]="${PREFIX}-cdv.${PREFIX}-cdv-cluster.${DOMAIN}
knox.${PREFIX}-cdv-cluster.${DOMAIN}"
  [cdx]="${PREFIX}-cdx.${PREFIX}-cdx-cluster.${DOMAIN}
knox.${PREFIX}-cdx-cluster.${DOMAIN}"
  [cle]="${PREFIX}-cle-admin.${PREFIX}-cle-cluster.${DOMAIN}
${PREFIX}-cle.${PREFIX}-cle-cluster.${DOMAIN}
knox.${PREFIX}-cle-cluster.${DOMAIN}"
  [cos]="${PREFIX}-cos-s3.${PREFIX}-cos.${DOMAIN}
knox.${PREFIX}-cos.${DOMAIN}"
  [csa]="${PREFIX}-csa-ssb-sse.${PREFIX}-csa-cluster.${DOMAIN}
knox.${PREFIX}-csa-cluster.${DOMAIN}"
  [csm]="${PREFIX}-csm-kafka-0-broker.${PREFIX}-csm-cluster.${DOMAIN}
${PREFIX}-csm-kafka-1-broker.${PREFIX}-csm-cluster.${DOMAIN}
${PREFIX}-csm-kafka-2-broker.${PREFIX}-csm-cluster.${DOMAIN}
${PREFIX}-csm-kafka.${PREFIX}-csm-cluster.${DOMAIN}
${PREFIX}-csm-surveyor.${PREFIX}-csm-cluster.${DOMAIN}
knox.${PREFIX}-csm-cluster.${DOMAIN}"
  [cwo]="${PREFIX}-cwo-airflow-api-server.${PREFIX}-cwo-cluster.${DOMAIN}
knox.${PREFIX}-cwo-cluster.${DOMAIN}"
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
  printf "  %-55s  %-6s  %s\n" "HOSTNAME" "TYPE" "VALUE"
  printf "  %-55s  %-6s  %s\n" "--------" "----" "-----"
  for svc in "${!SERVICE_RECORDS[@]}"; do
    while IFS= read -r fqdn; do
      [[ -z "$fqdn" ]] && continue
      printf "  %-55s  %-6s  %s\n" "${fqdn}" "A" "${BASTION_IP}"
    done <<< "${SERVICE_RECORDS[$svc]}"
  done
  echo "========================================"
}

print_caddy_summary() {
  echo ""
  echo "========================================"
  if [[ "$DRY_RUN" == "true" ]]; then
    echo "Planned Caddy summary (dry-run — no changes applied)"
  else
    echo "Caddy provisioning summary"
  fi
  echo "========================================"
  echo "Output directory: ${CADDY_OUT_DIR}"
  echo ""
  for svc in "${!SERVICE_RECORDS[@]}"; do
    local elb="${SERVICE_ELB[$svc]}"
    local file="${CADDY_OUT_DIR}/${svc}.caddyfile"
    echo "  File: ${file}  (reverse_proxy -> https://${elb}:443)"
    while IFS= read -r fqdn; do
      [[ -z "$fqdn" ]] && continue
      printf "    %-53s  %s\n" "${fqdn}" "https://${elb}:443"
    done <<< "${SERVICE_RECORDS[$svc]}"
    echo ""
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
  "Comment": "Managed by awc_ds_record_creation.sh",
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

  for svc in "${!SERVICE_RECORDS[@]}"; do
    log "== Service: ${svc} (${SERVICE_CLUSTER[$svc]}) =="
    while IFS= read -r fqdn; do
      [[ -z "$fqdn" ]] && continue
      ensure_a_record "$fqdn"
    done <<< "${SERVICE_RECORDS[$svc]}"
  done

  print_route53_summary
}

##############################################################################
# PART 2: CADDYFILE GENERATION
##############################################################################
generate_caddyfiles() {
  for svc in "${!SERVICE_RECORDS[@]}"; do
    local elb="${SERVICE_ELB[$svc]}"
    local file="${CADDY_OUT_DIR}/${svc}.caddyfile"

    if [[ "$DRY_RUN" == "true" ]]; then
      log "[DRY-RUN] would write ${file}"
    else
      mkdir -p "$CADDY_OUT_DIR" || die "Could not create Caddy output directory: ${CADDY_OUT_DIR}"
      log "[CADDY] writing ${file}"
      : > "$file"
      while IFS= read -r fqdn; do
        [[ -z "$fqdn" ]] && continue
        cat >> "$file" <<EOF
${fqdn} {
    reverse_proxy https://${elb}:443 {
        header_up Host ${fqdn}
        header_up X-Forwarded-Proto https
        transport http {
            tls
            tls_insecure_skip_verify
            tls_server_name ${fqdn}
        }
    }
}
EOF
      done <<< "${SERVICE_RECORDS[$svc]}"
    fi
  done

  print_caddy_summary
}

##############################################################################
# MAIN
##############################################################################
usage() {
  cat <<EOF
Usage: $0 <route53|caddy|all> [--dry-run] [--out-dir DIR]

  route53          Sync Route53 A records to point at BASTION_IP
  caddy            Generate per-service Caddyfiles
  all              Do both

Options:
  --dry-run        Preview changes and print summary without applying changes
  --out-dir DIR    Directory to write Caddyfiles to (default: ${CADDY_OUT_DIR})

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
  caddy)   generate_caddyfiles ;;
  all)     sync_route53; generate_caddyfiles ;;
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
# Route53 (A records -> bastion 54.190.162.37, TTL 300):
#   console-ky-cai.apps.ky-cai-cluster.kytest.clouderapartners.click
#   knox.ky-cai-cluster.kytest.clouderapartners.click
#   vault-ky-cai.apps.ky-cai-cluster.kytest.clouderapartners.click
#   console-ky-cde.apps.ky-cde-cluster.kytest.clouderapartners.click
#   knox.ky-cde-cluster.kytest.clouderapartners.click
#   vault-ky-cde.apps.ky-cde-cluster.kytest.clouderapartners.click
#   cdf.console-ky-cdf.apps.ky-cdf-cluster.kytest.clouderapartners.click
#   console-ky-cdf.apps.ky-cdf-cluster.kytest.clouderapartners.click
#   knox.ky-cdf-cluster.kytest.clouderapartners.click
#   vault-ky-cdf.apps.ky-cdf-cluster.kytest.clouderapartners.click
#   ky-cdv.ky-cdv-cluster.kytest.clouderapartners.click
#   knox.ky-cdv-cluster.kytest.clouderapartners.click
#   ky-cdx.ky-cdx-cluster.kytest.clouderapartners.click
#   knox.ky-cdx-cluster.kytest.clouderapartners.click
#   ky-cle-admin.ky-cle-cluster.kytest.clouderapartners.click
#   ky-cle.ky-cle-cluster.kytest.clouderapartners.click
#   knox.ky-cle-cluster.kytest.clouderapartners.click
#   ky-cos-s3.ky-cos.kytest.clouderapartners.click
#   knox.ky-cos.kytest.clouderapartners.click
#   ky-csa-ssb-sse.ky-csa-cluster.kytest.clouderapartners.click
#   knox.ky-csa-cluster.kytest.clouderapartners.click
#   ky-csm-kafka-0-broker.ky-csm-cluster.kytest.clouderapartners.click
#   ky-csm-kafka-1-broker.ky-csm-cluster.kytest.clouderapartners.click
#   ky-csm-kafka-2-broker.ky-csm-cluster.kytest.clouderapartners.click
#   ky-csm-kafka.ky-csm-cluster.kytest.clouderapartners.click
#   ky-csm-surveyor.ky-csm-cluster.kytest.clouderapartners.click
#   knox.ky-csm-cluster.kytest.clouderapartners.click
#   ky-cwo-airflow-api-server.ky-cwo-cluster.kytest.clouderapartners.click
#   knox.ky-cwo-cluster.kytest.clouderapartners.click
#
# Caddy (/etc/caddy/Caddyfile.d/<service>.caddyfile):
#   cai  -> k8s-istioing-defaulta-7df51c9644-063df08cfdd3e169.elb.us-west-2.amazonaws.com
#   cde  -> k8s-istioing-defaulta-74d86681f9-8612b8aee82d5ed0.elb.us-west-2.amazonaws.com
#   cdf  -> k8s-istioing-defaulta-61854d68c6-ba0893f2b0679265.elb.us-west-2.amazonaws.com
#   cdv  -> k8s-istioing-defaulta-6641d0cbfc-ab20d90142c651b5.elb.us-west-2.amazonaws.com
#   cdx  -> k8s-istioing-defaulta-2ea8513876-cb8e1322d0df03cc.elb.us-west-2.amazonaws.com
#   cle  -> k8s-istioing-defaulta-d190bdb7bd-90a9a01ea7260c51.elb.us-west-2.amazonaws.com
#   cos  -> k8s-istioing-defaulta-e2cae4f948-1eb90ca228d766ce.elb.us-west-2.amazonaws.com
#   csa  -> k8s-istioing-defaulta-f5868227ef-3143f7af206fa3a3.elb.us-west-2.amazonaws.com
#   csm  -> k8s-istioing-defaulta-1f7559bfc7-cb4bf75cf709c871.elb.us-west-2.amazonaws.com
#   cwo  -> k8s-istioing-defaulta-17560dba4d-e38bff721b0eda2b.elb.us-west-2.amazonaws.com
#
