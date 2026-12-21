#!/usr/bin/env bash
set -euo pipefail

ACTION="${1:-}"
shift || true

TF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/common.sh
source "${TF_ROOT}/scripts/lib/common.sh"
# shellcheck source=lib/ui.sh
source "${TF_ROOT}/scripts/lib/ui.sh"
# shellcheck source=lib/next_steps.sh
source "${TF_ROOT}/scripts/lib/next_steps.sh"

require_cmd terraform

reject_yaml_autoloaded_tfvars() {
  local file
  local files=()
  shopt -s nullglob dotglob
  for file in "${TF_ROOT}/terraform.tfvars" "${TF_ROOT}/terraform.tfvars.json" \
    "${TF_ROOT}"/*.auto.tfvars "${TF_ROOT}"/*.auto.tfvars.json; do
    if [[ -e "${file}" || -L "${file}" ]]; then
      files+=("${file}")
    fi
  done
  shopt -u nullglob dotglob
  if ((${#files[@]})); then
    echo "ERROR: YAML plans cannot run with automatically loaded Terraform variable files in ${TF_ROOT}:" >&2
    printf '  %q\n' "${files[@]}" >&2
    die "Remove or relocate these files before planning; Terraform would load them alongside the YAML input."
  fi
}

case "${ACTION}" in
  init)
    ui_result ok "terraform init · ${TF_ROOT}"
    "${TF}" -chdir="${TF_ROOT}" init -input=false "$@"
    prefix="$(resolve_prefix || true)"
    if [[ -n "${prefix}" ]]; then
      ensure_tf_workspace "${prefix}"
      ui_kv "workspace" "${prefix}"
    fi
    prereqs_suggest_next init "${prefix}"
    ;;
  workspace)
    prepare_terraform
    ui_section "Workspace"
    ui_kv "prefix" "${PREREQS_PREFIX:-<legacy>}"
    ui_kv "tfvars" "${PREREQS_TFVARS}"
    "${TF}" -chdir="${TF_ROOT}" workspace show
    prereqs_suggest_next workspace "${PREREQS_PREFIX:-}"
    ;;
  plan|apply|destroy)
    if [[ -n "${YAML_CONFIG:-}" && "${ACTION}" != "plan" ]]; then
      die "YAML_CONFIG is supported for make plan only; apply its saved plan without YAML_CONFIG."
    fi
    if [[ "${ACTION}" == "apply" && -n "${PLAN_FILE:-}" ]]; then
      [[ -n "${PREFIX:-}" ]] || die "PREFIX is required when applying a saved plan."
      plan_path="${PLAN_FILE}"
      [[ "${plan_path}" = /* ]] || plan_path="${TF_ROOT}/${plan_path}"
      [[ -f "${plan_path}" ]] || die "Saved plan file not found: ${PLAN_FILE}"
      PREREQS_PREFIX="${PREFIX}"
      terraform_init_if_needed
      require_cmd python3
      python3 - "${TF}" "${TF_ROOT}" "${plan_path}" "${PREREQS_PREFIX}" <<'PY'
import json
import subprocess
import sys

terraform, root, plan, expected_prefix = sys.argv[1:]
try:
    result = subprocess.run(
        [terraform, "-chdir=" + root, "show", "-json", plan],
        capture_output=True, check=True,
    )
except (OSError, subprocess.CalledProcessError):
    sys.exit("ERROR: Cannot inspect saved plan with terraform show -json.")
try:
    prefix = json.loads(result.stdout)["variables"]["prefix"]["value"]
    if not isinstance(prefix, str) or not prefix:
        raise ValueError
except (ValueError, KeyError, TypeError, UnicodeDecodeError):
    sys.exit("ERROR: Saved plan has a missing or malformed prefix.")
if prefix != expected_prefix:
    sys.exit("ERROR: Saved plan prefix does not match PREFIX.")
PY
      current_workspace="$("${TF}" -chdir="${TF_ROOT}" workspace show)" || die "Cannot determine current Terraform workspace."
      if [[ "${current_workspace}" != "${PREREQS_PREFIX}" ]]; then
        "${TF}" -chdir="${TF_ROOT}" workspace select "${PREREQS_PREFIX}" || die "Saved-plan workspace does not exist: ${PREREQS_PREFIX}"
      fi
      ui_section "Terraform apply saved plan · ${PREREQS_PREFIX}"
      ui_note "Saved plan: ${PLAN_FILE}"
      "${TF}" -chdir="${TF_ROOT}" apply "${PLAN_FILE}" "$@"
      prereqs_suggest_next apply "${PREREQS_PREFIX}"
      exit 0
    fi
    if [[ -n "${PLAN_FILE:-}" && "${ACTION}" != "plan" ]]; then
      die "PLAN_FILE is supported only by make plan and make apply."
    fi
    if [[ -n "${YAML_CONFIG:-}" ]]; then
      [[ -n "${PREFIX:-}" ]] || die "PREFIX is required with YAML_CONFIG."
      [[ -n "${PLAN_FILE:-}" ]] || die "PLAN_FILE is required with YAML_CONFIG so apply uses the reviewed saved plan."
      [[ -f "${YAML_CONFIG}" ]] || die "YAML input file not found: ${YAML_CONFIG}"
      plan_path="${PLAN_FILE}"
      [[ "${plan_path}" = /* ]] || plan_path="${TF_ROOT}/${plan_path}"
      [[ ! -e "${plan_path}" ]] || die "Saved plan already exists; choose a new PLAN_FILE: ${PLAN_FILE}"
      reject_yaml_autoloaded_tfvars
      require_cmd python3
      yaml_tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/prereqs-yaml.XXXXXXXX")"
      trap 'rm -f -- "${yaml_tmp_dir}/inputs.tfvars.json"; rmdir -- "${yaml_tmp_dir}"' EXIT
      umask 077
      python3 "${TF_ROOT}/scripts/yaml_to_tfvars.py" "${YAML_CONFIG}" "${yaml_tmp_dir}/inputs.tfvars.json" "${PREFIX}"
      PREREQS_PREFIX="${PREFIX}"
      PREREQS_TFVARS="${yaml_tmp_dir}/inputs.tfvars.json"
      terraform_init_if_needed
      ensure_tf_workspace "${PREREQS_PREFIX}"
    else
      prepare_terraform
    fi
    mapfile -d '' VAR_ARGS < <(terraform_var_args)
    ui_section "Terraform ${ACTION} · ${PREREQS_PREFIX:-legacy}"
    if [[ -n "${YAML_CONFIG:-}" ]]; then
      ui_note "YAML input: ${YAML_CONFIG}"
    else
      ui_note "tfvars: ${PREREQS_TFVARS}"
    fi
    if [[ "${ACTION}" == "apply" ]] && flag_enabled "${TF_AUTO_APPROVE:-no}"; then
      ui_note "Auto-approve enabled (TF_AUTO_APPROVE=yes)"
      "${TF}" -chdir="${TF_ROOT}" apply -auto-approve "${VAR_ARGS[@]}" "$@"
    elif [[ "${ACTION}" == "apply" ]]; then
      "${TF}" -chdir="${TF_ROOT}" apply "${VAR_ARGS[@]}" "$@"
    elif [[ "${ACTION}" == "destroy" ]]; then
      "${TF}" -chdir="${TF_ROOT}" destroy "${VAR_ARGS[@]}" "$@"
    else
      if [[ -n "${PLAN_FILE:-}" ]]; then
        if [[ -n "${YAML_CONFIG:-}" ]]; then
          reject_yaml_autoloaded_tfvars
        fi
        "${TF}" -chdir="${TF_ROOT}" plan -out="${PLAN_FILE}" "${VAR_ARGS[@]}" "$@"
      else
        "${TF}" -chdir="${TF_ROOT}" plan "${VAR_ARGS[@]}" "$@"
      fi
    fi
    case "${ACTION}" in
      plan) prereqs_suggest_next plan "${PREREQS_PREFIX:-}" ;;
      apply)
        ui_result ok "Apply complete"
        prereqs_suggest_next apply "${PREREQS_PREFIX:-}"
        ;;
      destroy)
        ui_result ok "Destroy complete"
        prereqs_suggest_next destroy "${PREREQS_PREFIX:-}"
        ;;
    esac
    ;;
  *)
    die "Usage: tf-wrap.sh {init|workspace|plan|apply|destroy}"
    ;;
esac
