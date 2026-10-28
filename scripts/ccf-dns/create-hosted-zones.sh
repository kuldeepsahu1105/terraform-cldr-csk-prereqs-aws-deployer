#!/usr/bin/env bash
# Creates or reuses matching public and private Route53 hosted zones, associates
# the private zone with a VPC, and UPSERTs NS delegation in the public parent.
#
# Run with --dry-run first to discover zones and preview changes. Add --yes only
# for the reviewed creation/delegation run. This script has no route53/caddy/all
# mode because every operation is a hosted-zone lifecycle operation.
set -euo pipefail

DRY_RUN=false
CONFIRM=false
ZONE_NAME=""
VPC_ID=""
VPC_REGION=""
PARENT_ZONE_NAME=""
PARENT_ZONE_ID=""
PUBLIC_ZONE_ID=""
PRIVATE_ZONE_ID=""
TTL=300
AWS_PROFILE=""

log() { printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Creates or reuses exact-match public and private Route53 zones, associates the
private zone with a VPC, and UPSERTs delegation in an existing public parent.

Usage:
  create-hosted-zones.sh --zone-name DOMAIN --vpc-id VPC_ID
    --vpc-region REGION [options]

Creates or reuses one exact-match public and private Route53 hosted zone, then
UPSERTs delegation in an existing public parent zone.

Required:
  --zone-name DOMAIN        Child zone name to create or reuse
  --vpc-id VPC_ID           VPC associated with the private zone
  --vpc-region REGION       Region containing the VPC

Options:
  --parent-zone-name DOMAIN Explicit parent zone name (default: remove first label)
  --parent-zone-id ID       Explicit public parent zone ID
  --public-zone-id ID       Select an existing public child zone if duplicates exist
  --private-zone-id ID      Select an existing private child zone if duplicates exist
  --ttl SECONDS             Delegation TTL (default: 300)
  --profile PROFILE         AWS CLI named profile; normal AWS resolution is the default
  --yes                     Authorize zone creation and delegation writes
  --dry-run                 Resolve existing resources and preview without writes
  -h, --help                Show this help

Without --yes, any required write fails explicitly. Existing exact-match zones
are reused. If multiple matching zones exist, pass the corresponding zone ID.

Examples:
  # Read-only discovery and change preview.
  create-hosted-zones.sh \
    --zone-name ccf.example.com \
    --vpc-id vpc-0123456789abcdef0 \
    --vpc-region us-east-1 \
    --dry-run

  # Create missing zones and UPSERT parent NS delegation after review.
  create-hosted-zones.sh \
    --zone-name ccf.example.com \
    --vpc-id vpc-0123456789abcdef0 \
    --vpc-region us-east-1 \
    --parent-zone-id Z0123456789EXAMPLE \
    --yes

Safety:
  Dry-run still performs AWS read calls. Use normal AWS profile, SSO, web
  identity, environment, or instance-role credentials; --profile selects a
  named profile. Never place access keys in arguments. Do not use this script
  for zones also managed by Terraform state.

Where to run:
  Any trusted workstation, CI runner, or administration host with AWS network
  access, AWS CLI credentials, and permission to manage the intended zones.
  It does not need to run on the bastion or Caddy host.
EOF
}

require_value() {
  [[ $# -ge 2 && -n "$2" ]] || die "$1 requires a value."
}

normalize_domain() {
  local value="${1%.}"
  printf '%s' "${value,,}"
}

validate_domain() {
  [[ "$1" =~ ^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] \
    || die "Invalid DNS name: $1"
}

validate_zone_id() {
  [[ "$1" =~ ^Z[A-Z0-9]+$ ]] || die "Invalid Route53 hosted zone ID: $1"
}

validate_positive_integer() {
  [[ "$1" =~ ^[1-9][0-9]*$ ]] || die "Expected a positive integer, got: $1"
}

AWS_ARGS=()
aws_cli() {
  command aws "${AWS_ARGS[@]}" "$@"
}

zone_ids_by_type() {
  local name="$1"
  local private="$2"
  aws_cli route53 list-hosted-zones-by-name \
    --dns-name "${name}." \
    --query "HostedZones[?Name=='${name}.' && Config.PrivateZone==\`${private}\`].Id" \
    --output text | tr '\t' '\n' | sed -e '/^$/d' -e 's|^/hostedzone/||'
}

validate_zone() {
  local id="$1"
  local expected_private="$2"
  local expected_name="$3"
  local actual_name actual_private

  actual_name="$(aws_cli route53 get-hosted-zone --id "$id" --query 'HostedZone.Name' --output text)"
  actual_private="$(aws_cli route53 get-hosted-zone --id "$id" --query 'HostedZone.Config.PrivateZone' --output text)"
  actual_name="$(normalize_domain "$actual_name")"

  [[ "$actual_name" == "$expected_name" ]] \
    || die "Zone $id is named $actual_name, expected $expected_name."
  [[ "${actual_private,,}" == "$expected_private" ]] \
    || die "Zone $id has PrivateZone=$actual_private, expected $expected_private."
}

resolve_unique_zone() {
  local name="$1"
  local private="$2"
  local explicit_id="$3"
  local description="$4"
  local -a ids=()

  if [[ -n "$explicit_id" ]]; then
    validate_zone_id "$explicit_id"
    validate_zone "$explicit_id" "$private" "$name"
    printf '%s' "$explicit_id"
    return
  fi

  while IFS= read -r id; do
    [[ -n "$id" ]] && ids+=("$id")
  done < <(zone_ids_by_type "$name" "$private")

  case "${#ids[@]}" in
    0) return 0 ;;
    1) printf '%s' "${ids[0]}" ;;
    *) die "Multiple exact-match ${description} zones exist for ${name}; pass an explicit zone ID." ;;
  esac
}

create_public_zone() {
  local caller_reference
  caller_reference="ccf-dns-public-$(date +%s)-$$"
  aws_cli route53 create-hosted-zone \
    --name "$ZONE_NAME" \
    --caller-reference "$caller_reference" \
    --hosted-zone-config "Comment=CCF public zone ${ZONE_NAME},PrivateZone=false" \
    --query 'HostedZone.Id' \
    --output text | sed 's|^/hostedzone/||'
}

create_private_zone() {
  local caller_reference
  caller_reference="ccf-dns-private-$(date +%s)-$$"
  aws_cli route53 create-hosted-zone \
    --name "$ZONE_NAME" \
    --caller-reference "$caller_reference" \
    --hosted-zone-config "Comment=CCF private zone ${ZONE_NAME},PrivateZone=true" \
    --vpc "VPCRegion=${VPC_REGION},VPCId=${VPC_ID}" \
    --query 'HostedZone.Id' \
    --output text | sed 's|^/hostedzone/||'
}

main() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --zone-name) require_value "$@"; ZONE_NAME="$2"; shift 2 ;;
      --vpc-id) require_value "$@"; VPC_ID="$2"; shift 2 ;;
      --vpc-region) require_value "$@"; VPC_REGION="$2"; shift 2 ;;
      --parent-zone-name) require_value "$@"; PARENT_ZONE_NAME="$2"; shift 2 ;;
      --parent-zone-id) require_value "$@"; PARENT_ZONE_ID="$2"; shift 2 ;;
      --public-zone-id) require_value "$@"; PUBLIC_ZONE_ID="$2"; shift 2 ;;
      --private-zone-id) require_value "$@"; PRIVATE_ZONE_ID="$2"; shift 2 ;;
      --ttl) require_value "$@"; TTL="$2"; shift 2 ;;
      --profile) require_value "$@"; AWS_PROFILE="$2"; shift 2 ;;
      --yes) CONFIRM=true; shift ;;
      --dry-run) DRY_RUN=true; shift ;;
      -h|--help) usage; exit 0 ;;
      *) die "Unknown option: $1 (try --help)" ;;
    esac
  done

  [[ -n "$ZONE_NAME" ]] || die "--zone-name is required."
  [[ -n "$VPC_ID" ]] || die "--vpc-id is required."
  [[ -n "$VPC_REGION" ]] || die "--vpc-region is required."
  ZONE_NAME="$(normalize_domain "$ZONE_NAME")"
  validate_domain "$ZONE_NAME"
  [[ "$VPC_ID" =~ ^vpc-[a-fA-F0-9]+$ ]] || die "Invalid VPC ID: $VPC_ID"
  [[ "$VPC_REGION" =~ ^[a-z]{2}(-gov)?-[a-z]+-[0-9]+$ ]] || die "Invalid AWS region: $VPC_REGION"
  validate_positive_integer "$TTL"
  command -v aws >/dev/null 2>&1 || die "'aws' is required."
  [[ -z "$AWS_PROFILE" ]] || AWS_ARGS=(--profile "$AWS_PROFILE")

  if [[ -z "$PARENT_ZONE_NAME" ]]; then
    [[ "$ZONE_NAME" == *.* ]] || die "Cannot derive a parent zone from $ZONE_NAME."
    PARENT_ZONE_NAME="${ZONE_NAME#*.}"
  fi
  PARENT_ZONE_NAME="$(normalize_domain "$PARENT_ZONE_NAME")"
  validate_domain "$PARENT_ZONE_NAME"
  [[ "$ZONE_NAME" == *".${PARENT_ZONE_NAME}" ]] \
    || die "Zone $ZONE_NAME is not a child of parent $PARENT_ZONE_NAME."

  PARENT_ZONE_ID="$(resolve_unique_zone "$PARENT_ZONE_NAME" false "$PARENT_ZONE_ID" "public parent")"
  [[ -n "$PARENT_ZONE_ID" ]] || die "No exact-match public parent zone found for $PARENT_ZONE_NAME."

  PUBLIC_ZONE_ID="$(resolve_unique_zone "$ZONE_NAME" false "$PUBLIC_ZONE_ID" "public child")"
  PRIVATE_ZONE_ID="$(resolve_unique_zone "$ZONE_NAME" true "$PRIVATE_ZONE_ID" "private child")"

  if [[ -z "$PUBLIC_ZONE_ID" ]]; then
    if "$DRY_RUN"; then
      log "[DRY-RUN] would create public zone ${ZONE_NAME}"
      PUBLIC_ZONE_ID="<new-public-zone>"
    else
      "$CONFIRM" || die "Public zone is missing; rerun with --yes to create it."
      log "Creating public zone ${ZONE_NAME}..."
      PUBLIC_ZONE_ID="$(create_public_zone)"
    fi
  else
    log "Reusing public zone ${PUBLIC_ZONE_ID}."
  fi

  if [[ -z "$PRIVATE_ZONE_ID" ]]; then
    if "$DRY_RUN"; then
      log "[DRY-RUN] would create private zone ${ZONE_NAME} in ${VPC_ID} (${VPC_REGION})"
      PRIVATE_ZONE_ID="<new-private-zone>"
    else
      "$CONFIRM" || die "Private zone is missing; rerun with --yes to create it."
      log "Creating private zone ${ZONE_NAME}..."
      PRIVATE_ZONE_ID="$(create_private_zone)"
    fi
  else
    log "Reusing private zone ${PRIVATE_ZONE_ID}."
  fi

  if "$DRY_RUN"; then
    log "[DRY-RUN] would UPSERT ${ZONE_NAME}. NS delegation in public parent ${PARENT_ZONE_ID}."
  else
    "$CONFIRM" || die "Delegation is a write; rerun with --yes."
    command -v jq >/dev/null 2>&1 || die "'jq' is required to build the delegation change."
    mapfile -t name_servers < <(
      aws_cli route53 get-hosted-zone \
        --id "$PUBLIC_ZONE_ID" \
        --query 'DelegationSet.NameServers[]' \
        --output text | tr '\t' '\n'
    )
    [[ "${#name_servers[@]}" -gt 0 ]] || die "No name servers returned for public zone $PUBLIC_ZONE_ID."

    local change_batch
    change_batch="$(printf '%s\n' "${name_servers[@]}" | command jq -Rsc \
      --arg name "${ZONE_NAME}." \
      --argjson ttl "$TTL" \
      'split("\n") | map(select(length > 0) | {Value: .}) |
       {Comment: "Delegate CCF child zone", Changes: [{Action: "UPSERT",
       ResourceRecordSet: {Name: $name, Type: "NS", TTL: $ttl, ResourceRecords: .}}]}')"
    aws_cli route53 change-resource-record-sets \
      --hosted-zone-id "$PARENT_ZONE_ID" \
      --change-batch "$change_batch" >/dev/null
    log "Submitted delegation UPSERT."
  fi

  printf '\nPublic zone:  %s (%s)\nPrivate zone: %s (%s, %s)\nParent zone:  %s (%s)\n' \
    "$ZONE_NAME" "$PUBLIC_ZONE_ID" "$ZONE_NAME" "$PRIVATE_ZONE_ID" "$VPC_ID" \
    "$PARENT_ZONE_NAME" "$PARENT_ZONE_ID"
}

main "$@"
