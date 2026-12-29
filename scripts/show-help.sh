#!/usr/bin/env bash
set -euo pipefail

TF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PREFIX="$(PREFIX="${PREFIX:-}" bash -c 'source "'"${TF_ROOT}"'/scripts/lib/common.sh"; resolve_prefix' 2>/dev/null || true)"

# shellcheck source=lib/ui.sh
source "${TF_ROOT}/scripts/lib/ui.sh"

ui_brand
ui_page_header "Operator quick start" "${_PREREQS_DESC}" "prefix=${PREFIX:-<unset>}"

ui_section "Workflow"
ui_step 1 "make init-config PREFIX=<name>" "Copy terraform.tfvars.sample → terraform.tfvars.<name>"
ui_step 2 "edit terraform.tfvars.<PREFIX>" "prefix, aws_region, bastion CIDR, parent_hosted_zone, tags.Owner · enable_private_subnet_internal_elb_tag (default true)"
ui_step 3 "make show-config PREFIX=<name>" "Checklist — warns on template defaults"
ui_step 4 "make plan PREFIX=<name>" "Review changes"
ui_step 5 "make apply PREFIX=<name>" "Create VPC, bastion, IAM, S3, EFS, DNS"
ui_note "One env per PREFIX — workspace auto-created on init-config, init, plan, apply"
ui_note "Direct terraform: terraform workspace new <PREFIX> (or select if exists); plan -var-file=terraform.tfvars.<PREFIX>"
ui_note "Legacy single-file flow still works: cp sample terraform.tfvars && make apply"
ui_cmd "make list-prefixes"

ui_section "What apply produces"
ui_flow "terraform apply" "csk-prereqs.json" "iam-credentials.csv" "bastion outputs"
ui_note "Hand off <prefix>-csk-prereqs.json to cldr-awc-aws-e2e-automation make sync-config"

ui_section "Connect to bastion (after apply)"
ui_target "make ssm-bastion PREFIX=<name>" "Session Manager (default)"
ui_target "make ice-bastion PREFIX=<name>" "EC2 Instance Connect — no local PEM"
ui_target "make ssh-bastion PREFIX=<name>" "SSH with terraform PEM"
ui_target "make show-bastion PREFIX=<name>" "Print all connect commands + key paths"

ui_section "Optional"
ui_target "make cost-report PREFIX=<name> INVENTORY=... PRICES=... COST_CONFIG=..." "Offline TXT/JSON/CSV; see docs/cost-report.md"
ui_target "make man" "Operator manual by topic (make man TOPIC=errors)"
ui_target "make help-more" "All Makefile targets"
ui_target "make outputs PREFIX=<name>" "Key terraform outputs"
ui_target "make destroy PREFIX=<name>" "Teardown this PREFIX workspace"

ui_footer \
  "Docs: README.md" \
  "Sample: terraform.tfvars.sample" \
  "Tfvars: terraform.tfvars.<PREFIX> (gitignored)"

# shellcheck source=lib/next_steps.sh
source "${TF_ROOT}/scripts/lib/next_steps.sh"
prereqs_suggest_next help "${PREFIX:-}"
