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
ui_page_header "Key outputs" "Hand off to downstream installers" "prefix=${PREREQS_PREFIX:-legacy}"

ui_section "Artifacts"
json_file="$(out_raw csk_prereqs_json_file)"
ui_kv "csk_prereqs_json" "${json_file}"
if [[ -n "${PREREQS_PREFIX}" ]]; then
  ui_kv "iam_credentials" "${TF_ROOT}/${PREREQS_PREFIX}-iam-credentials.csv"
else
  ui_kv "iam_user" "$(out_raw iam_user_name)"
fi
ui_kv "cost_report" "$(out_raw cost_report_file)"

ui_section "Network"
ui_kv "vpc_id" "$(out_raw vpc_id)"
ui_kv "efs_id" "$(out_raw efs_id)"
ui_kv "s3_bucket" "$(out_raw s3_bucket_name)"

ui_section "DNS"
ui_kv "public_zone" "$(out_raw route53_public_zone)"
ui_kv "iam_user" "$(out_raw iam_user_name)"

ui_section "Bastion"
ui_kv "instance_id" "$(out_raw bastion_instance_id)"
[[ -n "$(out_raw bastion_ssm_connect_command)" ]] && ui_cmd "$(out_raw bastion_ssm_connect_command)"
[[ -n "$(out_raw bastion_ice_connect_command)" ]] && ui_cmd "$(out_raw bastion_ice_connect_command)"

ui_footer "Full JSON: make output-json PREFIX=${PREREQS_PREFIX:-}"

# shellcheck source=lib/next_steps.sh
source "${TF_ROOT}/scripts/lib/next_steps.sh"
prereqs_suggest_next show-outputs "${PREREQS_PREFIX:-}"
