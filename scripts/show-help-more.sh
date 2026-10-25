#!/usr/bin/env bash
set -euo pipefail

TF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PREFIX="$(PREFIX="${PREFIX:-}" bash -c 'source "'"${TF_ROOT}"'/scripts/lib/common.sh"; resolve_prefix' 2>/dev/null || true)"

# shellcheck source=lib/ui.sh
source "${TF_ROOT}/scripts/lib/ui.sh"

ui_brand
ui_page_header "All Makefile targets" "Reference · no command dumps" "prefix=${PREFIX:-<unset>}"

ui_note "Quick path: make help"
ui_cmd "make help"

ui_section "Setup"
ui_target "make init-config PREFIX=<name>" "Create terraform.tfvars.<name> from sample"
ui_target "make list-prefixes" "Saved tfvars files + terraform workspaces"
ui_target "make show-config PREFIX=<name>" "Intervention checklist before plan/apply"
ui_target "make workspace PREFIX=<name>" "Show/select workspace for PREFIX"

ui_section "Terraform lifecycle"
ui_target "make init PREFIX=<name>" "terraform init + select/create workspace <PREFIX>"
ui_target "make validate" "init + terraform validate"
ui_target "make fmt / fmt-check" "Format / check .tf files"
ui_target "make plan PREFIX=<name>" "terraform plan -var-file=…"
ui_target "make apply PREFIX=<name>" "terraform apply (TF_AUTO_APPROVE=yes for CI)"
ui_target "make destroy PREFIX=<name>" "terraform destroy"
ui_target "make outputs PREFIX=<name>" "Human-readable key outputs"
ui_target "make output-json PREFIX=<name>" "Full terraform output -json"

ui_section "Bastion connect"
ui_target "make show-bastion PREFIX=<name>" "Print SSH / ICE / SSM commands"
ui_target "make ssh-bastion PREFIX=<name>" "Interactive SSH (PEM)"
ui_target "make ice-bastion PREFIX=<name>" "Interactive EC2 Instance Connect"
ui_target "make ssm-bastion PREFIX=<name>" "Interactive SSM Session Manager"

ui_section "Docs & hygiene"
ui_target "make cost-report PREFIX=<name> INVENTORY=... PRICES=... COST_CONFIG=..." "Offline v1 cost artifacts; optional BILLING=...; docs/cost-report.md"
ui_target "make test-cost-report" "Offline cost export/reconciliation tests"
ui_target "make docs" "Regenerate docs/terraform-docs.md"
ui_target "make help-more" "This page"

ui_footer \
  "README.md · docs/README-full-reference.md" \
  "prefix=${PREFIX:-<unset>} · tfvars=terraform.tfvars.<PREFIX>"

# shellcheck source=lib/next_steps.sh
source "${TF_ROOT}/scripts/lib/next_steps.sh"
prereqs_suggest_next help-more "${PREFIX:-}"
