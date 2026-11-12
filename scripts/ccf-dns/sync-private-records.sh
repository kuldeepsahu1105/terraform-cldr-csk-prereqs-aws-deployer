#!/usr/bin/env bash
# Manages private Route53 A ALIAS records for CCF or nested AWC FQDNs, targeting
# an internal NLB and its canonical hosted-zone ID.
#
# This script performs Route53 synchronization only (there is no Caddy mode).
# Run with --dry-run first to review the resolved private zone, NLB target,
# and CREATE/UPSERT/SKIP decisions.
set -euo pipefail

BASE_DOMAIN=""
PREFIX=""
REGION=""
NLB_DNS=""
PRIVATE_HOSTED_ZONE_ID=""
NLB_HOSTED_ZONE_ID=""
AWS_PROFILE=""
DRY_RUN=false
RECORD_LABELS=()
RECORD_FQDNS=()
DEFAULT_RECORD_LABELS=(app api hub grafana prometheus eks-proxy tekton agent storybook)

log() { printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Creates or updates private Route53 A ALIAS records for CCF service names,
pointing them at an internal Network Load Balancer.

Usage:
  sync-private-records.sh --base-domain DOMAIN --prefix LABEL --region REGION
    --nlb-dns HOSTNAME [options]

Creates or updates private Route53 A ALIAS records for CCF services.

Required:
  --base-domain DOMAIN       Private zone containing the CCF records
  --prefix LABEL             CCF cluster DNS label unless --fqdn is supplied
  --region REGION            Region containing the NLB
  --nlb-dns HOSTNAME         Exact NLB DNS name

Options:
  --private-zone-id ID       Use this private zone ID without discovery
  --nlb-hosted-zone-id ID    Avoid ELBv2 discovery when already known
  --record LABEL             Service label; repeat to replace the default list
  --fqdn FQDN                Full record name; repeat for nested/AWC aliases
  --profile PROFILE          AWS CLI named profile; normal AWS resolution is default
  --yes                      Accepted for backward compatibility; no effect
  --dry-run                  Query and preview without writes
  -h, --help                 Show this help

Examples:
  # Preview the default CCF private aliases.
  sync-private-records.sh \
    --base-domain example.com \
    --prefix ccf \
    --region us-east-1 \
    --nlb-dns internal.example.com \
    --dry-run

  # Apply nested AWC aliases after reviewing a dry-run.
  sync-private-records.sh \
    --base-domain example.com \
    --region us-east-1 \
    --nlb-dns internal.example.com \
    --fqdn console.awc.example.com \
    --fqdn knox.awc.example.com \
    --private-zone-id Z0123456789EXAMPLE

Safety:
  Dry-run still performs Route53 and ELBv2 read calls. Without --dry-run,
  Route53 changes are submitted without an additional confirmation.
  Use --nlb-hosted-zone-id to avoid discovery when the canonical zone is known.
  AWS credentials use normal CLI environment, config, SSO, role, or web-
  identity resolution; --profile selects a named profile. Do not manage the
  same records with Terraform.

Where to run:
  Any trusted AWS-authenticated workstation, CI runner, or administration host
  that can call Route53 and ELBv2. It does not need private network reachability
  to the NLB and does not need to run on the bastion or Caddy host.
EOF
}

require_value() {
  [[ $# -ge 2 && -n "$2" ]] || die "$1 requires a value."
}

lowercase() {
  printf '%s' "$1" | LC_ALL=C tr 'A-Z' 'a-z'
}

normalize_domain() {
  lowercase "${1%.}"
}

validate_domain() {
  [[ "$1" =~ ^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] \
    || die "Invalid DNS name: $1"
}

validate_label() {
  [[ "$1" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] || die "Invalid DNS label: $1"
}

AWS_ARGS=()
aws_cli() {
  command aws ${AWS_ARGS[@]+"${AWS_ARGS[@]}"} "$@"
}

resolve_private_zone() {
  if [[ -n "$PRIVATE_HOSTED_ZONE_ID" ]]; then
    [[ "$PRIVATE_HOSTED_ZONE_ID" =~ ^Z[A-Z0-9]+$ ]] || die "Invalid hosted zone ID: $PRIVATE_HOSTED_ZONE_ID"
    local zone_name private
    zone_name="$(aws_cli route53 get-hosted-zone --id "$PRIVATE_HOSTED_ZONE_ID" --query 'HostedZone.Name' --output text)"
    private="$(aws_cli route53 get-hosted-zone --id "$PRIVATE_HOSTED_ZONE_ID" --query 'HostedZone.Config.PrivateZone' --output text)"
    [[ "$(normalize_domain "$zone_name")" == "$BASE_DOMAIN" && "$(lowercase "$private")" == "true" ]] \
      || die "Hosted zone $PRIVATE_HOSTED_ZONE_ID is not the private zone for $BASE_DOMAIN."
    return
  fi

  local -a ids=()
  while IFS= read -r id; do
    [[ -n "$id" ]] && ids+=("${id#/hostedzone/}")
  done < <(
    aws_cli route53 list-hosted-zones-by-name \
      --dns-name "${BASE_DOMAIN}." \
      --query "HostedZones[?Name=='${BASE_DOMAIN}.' && Config.PrivateZone==\`true\`].Id" \
      --output text | tr '\t' '\n'
  )
  [[ "${#ids[@]}" -gt 0 ]] || die "No exact-match private zone found for $BASE_DOMAIN."
  [[ "${#ids[@]}" -eq 1 ]] || die "Multiple private zones match $BASE_DOMAIN; pass --private-zone-id."
  PRIVATE_HOSTED_ZONE_ID="${ids[0]}"
}

resolve_nlb_zone() {
  if [[ -n "$NLB_HOSTED_ZONE_ID" ]]; then
    [[ "$NLB_HOSTED_ZONE_ID" =~ ^Z[A-Z0-9]+$ ]] || die "Invalid NLB hosted zone ID: $NLB_HOSTED_ZONE_ID"
    return
  fi
  local result
  result="$(aws_cli elbv2 describe-load-balancers \
    --region "$REGION" \
    --query "LoadBalancers[?DNSName=='${NLB_DNS}'].CanonicalHostedZoneId" \
    --output text)"
  [[ -n "$result" && "$result" != "None" ]] || die "Could not resolve NLB $NLB_DNS in $REGION."
  [[ "$result" != *$'\t'* ]] || die "Multiple load balancers matched $NLB_DNS."
  NLB_HOSTED_ZONE_ID="$result"
}

record_fqdns() {
  local label
  for label in ${RECORD_LABELS[@]+"${RECORD_LABELS[@]}"}; do
    printf '%s.%s.%s\n' "$label" "$PREFIX" "$BASE_DOMAIN"
  done
  if [[ "${#RECORD_FQDNS[@]}" -gt 0 ]]; then
    printf '%s\n' "${RECORD_FQDNS[@]}"
  fi
}

main() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --base-domain) require_value "$@"; BASE_DOMAIN="$2"; shift 2 ;;
      --prefix) require_value "$@"; PREFIX="$2"; shift 2 ;;
      --region) require_value "$@"; REGION="$2"; shift 2 ;;
      --nlb-dns) require_value "$@"; NLB_DNS="$2"; shift 2 ;;
      --private-zone-id) require_value "$@"; PRIVATE_HOSTED_ZONE_ID="$2"; shift 2 ;;
      --nlb-hosted-zone-id) require_value "$@"; NLB_HOSTED_ZONE_ID="$2"; shift 2 ;;
      --record) require_value "$@"; RECORD_LABELS+=("$2"); shift 2 ;;
      --fqdn) require_value "$@"; RECORD_FQDNS+=("$2"); shift 2 ;;
      --profile) require_value "$@"; AWS_PROFILE="$2"; shift 2 ;;
      --yes) shift ;;
      --dry-run) DRY_RUN=true; shift ;;
      -h|--help) usage; exit 0 ;;
      *) die "Unknown option: $1 (try --help)" ;;
    esac
  done

  [[ -n "$BASE_DOMAIN" ]] || die "--base-domain is required."
  if [[ "${#RECORD_FQDNS[@]}" -eq 0 ]]; then
    [[ -n "$PREFIX" ]] || die "--prefix is required unless --fqdn is supplied."
  fi
  [[ -n "$REGION" ]] || die "--region is required."
  [[ -n "$NLB_DNS" ]] || die "--nlb-dns is required."
  BASE_DOMAIN="$(normalize_domain "$BASE_DOMAIN")"
  PREFIX="$(lowercase "$PREFIX")"
  NLB_DNS="$(normalize_domain "$NLB_DNS")"
  validate_domain "$BASE_DOMAIN"
  validate_domain "$NLB_DNS"
  [[ -z "$PREFIX" ]] || validate_label "$PREFIX"
  [[ "$REGION" =~ ^[a-z]{2}(-gov)?-[a-z]+-[0-9]+$ ]] || die "Invalid AWS region: $REGION"
  if [[ "${#RECORD_LABELS[@]}" -eq 0 && "${#RECORD_FQDNS[@]}" -eq 0 ]]; then
    RECORD_LABELS=("${DEFAULT_RECORD_LABELS[@]}")
  fi
  local label
  for label in ${RECORD_LABELS[@]+"${RECORD_LABELS[@]}"}; do validate_label "$label"; done
  local index
  for index in "${!RECORD_FQDNS[@]}"; do
    RECORD_FQDNS[$index]="$(normalize_domain "${RECORD_FQDNS[$index]}")"
    validate_domain "${RECORD_FQDNS[$index]}"
  done
  [[ -z "$AWS_PROFILE" ]] || AWS_ARGS=(--profile "$AWS_PROFILE")

  command -v aws >/dev/null 2>&1 || die "'aws' is required."
  command -v jq >/dev/null 2>&1 || die "'jq' is required."
  resolve_private_zone
  resolve_nlb_zone

  local fqdn existing desired action alias_dns alias_zone
  while IFS= read -r fqdn; do
    existing="$(aws_cli route53 list-resource-record-sets \
      --hosted-zone-id "$PRIVATE_HOSTED_ZONE_ID" \
      --query "ResourceRecordSets[?Name=='${fqdn}.' && Type=='A']" \
      --output json)"
    alias_dns="$(command jq -r '.[0].AliasTarget.DNSName // empty' <<< "$existing" | sed 's/\.$//')"
    alias_zone="$(command jq -r '.[0].AliasTarget.HostedZoneId // empty' <<< "$existing")"
    if [[ "$(command jq 'length' <<< "$existing")" -eq 1 &&
          "$alias_dns" == "$NLB_DNS" && "$alias_zone" == "$NLB_HOSTED_ZONE_ID" ]]; then
      log "[SKIP] ${fqdn} already ALIAS ${NLB_DNS}"
      continue
    fi

    action="UPSERT"
    [[ "$(command jq 'length' <<< "$existing")" -eq 0 ]] && action="CREATE"
    log "[${action}] ${fqdn} -> ALIAS ${NLB_DNS}"
    desired="$(command jq -n \
      --arg action "$action" --arg name "${fqdn}." --arg dns "$NLB_DNS" --arg zone "$NLB_HOSTED_ZONE_ID" \
      '{Comment: "Managed by scripts/ccf-dns/sync-private-records.sh",
        Changes: [{Action: $action, ResourceRecordSet: {Name: $name, Type: "A",
        AliasTarget: {HostedZoneId: $zone, DNSName: $dns, EvaluateTargetHealth: true}}}]}')"
    if "$DRY_RUN"; then
      log "  dry-run: no change submitted"
    else
      aws_cli route53 change-resource-record-sets \
        --hosted-zone-id "$PRIVATE_HOSTED_ZONE_ID" \
        --change-batch "$desired" >/dev/null
    fi
  done < <(record_fqdns)

  if "$DRY_RUN"; then
    printf '\nPlanned provisioning summary (dry-run; no changes applied)\n'
  else
    printf '\nProvisioning summary\n'
  fi
  printf 'Zone: private %s (%s)\nTarget: ALIAS -> %s\n' "$BASE_DOMAIN" "$PRIVATE_HOSTED_ZONE_ID" "$NLB_DNS"
  while IFS= read -r fqdn; do
    printf '  %s  A ALIAS -> %s\n' "$fqdn" "$NLB_DNS"
  done < <(record_fqdns)
}

main "$@"
