#!/usr/bin/env bash
#
# hosted_zone_creation.sh
#
# Creates a public and private Route53 hosted zone for a subdomain, then
# delegates the subdomain from the parent zone via an NS record.
#
# At the end of every run (including --dry-run), prints a provisioning
# summary listing the zones and delegation records that will be / were created.
#
# Usage:
#   ./hosted_zone_creation.sh              # create zones and NS delegation
#   ./hosted_zone_creation.sh --dry-run    # preview and print summary only
#
# Requires: aws cli (configured with Route53 permissions)
#
set -euo pipefail

##############################################################################
# CONFIG
##############################################################################

AWS_REGION="us-west-2"
HOSTED_ZONE_NAME="kytest.clouderapartners.click"
PARENT_HOSTED_ZONE=""                  # auto-detect if blank
VPC_ID="vpc-00279a81c98ec1d98"
VPC_REGION="$AWS_REGION"
PARENT_HOSTED_ZONE_ID=""               # auto-detect if blank
CALLER_REFERENCE="$(date +%s)"
DRY_RUN="false"

PUBLIC_ZONE_ID=""
PRIVATE_ZONE_ID=""
NS_RECORDS=""

##############################################################################
# HELPERS
##############################################################################
log()  { echo "[$(date '+%H:%M:%S')] $*"; }
die()  { echo "ERROR: $*" >&2; exit 1; }

require_bin() {
  command -v "$1" >/dev/null 2>&1 || die "'$1' is required but not installed."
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
  echo ""
  echo "Public hosted zone:"
  echo "  Name:    ${HOSTED_ZONE_NAME}"
  echo "  Zone ID: ${PUBLIC_ZONE_ID:-<will be assigned>}"
  echo "  Type:    public"
  echo ""
  echo "Private hosted zone:"
  echo "  Name:    ${HOSTED_ZONE_NAME}"
  echo "  Zone ID: ${PRIVATE_ZONE_ID:-<will be assigned>}"
  echo "  Type:    private"
  echo "  VPC:     ${VPC_ID} (${VPC_REGION})"
  echo ""
  echo "Parent zone delegation (NS record):"
  echo "  Parent zone: ${PARENT_HOSTED_ZONE:-auto-detect} (${PARENT_HOSTED_ZONE_ID:-auto-detect})"
  echo "  Record:      ${HOSTED_ZONE_NAME}.  NS  TTL 300"
  if [[ -n "$NS_RECORDS" ]]; then
    for ns in $NS_RECORDS; do
      echo "               -> ${ns}"
    done
  else
    echo "               -> <assigned by Route53 after public zone creation>"
  fi
  echo "========================================"
}

resolve_parent_hosted_zone_id() {
  if [[ -n "$PARENT_HOSTED_ZONE_ID" ]]; then
    return
  fi

  if [[ -z "$PARENT_HOSTED_ZONE" ]]; then
    PARENT_HOSTED_ZONE=$(echo "$HOSTED_ZONE_NAME" | cut -d. -f2-)
  fi

  log "Finding parent hosted zone for ${PARENT_HOSTED_ZONE}..."
  PARENT_HOSTED_ZONE_ID=$(
    aws route53 list-hosted-zones \
      --query "HostedZones[?Name=='${PARENT_HOSTED_ZONE}.'].Id | [0]" \
      --output text \
      | sed 's#/hostedzone/##'
  )

  [[ -n "$PARENT_HOSTED_ZONE_ID" && "$PARENT_HOSTED_ZONE_ID" != "None" ]] \
    || die "Parent hosted zone not found for ${PARENT_HOSTED_ZONE}"
  log "Parent hosted zone id: ${PARENT_HOSTED_ZONE_ID}"
}

create_public_zone() {
  log "Creating public hosted zone for ${HOSTED_ZONE_NAME}..."
  if [[ "$DRY_RUN" == "true" ]]; then
    PUBLIC_ZONE_ID="<dry-run>"
    NS_RECORDS="ns-1.awsdns-example.com ns-2.awsdns-example.com"
    log "  (dry-run, no zone created)"
    return
  fi

  PUBLIC_ZONE_ID=$(
    aws route53 create-hosted-zone \
      --name "$HOSTED_ZONE_NAME" \
      --caller-reference "${CALLER_REFERENCE}-public" \
      --hosted-zone-config "Comment=Public ${HOSTED_ZONE_NAME},PrivateZone=false" \
      --query HostedZone.Id \
      --output text \
      | sed 's#/hostedzone/##'
  )
  log "Public zone id: ${PUBLIC_ZONE_ID}"
}

create_private_zone() {
  log "Creating private hosted zone for ${HOSTED_ZONE_NAME}..."
  if [[ "$DRY_RUN" == "true" ]]; then
    PRIVATE_ZONE_ID="<dry-run>"
    log "  (dry-run, no zone created)"
    return
  fi

  PRIVATE_ZONE_ID=$(
    aws route53 create-hosted-zone \
      --name "$HOSTED_ZONE_NAME" \
      --caller-reference "${CALLER_REFERENCE}-private" \
      --hosted-zone-config "Comment=Private ${HOSTED_ZONE_NAME},PrivateZone=true" \
      --vpc "VPCRegion=${VPC_REGION},VPCId=${VPC_ID}" \
      --query HostedZone.Id \
      --output text \
      | sed 's#/hostedzone/##'
  )
  log "Private zone id: ${PRIVATE_ZONE_ID}"
}

fetch_name_servers() {
  if [[ "$DRY_RUN" == "true" ]]; then
    return
  fi

  log "Fetching assigned name servers..."
  NS_RECORDS=$(
    aws route53 get-hosted-zone \
      --id "$PUBLIC_ZONE_ID" \
      --query 'DelegationSet.NameServers' \
      --output text
  )
  log "Name servers: ${NS_RECORDS}"
}

create_delegation_record() {
  log "Creating NS delegation record in parent zone..."
  if [[ "$DRY_RUN" == "true" ]]; then
    log "  (dry-run, no delegation record created)"
    return
  fi

  local tmpfile
  tmpfile=$(mktemp)

  cat > "$tmpfile" <<EOF
{
  "Comment": "Delegate ${HOSTED_ZONE_NAME}",
  "Changes": [
    {
      "Action": "UPSERT",
      "ResourceRecordSet": {
        "Name": "${HOSTED_ZONE_NAME}.",
        "Type": "NS",
        "TTL": 300,
        "ResourceRecords": [
EOF

  local first=1
  for ns in $NS_RECORDS; do
    if [[ $first -eq 0 ]]; then
      echo "," >> "$tmpfile"
    fi
    first=0
    printf '          { "Value": "%s" }' "$ns" >> "$tmpfile"
  done

  cat >> "$tmpfile" <<EOF

        ]
      }
    }
  ]
}
EOF

  aws route53 change-resource-record-sets \
    --hosted-zone-id "$PARENT_HOSTED_ZONE_ID" \
    --change-batch "file://${tmpfile}"

  rm -f "$tmpfile"
  log "Delegation record submitted."
}

run() {
  require_bin aws
  resolve_parent_hosted_zone_id
  create_public_zone
  create_private_zone
  fetch_name_servers
  create_delegation_record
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

  Create public and private hosted zones and delegate from the parent zone.
  Prints a provisioning summary at the end of every run.

Options:
  --dry-run    Preview changes and print summary without applying changes
EOF
      exit 0
      ;;
    *) die "Unknown option: $1 (try --help)" ;;
  esac
done

run
log "Done."

##############################################################################
# Expected outcomes
# Reference only — not executed.
##############################################################################
#
# Public hosted zone:
#   Name:    kytest.clouderapartners.click
#   Type:    public
#
# Private hosted zone:
#   Name:    kytest.clouderapartners.click
#   Type:    private
#   VPC:     vpc-00279a81c98ec1d98 (us-west-2)
#
# Parent zone delegation:
#   clouderapartners.click.  NS  kytest.clouderapartners.click.  TTL 300
#   -> (Route53-assigned name servers for the new public zone)
#
