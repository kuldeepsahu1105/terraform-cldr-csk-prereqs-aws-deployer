#!/usr/bin/env bash
set -euo pipefail

TF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/common.sh
source "${TF_ROOT}/scripts/lib/common.sh"
# shellcheck source=lib/ui.sh
source "${TF_ROOT}/scripts/lib/ui.sh"

prepare_terraform

out_raw() {
  "${TF}" -chdir="${TF_ROOT}" output -raw "$1" 2>/dev/null || true
}

ui_brand
ui_page_header "Bastion connect" "After terraform apply" "prefix=${PREREQS_PREFIX:-legacy}"

instance_id="$(out_raw bastion_instance_id)"
if [[ -z "${instance_id}" ]]; then
  ui_result fail "No bastion output — set create_bastion=true and run make apply"
  exit 1
fi

ui_section "Instance"
ui_kv "instance_id" "${instance_id}"
ui_kv "ip" "$(out_raw bastion_ip)"

ui_section "Connect commands"
ssm="$(out_raw bastion_ssm_connect_command)"
ice="$(out_raw bastion_ice_connect_command)"
ssh="$(out_raw bastion_ssh_login_command)"

[[ -n "${ssm}" ]] && ui_cmd "${ssm}"
[[ -n "${ice}" ]] && ui_cmd "${ice}"
[[ -n "${ssh}" ]] && ui_cmd "${ssh}"

ui_section "Make shortcuts"
ui_target "make ssm-bastion PREFIX=${PREREQS_PREFIX:-}" "Session Manager shell"
ui_target "make ice-bastion PREFIX=${PREREQS_PREFIX:-}" "EC2 Instance Connect shell"
ui_target "make ssh-bastion PREFIX=${PREREQS_PREFIX:-}" "SSH shell (PEM)"

pem="$(out_raw bastion_ssh_key_file)"
[[ -n "${pem}" ]] && ui_note "PEM file: ${pem}"

# shellcheck source=lib/next_steps.sh
source "${TF_ROOT}/scripts/lib/next_steps.sh"
prereqs_suggest_next show-bastion "${PREREQS_PREFIX:-}"
