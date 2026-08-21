#!/usr/bin/env bash
set -euo pipefail

TF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/common.sh
source "${TF_ROOT}/scripts/lib/common.sh"
# shellcheck source=lib/ui.sh
source "${TF_ROOT}/scripts/lib/ui.sh"

PREFIX="${PREFIX:-${1:-}}"
SAMPLE="${TF_ROOT}/terraform.tfvars.sample"

[[ -f "${SAMPLE}" ]] || die "Missing ${SAMPLE}"

if [[ -z "${PREFIX}" ]]; then
  read -r -p "PREFIX (4-10 chars, e.g. coetest): " PREFIX
fi
[[ -n "${PREFIX}" ]] || die "PREFIX required"

DEST="$(managed_tfvars_path "${PREFIX}")"
if [[ -f "${DEST}" ]]; then
  ui_result warn "Already exists: ${DEST}"
  require_cmd terraform
  terraform_init_if_needed
  ensure_tf_workspace "${PREFIX}"
  ui_kv "workspace" "${PREFIX}"
  ui_next "Edit it, then: make plan PREFIX=${PREFIX}"
  exit 0
fi

cp "${SAMPLE}" "${DEST}"
if grep -qE '^[[:space:]]*prefix[[:space:]]*=' "${DEST}"; then
  sed -i.bak -E "s/^[[:space:]]*prefix[[:space:]]*=.*/prefix     = \"${PREFIX}\"/" "${DEST}"
  rm -f "${DEST}.bak"
else
  printf '\nprefix     = "%s"\n' "${PREFIX}" >>"${DEST}"
fi

ui_brand
ui_result ok "Created ${DEST}"
ui_section "Edit before apply"
ui_kv "prefix" "${PREFIX}"
ui_kv "aws_region" "<your region>"
ui_kv "bastion_ssh_allowed_cidrs" "your public IP/32"
ui_kv "parent_hosted_zone" "zone you control"
ui_kv "tags.Owner" "team or owner"
require_cmd terraform
terraform_init_if_needed
ensure_tf_workspace "${PREFIX}"
ui_kv "workspace" "${PREFIX}"
ui_next "make show-config PREFIX=${PREFIX} && make plan PREFIX=${PREFIX}"
