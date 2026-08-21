#!/usr/bin/env bash
set -euo pipefail

TF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/common.sh
source "${TF_ROOT}/scripts/lib/common.sh"
# shellcheck source=lib/ui.sh
source "${TF_ROOT}/scripts/lib/ui.sh"

prepare_terraform

ui_brand
ui_page_header "Config checklist" "Review before plan/apply" "prefix=${PREREQS_PREFIX:-<legacy>}"

issues=0
warn() { issues=$((issues + 1)); ui_warn "$*"; }
ok() { ui_ok "$*"; }

read_var() {
  _tf_read_var "${PREREQS_TFVARS}" "$1" || true
}

prefix="$(read_var prefix)"
region="$(read_var aws_region)"
parent="$(read_var parent_hosted_zone)"
owner="$(grep -E '^[[:space:]]*Owner[[:space:]]*=' "${PREREQS_TFVARS}" 2>/dev/null | head -1 | sed -E 's/.*=[[:space:]]*"([^"]+)".*/\1/' || true)"
cidr_line="$(grep -E '^[[:space:]]*bastion_ssh_allowed_cidrs[[:space:]]*=' "${PREREQS_TFVARS}" 2>/dev/null | head -1 || true)"

ui_section "Required fields"
ui_kv "tfvars" "${PREREQS_TFVARS}"
ui_kv "workspace" "$("${TF}" -chdir="${TF_ROOT}" workspace show 2>/dev/null || echo default)"

[[ -n "${prefix}" && "${prefix}" != "phnxai" && "${prefix}" != "your-prefix" ]] \
  && ok "prefix=${prefix}" || warn "prefix still template or empty — set a unique 4–10 char prefix"

[[ -n "${region}" ]] \
  && ok "aws_region=${region}" || warn "aws_region missing"

[[ -n "${parent}" && "${parent}" != *example* && "${parent}" != *your-parent* ]] \
  && ok "parent_hosted_zone=${parent}" || warn "parent_hosted_zone looks like a placeholder"

[[ -n "${owner}" && "${owner}" != *coe-pse* && "${owner}" != *your-team* ]] \
  && ok "tags.Owner=${owner}" || warn "tags.Owner looks like a placeholder"

if [[ "${cidr_line}" == *203.0.113* ]]; then
  warn "bastion_ssh_allowed_cidrs still uses RFC5737 example 203.0.113.x — set your IP/32"
elif [[ -n "${cidr_line}" ]]; then
  ok "bastion_ssh_allowed_cidrs set"
else
  ui_note "bastion_ssh_allowed_cidrs empty — SSH/HTTPS may open to 0.0.0.0/0"
fi

ui_blank
if [[ "${issues}" -gt 0 ]]; then
  ui_result warn "${issues} item(s) need review — edit ${PREREQS_TFVARS}"
  exit 1
fi
ui_result ok "Config looks ready for make plan PREFIX=${PREREQS_PREFIX:-}"
