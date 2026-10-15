#!/usr/bin/env bash
set -euo pipefail

TF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/common.sh
source "${TF_ROOT}/scripts/lib/common.sh"
# shellcheck source=lib/ui.sh
source "${TF_ROOT}/scripts/lib/ui.sh"

ui_brand
ui_page_header "Saved environments" "terraform.tfvars.* files and workspaces"

ui_section "terraform.tfvars.<PREFIX> files"
found=0
shopt -s nullglob
for f in "${TF_ROOT}"/terraform.tfvars.*; do
  found=1
  name="${f##*/terraform.tfvars.}"
  prefix="$(_tf_read_var "${f}" prefix || true)"
  ui_cmd "${name}  (prefix=${prefix:-<unset>})"
done
shopt -u nullglob
[[ -f "${TF_ROOT}/terraform.tfvars" ]] && ui_cmd "terraform.tfvars  (legacy single-file)"
if [[ "${found}" -eq 0 && ! -f "${TF_ROOT}/terraform.tfvars" ]]; then
  ui_note "None yet — run: make init-config PREFIX=<name>"
fi

if command -v terraform >/dev/null 2>&1 && [[ -d "${TF_ROOT}/.terraform" ]]; then
  ui_section "terraform workspaces"
  while IFS= read -r line; do
    [[ -n "${line}" ]] && ui_cmd "${line}"
  done < <("${TF}" -chdir="${TF_ROOT}" workspace list 2>/dev/null || true)
fi

ui_footer "make init-config PREFIX=<name>  ·  make plan PREFIX=<name>"

# shellcheck source=lib/next_steps.sh
source "${TF_ROOT}/scripts/lib/next_steps.sh"
prereqs_suggest_next list-prefixes
