#!/usr/bin/env bash
# Manages public CCF/AWC A records that point to a bastion and generates Caddy
# reverse-proxy snippets targeting an internal NLB/ELB.
#
# Modes:
#   route53  Preview or sync Route53 A records only.
#   caddy    Generate the Caddy snippet only; live output validates/reloads.
#   all      Run Route53 synchronization followed by Caddy generation.
#
# Start with `all ... --dry-run` to review changes before writing.
# TLS verification stays enabled unless --tls-insecure-skip-verify is explicit.
set -euo pipefail

MODE=""
BASE_DOMAIN=""
PREFIX=""
BASTION_IP=""
NLB_DNS=""
HOSTED_ZONE_ID=""
TTL=300
DRY_RUN=false
AWS_PROFILE=""
CADDY_OUT_DIR="${CCF_CADDY_LIVE_DIR:-/etc/caddy/Caddyfile.d}"
CADDY_FILE_NAME="ccf.caddyfile"
CADDY_MAIN_CONFIG="${CCF_CADDY_MAIN_CONFIG:-/etc/caddy/Caddyfile}"
CADDY_SERVICE="${CCF_CADDY_SERVICE:-caddy}"
TLS_INSECURE_SKIP_VERIFY=false
DEFER_RELOAD=false
RECORD_LABELS=()
RECORD_FQDNS=()
DEFAULT_RECORD_LABELS=(app api hub grafana prometheus eks-proxy tekton agent storybook)

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

log() { printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Synchronizes public service A records to a bastion and/or generates Caddy
reverse-proxy routes from those names to an internal ELB/NLB.

Usage:
  sync-public-records.sh <route53|caddy|all> --base-domain DOMAIN
    --prefix LABEL [mode-specific options]

Required:
  --base-domain DOMAIN      Public zone containing the CCF records
  --prefix LABEL            CCF cluster DNS label unless --fqdn is supplied

Required by mode:
  route53: --bastion-ip IPv4
  caddy:   --nlb-dns HOSTNAME
  all:     --bastion-ip IPv4 --nlb-dns HOSTNAME

Options:
  --hosted-zone-id ID       Use this public zone ID without discovery
  --record LABEL            Service label; repeat to replace the default list
  --fqdn FQDN               Full record name; repeat for nested/AWC service names
  --ttl SECONDS             Public A-record TTL (default: 300)
  --out-dir DIR             Caddy snippet directory
  --caddy-file NAME         Generated snippet name (default: ccf.caddyfile)
  --caddy-main-config FILE  Main config validated before live reload
  --caddy-service NAME      systemd service to reload (default: caddy)
  --tls-insecure-skip-verify
                            Disable upstream TLS verification. This is insecure
                            and is never enabled unless explicitly requested.
  --defer-reload            Write a live snippet without validating/reloading;
                            intended for a wrapper that reloads once after
                            generating multiple snippets
  --profile PROFILE         AWS CLI named profile; normal AWS resolution is default
  --yes                     Accepted for backward compatibility; no effect
  --dry-run                 Query and preview without writes or Caddy reload
  -h, --help                Show this help

Writing to CCF_CADDY_LIVE_DIR (default /etc/caddy/Caddyfile.d) validates the
main Caddyfile and runs systemctl reload once so changes take effect. Other
output directories only generate files and require later deployment/reload.

Examples:
  # Preview public CCF records and Caddy without writes or reload.
  sync-public-records.sh all \
    --base-domain example.com \
    --prefix ccf \
    --bastion-ip 192.0.2.10 \
    --nlb-dns internal.example.com \
    --dry-run

  # Apply Route53 records after reviewing the dry-run.
  sync-public-records.sh route53 \
    --base-domain example.com \
    --prefix ccf \
    --bastion-ip 192.0.2.10 \
    --hosted-zone-id Z0123456789EXAMPLE

Safety:
  Dry-run performs AWS reads but makes no Route53 changes, file writes, or
  reloads. Without --dry-run, Route53 changes are submitted without an
  additional confirmation. AWS credentials use normal CLI
  environment, config, SSO, role, or web-identity resolution; --profile selects
  a named profile. TLS verification is enabled by default;
  --tls-insecure-skip-verify permits man-in-the-middle attacks and is only a
  temporary exception. Do not manage the same records with Terraform.

Where to run:
  route53 mode may run from any trusted AWS-authenticated workstation or
  runner. caddy/all with a custom --out-dir may generate files anywhere.
  Live output and reload must run on the bastion or other host that runs Caddy,
  imports CCF_CADDY_LIVE_DIR, and permits writing, validation, and systemctl.
  Dry-run and custom-output files do not become active until an operator deploys
  them to the imported live directory and validates/reloads Caddy.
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

validate_ipv4() {
  local ip="$1"
  local -a octets
  IFS='.' read -r -a octets <<< "$ip"
  [[ "${#octets[@]}" -eq 4 ]] || die "Invalid IPv4 address: $ip"
  local octet
  for octet in "${octets[@]}"; do
    [[ "$octet" =~ ^[0-9]{1,3}$ ]] || die "Invalid IPv4 address: $ip"
    ((10#$octet <= 255)) || die "Invalid IPv4 address: $ip"
  done
}

AWS_ARGS=()
aws_cli() {
  command aws ${AWS_ARGS[@]+"${AWS_ARGS[@]}"} "$@"
}

resolve_public_zone() {
  if [[ -n "$HOSTED_ZONE_ID" ]]; then
    [[ "$HOSTED_ZONE_ID" =~ ^Z[A-Z0-9]+$ ]] || die "Invalid hosted zone ID: $HOSTED_ZONE_ID"
    local zone_name private
    zone_name="$(aws_cli route53 get-hosted-zone --id "$HOSTED_ZONE_ID" --query 'HostedZone.Name' --output text)"
    private="$(aws_cli route53 get-hosted-zone --id "$HOSTED_ZONE_ID" --query 'HostedZone.Config.PrivateZone' --output text)"
    [[ "$(normalize_domain "$zone_name")" == "$BASE_DOMAIN" && "$(lowercase "$private")" == "false" ]] \
      || die "Hosted zone $HOSTED_ZONE_ID is not the public zone for $BASE_DOMAIN."
    return
  fi

  local -a ids=()
  while IFS= read -r id; do
    [[ -n "$id" ]] && ids+=("${id#/hostedzone/}")
  done < <(
    aws_cli route53 list-hosted-zones-by-name \
      --dns-name "${BASE_DOMAIN}." \
      --query "HostedZones[?Name=='${BASE_DOMAIN}.' && Config.PrivateZone==\`false\`].Id" \
      --output text | tr '\t' '\n'
  )
  [[ "${#ids[@]}" -gt 0 ]] || die "No exact-match public zone found for $BASE_DOMAIN."
  [[ "${#ids[@]}" -eq 1 ]] || die "Multiple public zones match $BASE_DOMAIN; pass --hosted-zone-id."
  HOSTED_ZONE_ID="${ids[0]}"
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

sync_route53() {
  command -v aws >/dev/null 2>&1 || die "'aws' is required."
  command -v jq >/dev/null 2>&1 || die "'jq' is required."
  resolve_public_zone

  local fqdn existing desired action
  while IFS= read -r fqdn; do
    existing="$(aws_cli route53 list-resource-record-sets \
      --hosted-zone-id "$HOSTED_ZONE_ID" \
      --query "ResourceRecordSets[?Name=='${fqdn}.' && Type=='A']" \
      --output json)"
    if [[ "$(command jq 'length' <<< "$existing")" -eq 1 ]] &&
       [[ "$(command jq -r '.[0].AliasTarget // empty' <<< "$existing")" == "" ]] &&
       [[ "$(command jq -r '.[0].TTL // empty' <<< "$existing")" == "$TTL" ]] &&
       [[ "$(command jq -r '.[0].ResourceRecords | length' <<< "$existing")" -eq 1 ]] &&
       [[ "$(command jq -r '.[0].ResourceRecords[0].Value' <<< "$existing")" == "$BASTION_IP" ]]; then
      log "[SKIP] ${fqdn} already A ${BASTION_IP} TTL ${TTL}"
      continue
    fi

    action="UPSERT"
    [[ "$(command jq 'length' <<< "$existing")" -eq 0 ]] && action="CREATE"
    log "[${action}] ${fqdn} -> A ${BASTION_IP}"
    desired="$(command jq -n \
      --arg action "$action" --arg name "${fqdn}." --arg value "$BASTION_IP" --argjson ttl "$TTL" \
      '{Comment: "Managed by scripts/ccf-dns/sync-public-records.sh",
        Changes: [{Action: $action, ResourceRecordSet:
          {Name: $name, Type: "A", TTL: $ttl, ResourceRecords: [{Value: $value}]}}]}')"
    if "$DRY_RUN"; then
      log "  dry-run: no change submitted"
    else
      aws_cli route53 change-resource-record-sets \
        --hosted-zone-id "$HOSTED_ZONE_ID" \
        --change-batch "$desired" >/dev/null
    fi
  done < <(record_fqdns)

  if "$DRY_RUN"; then
    printf '\nPlanned Route53 summary (dry-run; no changes applied)\n'
  else
    printf '\nRoute53 provisioning summary\n'
  fi
  printf 'Zone: public %s (%s)\nTarget: A -> %s TTL %s\n' "$BASE_DOMAIN" "$HOSTED_ZONE_ID" "$BASTION_IP" "$TTL"
  while IFS= read -r fqdn; do
    printf '  %s  A %s\n' "$fqdn" "$BASTION_IP"
  done < <(record_fqdns)
}

write_caddy_block() {
  local fqdn="$1"
  cat <<EOF
${fqdn} {
    reverse_proxy https://${NLB_DNS}:443 {
        header_up Host ${fqdn}
        header_up X-Forwarded-Proto https
        transport http {
            tls
            tls_server_name ${fqdn}
EOF
  if "$TLS_INSECURE_SKIP_VERIFY"; then
    printf '            tls_insecure_skip_verify\n'
  fi
  cat <<'EOF'
        }
    }
}

EOF
}

generate_caddyfile() {
  local file="${CADDY_OUT_DIR%/}/${CADDY_FILE_NAME}"
  if "$DRY_RUN"; then
    log "[DRY-RUN] would write ${file}"
  else
    mkdir -p "$CADDY_OUT_DIR"
    local temporary
    temporary="$(mktemp "${CADDY_OUT_DIR%/}/.${CADDY_FILE_NAME}.XXXXXX")"
    trap 'rm -f "$temporary"' RETURN
    local fqdn
    while IFS= read -r fqdn; do
      write_caddy_block "$fqdn" >> "$temporary"
    done < <(record_fqdns)
    chmod 0644 "$temporary"
    mv "$temporary" "$file"
    trap - RETURN
    log "Wrote ${file}."

    if [[ "${CADDY_OUT_DIR%/}" == "${CCF_CADDY_LIVE_DIR:-/etc/caddy/Caddyfile.d}" ]] && ! "$DEFER_RELOAD"; then
      # shellcheck source=lib/caddy-reload.sh
      source "${SCRIPT_DIR}/lib/caddy-reload.sh"
      reload_caddy "$CADDY_MAIN_CONFIG" "$CADDY_SERVICE"
    fi
  fi

  if "$DRY_RUN"; then
    printf '\nPlanned Caddy summary (dry-run; no changes applied)\n'
  else
    printf '\nCaddy provisioning summary\n'
  fi
  printf 'File: %s\nTarget: reverse_proxy -> https://%s:443\n' "$file" "$NLB_DNS"
  local fqdn
  while IFS= read -r fqdn; do
    printf '  %s  https://%s:443\n' "$fqdn" "$NLB_DNS"
  done < <(record_fqdns)
}

main() {
  [[ $# -gt 0 ]] || { usage >&2; exit 1; }
  case "$1" in
    route53|caddy|all) MODE="$1"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "First argument must be route53, caddy, or all." ;;
  esac

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --base-domain) require_value "$@"; BASE_DOMAIN="$2"; shift 2 ;;
      --prefix) require_value "$@"; PREFIX="$2"; shift 2 ;;
      --bastion-ip) require_value "$@"; BASTION_IP="$2"; shift 2 ;;
      --nlb-dns) require_value "$@"; NLB_DNS="$2"; shift 2 ;;
      --hosted-zone-id) require_value "$@"; HOSTED_ZONE_ID="$2"; shift 2 ;;
      --record) require_value "$@"; RECORD_LABELS+=("$2"); shift 2 ;;
      --fqdn) require_value "$@"; RECORD_FQDNS+=("$2"); shift 2 ;;
      --ttl) require_value "$@"; TTL="$2"; shift 2 ;;
      --out-dir) require_value "$@"; CADDY_OUT_DIR="$2"; shift 2 ;;
      --caddy-file) require_value "$@"; CADDY_FILE_NAME="$2"; shift 2 ;;
      --caddy-main-config) require_value "$@"; CADDY_MAIN_CONFIG="$2"; shift 2 ;;
      --caddy-service) require_value "$@"; CADDY_SERVICE="$2"; shift 2 ;;
      --tls-insecure-skip-verify) TLS_INSECURE_SKIP_VERIFY=true; shift ;;
      --defer-reload) DEFER_RELOAD=true; shift ;;
      --profile) require_value "$@"; AWS_PROFILE="$2"; shift 2 ;;
      --yes) shift ;;
      --dry-run) DRY_RUN=true; shift ;;
      -h|--help) usage; exit 0 ;;
      *) die "Unknown option: $1 (try --help)" ;;
    esac
  done

  [[ -n "$BASE_DOMAIN" ]] || die "--base-domain is required."
  BASE_DOMAIN="$(normalize_domain "$BASE_DOMAIN")"
  PREFIX="$(lowercase "$PREFIX")"
  validate_domain "$BASE_DOMAIN"
  if [[ "${#RECORD_FQDNS[@]}" -eq 0 ]]; then
    [[ -n "$PREFIX" ]] || die "--prefix is required unless --fqdn is supplied."
  fi
  [[ -z "$PREFIX" ]] || validate_label "$PREFIX"
  [[ "$TTL" =~ ^[1-9][0-9]*$ ]] || die "--ttl must be a positive integer."
  [[ "$CADDY_FILE_NAME" != */* && -n "$CADDY_FILE_NAME" ]] || die "--caddy-file must be a file name."
  [[ -z "$AWS_PROFILE" ]] || AWS_ARGS=(--profile "$AWS_PROFILE")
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

  if [[ "$MODE" == "route53" || "$MODE" == "all" ]]; then
    [[ -n "$BASTION_IP" ]] || die "--bastion-ip is required for $MODE mode."
    validate_ipv4 "$BASTION_IP"
  fi
  if [[ "$MODE" == "caddy" || "$MODE" == "all" ]]; then
    [[ -n "$NLB_DNS" ]] || die "--nlb-dns is required for $MODE mode."
    NLB_DNS="$(normalize_domain "$NLB_DNS")"
    validate_domain "$NLB_DNS"
    if "$TLS_INSECURE_SKIP_VERIFY"; then
      printf 'WARNING: upstream TLS certificate verification is disabled by explicit request.\n' >&2
    fi
  fi

  case "$MODE" in
    route53) sync_route53 ;;
    caddy) generate_caddyfile ;;
    all) sync_route53; generate_caddyfile ;;
  esac
}

main "$@"
