#!/usr/bin/env bash
set -euo pipefail

ACTION="${1:-}"
shift || true

TF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/common.sh
source "${TF_ROOT}/scripts/lib/common.sh"
# shellcheck source=lib/ui.sh
source "${TF_ROOT}/scripts/lib/ui.sh"

require_cmd terraform

case "${ACTION}" in
  init)
    ui_result ok "terraform init · ${TF_ROOT}"
    "${TF}" -chdir="${TF_ROOT}" init -input=false "$@"
    prefix="$(resolve_prefix || true)"
    if [[ -n "${prefix}" ]]; then
      ensure_tf_workspace "${prefix}"
      ui_kv "workspace" "${prefix}"
    fi
    ;;
  workspace)
    prepare_terraform
    ui_section "Workspace"
    ui_kv "prefix" "${PREREQS_PREFIX:-<legacy>}"
    ui_kv "tfvars" "${PREREQS_TFVARS}"
    "${TF}" -chdir="${TF_ROOT}" workspace show
    ;;
  plan|apply|destroy)
    prepare_terraform
    mapfile -d '' VAR_ARGS < <(terraform_var_args)
    ui_section "Terraform ${ACTION} · ${PREREQS_PREFIX:-legacy}"
    ui_note "tfvars: ${PREREQS_TFVARS}"
    if [[ "${ACTION}" == "apply" ]] && flag_enabled "${TF_AUTO_APPROVE:-no}"; then
      ui_note "Auto-approve enabled (TF_AUTO_APPROVE=yes)"
      "${TF}" -chdir="${TF_ROOT}" apply -auto-approve "${VAR_ARGS[@]}" "$@"
    elif [[ "${ACTION}" == "apply" ]]; then
      "${TF}" -chdir="${TF_ROOT}" apply "${VAR_ARGS[@]}" "$@"
    elif [[ "${ACTION}" == "destroy" ]]; then
      "${TF}" -chdir="${TF_ROOT}" destroy "${VAR_ARGS[@]}" "$@"
    else
      "${TF}" -chdir="${TF_ROOT}" plan "${VAR_ARGS[@]}" "$@"
    fi
    if [[ "${ACTION}" == "apply" ]]; then
      ui_result ok "Apply complete"
      ui_next "make show-outputs PREFIX=${PREREQS_PREFIX:-}  ·  make show-bastion PREFIX=${PREREQS_PREFIX:-}"
    fi
    ;;
  *)
    die "Usage: tf-wrap.sh {init|workspace|plan|apply|destroy}"
    ;;
esac
