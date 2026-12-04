#!/usr/bin/env bash
# Shared helpers for terraform prereqs operator scripts.
set -euo pipefail

SCRIPT_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TF_ROOT="$(cd "${SCRIPT_LIB_DIR}/../.." && pwd)"
TF="${TF:-terraform}"

log() { printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }
die() { echo "ERROR: $*" >&2; exit 1; }

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "Required command not found: $1"
}

_tf_read_var() {
  local tfvars="$1" key="$2"
  [[ -f "${tfvars}" ]] || return 1
  grep -E "^[[:space:]]*${key}[[:space:]]*=" "${tfvars}" 2>/dev/null | head -1 \
    | sed -E 's/^[^=]+=[[:space:]]*"([^"]+)".*/\1/'
}

managed_tfvars_path() {
  local prefix="$1"
  printf '%s/terraform.tfvars.%s\n' "${TF_ROOT}" "${prefix}"
}

legacy_tfvars_path() {
  printf '%s/terraform.tfvars\n' "${TF_ROOT}"
}

resolve_prefix() {
  if [[ -n "${PREFIX:-}" ]]; then
    echo "${PREFIX}"
    return 0
  fi

  local ws=""
  if require_cmd terraform 2>/dev/null; then
    ws="$("${TF}" -chdir="${TF_ROOT}" workspace show 2>/dev/null || echo default)"
  fi
  if [[ -n "${ws}" && "${ws}" != "default" ]]; then
    echo "${ws}"
    return 0
  fi

  local legacy prefix_from_file f
  legacy="$(legacy_tfvars_path)"
  if [[ -f "${legacy}" ]]; then
    prefix_from_file="$(_tf_read_var "${legacy}" prefix || true)"
    if [[ -n "${prefix_from_file}" ]]; then
      echo "${prefix_from_file}"
      return 0
    fi
  fi

  shopt -s nullglob
  local matches=("${TF_ROOT}"/terraform.tfvars.*)
  shopt -u nullglob
  if ((${#matches[@]} == 1)); then
    f="$(basename "${matches[0]}")"
    echo "${f#terraform.tfvars.}"
    return 0
  fi

  echo ""
}

resolve_tfvars() {
  local prefix="$1"
  local managed legacy

  if [[ -n "${prefix}" ]]; then
    managed="$(managed_tfvars_path "${prefix}")"
    if [[ ! -f "${managed}" ]]; then
      local e2e="" candidate
      local candidates=()
      if [[ -n "${AWC_E2E_ROOT:-}" ]]; then
        candidates+=("${AWC_E2E_ROOT}/config/terraform.tfvars.${prefix}")
      fi
      candidates+=(
        "${HOME}/cldr-awc-aws-e2e-automation/config/terraform.tfvars.${prefix}"
        "${HOME}/cldr-awc-e2e-automation/config/terraform.tfvars.${prefix}"
      )
      for candidate in "${candidates[@]}"; do
        [[ -f "${candidate}" ]] && e2e="${candidate}" && break
      done
      if [[ -n "${e2e}" ]]; then
        die "Missing ${managed} — copy from e2e automation:
  cp \"${e2e}\" \"${managed}\"
Or skip a second copy and run from e2e repo:
  cd \"$(dirname "$(dirname "${e2e}")")\" && make prereqs-apply PREFIX=${prefix}"
      fi
      die "Missing ${managed} — run: make init-config PREFIX=${prefix}"
    fi
    echo "${managed}"
    return 0
  fi

  legacy="$(legacy_tfvars_path)"
  if [[ -f "${legacy}" ]]; then
    echo "${legacy}"
    return 0
  fi

  die "Set PREFIX=… or create terraform.tfvars — run: make init-config PREFIX=<name>"
}

terraform_init_if_needed() {
  if [[ ! -d "${TF_ROOT}/.terraform" ]]; then
    log "Running ${TF} init"
    "${TF}" -chdir="${TF_ROOT}" init -input=false
    return 0
  fi
  "${TF}" -chdir="${TF_ROOT}" init -input=false >/dev/null
}

ensure_tf_workspace() {
  local prefix="$1"
  [[ -n "${prefix}" ]] || return 0

  local current=""
  current="$("${TF}" -chdir="${TF_ROOT}" workspace show 2>/dev/null || echo default)"
  if [[ "${current}" == "${prefix}" ]]; then
    return 0
  fi

  log "Terraform workspace: ${current} → ${prefix}"
  if "${TF}" -chdir="${TF_ROOT}" workspace select "${prefix}" 2>/dev/null; then
    return 0
  fi
  log "Creating workspace ${prefix}"
  "${TF}" -chdir="${TF_ROOT}" workspace new "${prefix}"
}

prepare_terraform() {
  require_cmd terraform
  local prefix tfvars
  prefix="$(resolve_prefix)"
  tfvars="$(resolve_tfvars "${prefix}")"

  export PREREQS_PREFIX="${prefix}"
  export PREREQS_TFVARS="${tfvars}"

  terraform_init_if_needed
  ensure_tf_workspace "${prefix}"
}

terraform_var_args() {
  printf '%s\0' -var-file="${PREREQS_TFVARS}"
}

flag_enabled() {
  local val
  val="$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')"
  case "${val}" in
    1|true|yes|y|on) return 0 ;;
    *) return 1 ;;
  esac
}
