#!/usr/bin/env bash
set -euo pipefail

MODE=""
BASE_DOMAIN=""
PREFIX=""
BASTION_IP=""
HOSTED_ZONE_ID=""
TTL=300
AWS_PROFILE=""
DRY_RUN=false
CONFIRM=false
TLS_INSECURE_SKIP_VERIFY=false
CADDY_OUT_DIR="${CCF_CADDY_LIVE_DIR:-/etc/caddy/Caddyfile.d}"
CADDY_MAIN_CONFIG="${CCF_CADDY_MAIN_CONFIG:-/etc/caddy/Caddyfile}"
CADDY_SERVICE="${CCF_CADDY_SERVICE:-caddy}"
TARGET_SPECS=()

SERVICES=(cai cde cdf cdv cdx cle cos csa csm cwo)
declare -A TARGETS=()
declare -A RECORDS=()

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

log() { printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Usage:
  sync-awc-data-services.sh <route53|caddy|all> --base-domain DOMAIN
    --prefix LABEL --target SERVICE=HOSTNAME [--target ...] [options]

AWC DS means AWC Data Services, not DNSSEC delegation signer records.
The supported services are: cai, cde, cdf, cdv, cdx, cle, cos, csa, csm, cwo.
Each service requires one --target mapping in caddy/all mode.

Required by mode:
  --bastion-ip IPv4         route53/all public A-record target
  --target SERVICE=HOSTNAME caddy/all upstream ELB/NLB; repeat for all services

Options:
  --hosted-zone-id ID       Select the public zone if duplicates exist
  --ttl SECONDS             Public A-record TTL (default: 300)
  --out-dir DIR             Caddy snippet directory
  --caddy-main-config FILE  Main config validated before live reload
  --caddy-service NAME      systemd service to reload (default: caddy)
  --tls-insecure-skip-verify
                            Explicitly disable upstream TLS verification
  --profile PROFILE         AWS CLI named profile
  --yes                     Authorize Route53 writes
  --dry-run                 Preview without writes or Caddy reload
  -h, --help                Show this help
EOF
}

require_value() {
  [[ $# -ge 2 && -n "$2" ]] || die "$1 requires a value."
}

is_service() {
  local candidate="$1" service
  for service in "${SERVICES[@]}"; do
    [[ "$candidate" == "$service" ]] && return 0
  done
  return 1
}

build_records() {
  RECORDS[cai]="console-${PREFIX}-cai.apps.${PREFIX}-cai-cluster.${BASE_DOMAIN}
knox.${PREFIX}-cai-cluster.${BASE_DOMAIN}
vault-${PREFIX}-cai.apps.${PREFIX}-cai-cluster.${BASE_DOMAIN}"
  RECORDS[cde]="console-${PREFIX}-cde.apps.${PREFIX}-cde-cluster.${BASE_DOMAIN}
knox.${PREFIX}-cde-cluster.${BASE_DOMAIN}
vault-${PREFIX}-cde.apps.${PREFIX}-cde-cluster.${BASE_DOMAIN}"
  RECORDS[cdf]="cdf.console-${PREFIX}-cdf.apps.${PREFIX}-cdf-cluster.${BASE_DOMAIN}
console-${PREFIX}-cdf.apps.${PREFIX}-cdf-cluster.${BASE_DOMAIN}
knox.${PREFIX}-cdf-cluster.${BASE_DOMAIN}
vault-${PREFIX}-cdf.apps.${PREFIX}-cdf-cluster.${BASE_DOMAIN}"
  RECORDS[cdv]="${PREFIX}-cdv.${PREFIX}-cdv-cluster.${BASE_DOMAIN}
knox.${PREFIX}-cdv-cluster.${BASE_DOMAIN}"
  RECORDS[cdx]="${PREFIX}-cdx.${PREFIX}-cdx-cluster.${BASE_DOMAIN}
knox.${PREFIX}-cdx-cluster.${BASE_DOMAIN}"
  RECORDS[cle]="${PREFIX}-cle-admin.${PREFIX}-cle-cluster.${BASE_DOMAIN}
${PREFIX}-cle.${PREFIX}-cle-cluster.${BASE_DOMAIN}
knox.${PREFIX}-cle-cluster.${BASE_DOMAIN}"
  RECORDS[cos]="${PREFIX}-cos-s3.${PREFIX}-cos.${BASE_DOMAIN}
knox.${PREFIX}-cos.${BASE_DOMAIN}"
  RECORDS[csa]="${PREFIX}-csa-ssb-sse.${PREFIX}-csa-cluster.${BASE_DOMAIN}
knox.${PREFIX}-csa-cluster.${BASE_DOMAIN}"
  RECORDS[csm]="${PREFIX}-csm-kafka-0-broker.${PREFIX}-csm-cluster.${BASE_DOMAIN}
${PREFIX}-csm-kafka-1-broker.${PREFIX}-csm-cluster.${BASE_DOMAIN}
${PREFIX}-csm-kafka-2-broker.${PREFIX}-csm-cluster.${BASE_DOMAIN}
${PREFIX}-csm-kafka.${PREFIX}-csm-cluster.${BASE_DOMAIN}
${PREFIX}-csm-surveyor.${PREFIX}-csm-cluster.${BASE_DOMAIN}
knox.${PREFIX}-csm-cluster.${BASE_DOMAIN}"
  RECORDS[cwo]="${PREFIX}-cwo-airflow-api-server.${PREFIX}-cwo-cluster.${BASE_DOMAIN}
knox.${PREFIX}-cwo-cluster.${BASE_DOMAIN}"
}

common_args() {
  printf '%s\0' --base-domain "$BASE_DOMAIN" --prefix "$PREFIX" --ttl "$TTL"
  [[ -z "$HOSTED_ZONE_ID" ]] || printf '%s\0' --hosted-zone-id "$HOSTED_ZONE_ID"
  [[ -z "$AWS_PROFILE" ]] || printf '%s\0' --profile "$AWS_PROFILE"
  "$DRY_RUN" && printf '%s\0' --dry-run
  "$CONFIRM" && printf '%s\0' --yes
}

run_route53() {
  local -a args=()
  while IFS= read -r -d '' arg; do args+=("$arg"); done < <(common_args)
  args+=(--bastion-ip "$BASTION_IP")
  local service fqdn
  for service in "${SERVICES[@]}"; do
    while IFS= read -r fqdn; do
      [[ -n "$fqdn" ]] && args+=(--fqdn "$fqdn")
    done <<< "${RECORDS[$service]}"
  done
  "${SCRIPT_DIR}/sync-public-records.sh" route53 "${args[@]}"
}

run_caddy() {
  local service fqdn
  for service in "${SERVICES[@]}"; do
    local -a args=(caddy --base-domain "$BASE_DOMAIN" --prefix "$PREFIX"
      --nlb-dns "${TARGETS[$service]}" --out-dir "$CADDY_OUT_DIR"
      --caddy-file "awc-ds-${service}.caddyfile" --defer-reload)
    "$DRY_RUN" && args+=(--dry-run)
    "$TLS_INSECURE_SKIP_VERIFY" && args+=(--tls-insecure-skip-verify)
    while IFS= read -r fqdn; do
      [[ -n "$fqdn" ]] && args+=(--fqdn "$fqdn")
    done <<< "${RECORDS[$service]}"
    "${SCRIPT_DIR}/sync-public-records.sh" "${args[@]}"
  done

  if ! "$DRY_RUN" && [[ "${CADDY_OUT_DIR%/}" == "${CCF_CADDY_LIVE_DIR:-/etc/caddy/Caddyfile.d}" ]]; then
    # shellcheck source=lib/caddy-reload.sh
    source "${SCRIPT_DIR}/lib/caddy-reload.sh"
    reload_caddy "$CADDY_MAIN_CONFIG" "$CADDY_SERVICE"
  fi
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
      --base-domain) require_value "$@"; BASE_DOMAIN="${2%.}"; BASE_DOMAIN="${BASE_DOMAIN,,}"; shift 2 ;;
      --prefix) require_value "$@"; PREFIX="${2,,}"; shift 2 ;;
      --bastion-ip) require_value "$@"; BASTION_IP="$2"; shift 2 ;;
      --target) require_value "$@"; TARGET_SPECS+=("$2"); shift 2 ;;
      --hosted-zone-id) require_value "$@"; HOSTED_ZONE_ID="$2"; shift 2 ;;
      --ttl) require_value "$@"; TTL="$2"; shift 2 ;;
      --out-dir) require_value "$@"; CADDY_OUT_DIR="$2"; shift 2 ;;
      --caddy-main-config) require_value "$@"; CADDY_MAIN_CONFIG="$2"; shift 2 ;;
      --caddy-service) require_value "$@"; CADDY_SERVICE="$2"; shift 2 ;;
      --tls-insecure-skip-verify) TLS_INSECURE_SKIP_VERIFY=true; shift ;;
      --profile) require_value "$@"; AWS_PROFILE="$2"; shift 2 ;;
      --yes) CONFIRM=true; shift ;;
      --dry-run) DRY_RUN=true; shift ;;
      -h|--help) usage; exit 0 ;;
      *) die "Unknown option: $1 (try --help)" ;;
    esac
  done

  [[ -n "$BASE_DOMAIN" ]] || die "--base-domain is required."
  [[ -n "$PREFIX" ]] || die "--prefix is required."
  [[ "$TTL" =~ ^[1-9][0-9]*$ ]] || die "--ttl must be a positive integer."

  local spec service target
  for spec in "${TARGET_SPECS[@]}"; do
    [[ "$spec" == *=* ]] || die "--target must use SERVICE=HOSTNAME."
    service="${spec%%=*}"
    target="${spec#*=}"
    is_service "$service" || die "Unsupported Data Services target: $service"
    [[ -z "${TARGETS[$service]:-}" ]] || die "Duplicate target for service: $service"
    [[ -n "$target" ]] || die "Target for $service is empty."
    TARGETS[$service]="${target%.}"
  done

  if [[ "$MODE" == "route53" || "$MODE" == "all" ]]; then
    [[ -n "$BASTION_IP" ]] || die "--bastion-ip is required for $MODE mode."
  fi
  if [[ "$MODE" == "caddy" || "$MODE" == "all" ]]; then
    for service in "${SERVICES[@]}"; do
      [[ -n "${TARGETS[$service]:-}" ]] || die "--target ${service}=HOSTNAME is required for $MODE mode."
    done
  fi

  build_records
  case "$MODE" in
    route53) run_route53 ;;
    caddy) run_caddy ;;
    all) run_route53; run_caddy ;;
  esac
}

main "$@"
