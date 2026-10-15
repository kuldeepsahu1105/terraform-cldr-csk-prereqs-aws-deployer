#!/usr/bin/env bash
set -euo pipefail

TF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLI_PREFIX="${1:-}"

# Plain `make init-config` must always prompt — ignore PREFIX from shell/Makefile export.
unset PREFIX
if [[ -n "${CLI_PREFIX}" ]]; then
  PREFIX="${CLI_PREFIX}"
fi

# shellcheck source=lib/common.sh
source "${TF_ROOT}/scripts/lib/common.sh"
# shellcheck source=lib/ui.sh
source "${TF_ROOT}/scripts/lib/ui.sh"
# shellcheck source=lib/config_onboarding.sh
source "${TF_ROOT}/scripts/lib/config_onboarding.sh"

SAMPLE="${TF_ROOT}/terraform.tfvars.sample"
[[ -f "${SAMPLE}" ]] || die "Missing ${SAMPLE}"

ui_brand
ui_page_header "Environment setup" "Create or select terraform.tfvars.<PREFIX>" "prefix=${PREFIX:-<unset>}"

prereqs_interactive_init_config
cfg_rc=$?
if [[ "${cfg_rc}" -eq 2 ]]; then
  exit 0
fi
[[ "${cfg_rc}" -eq 0 ]] || exit 1

PREFIX="${PREFIX:-${PREREQS_CHOSEN_PREFIX}}"
[[ -n "${PREFIX}" ]] || die "PREFIX required"

DEST="$(managed_tfvars_path "${PREFIX}")"
if [[ -f "${DEST}" ]]; then
  ui_result warn "Already exists: ${DEST}"
  prereqs_print_required_tfvars_guide "${PREFIX}"
  ui_section "Current values"
  prereqs_tfvars_summary "${DEST}"
  require_cmd terraform
  terraform_init_if_needed
  ensure_tf_workspace "${PREFIX}"
  ui_kv "workspace" "${PREFIX}"
  # shellcheck source=lib/next_steps.sh
  source "${TF_ROOT}/scripts/lib/next_steps.sh"
  prereqs_suggest_next init-config "${PREFIX}"
  exit 0
fi

cp "${SAMPLE}" "${DEST}"
if grep -qE '^[[:space:]]*prefix[[:space:]]*=' "${DEST}"; then
  sed -i.bak -E "s/^[[:space:]]*prefix[[:space:]]*=.*/prefix     = \"${PREFIX}\"/" "${DEST}"
  rm -f "${DEST}.bak"
else
  printf '\nprefix     = "%s"\n' "${PREFIX}" >>"${DEST}"
fi

ui_result ok "Created ${DEST}"
prereqs_print_required_tfvars_guide "${PREFIX}"
ui_section "Current values (edit file above)"
prereqs_tfvars_summary "${DEST}"
require_cmd terraform
terraform_init_if_needed
ensure_tf_workspace "${PREFIX}"
ui_kv "workspace" "${PREFIX}"
# shellcheck source=lib/next_steps.sh
source "${TF_ROOT}/scripts/lib/next_steps.sh"
prereqs_suggest_next init-config "${PREFIX}"
