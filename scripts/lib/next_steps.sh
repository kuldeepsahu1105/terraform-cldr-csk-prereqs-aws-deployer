#!/usr/bin/env bash
# Suggest the next operator command after a standalone make/script completes.
set -euo pipefail

prereqs_suggest_next() {
  local action="${1:-}"
  local prefix="${2:-${PREREQS_PREFIX:-${PREFIX:-}}}"
  local p=""
  [[ -n "${prefix}" ]] && p=" PREFIX=${prefix}"

  # shellcheck source=ui.sh
  [[ -f "${BASH_SOURCE[0]%/*}/ui.sh" ]] && source "${BASH_SOURCE[0]%/*}/ui.sh"

  case "${action}" in
    init-config)
      ui_next_cmds \
        "make show-config${p}" "Verify required tfvars fields" \
        "make plan${p}" "Terraform plan" \
        "make apply${p}" "Create infra + write ${prefix:-<prefix>}-csk-prereqs.json"
      ;;
    init)
      ui_next_cmds \
        "make init-config${p}" "New or existing PREFIX + tfvars file" \
        "make plan${p}" "After tfvars are customized"
      ;;
    show-config)
      ui_next_cmds \
        "make plan${p}" "Review changes" \
        "make apply${p}" "Apply when checklist is clean"
      ;;
    plan)
      ui_next_cmds "make apply${p}" "Create or update AWS prereqs for this PREFIX"
      ;;
    apply)
      ui_next_cmds \
        "make show-outputs${p}" "JSON path + IAM CSV" \
        "make show-bastion${p}" "SSH / SSM / ICE commands" \
        "(e2e) make sync-config${p}" "In cldr-awc-aws-e2e-automation — needs awc.env + template first"
      ;;
    destroy)
      ui_next_cmds \
        "make list-prefixes" "See remaining environments" \
        "make init-config PREFIX=<name>" "Start a new PREFIX"
      ;;
    show-outputs)
      ui_next_cmds \
        "make show-bastion${p}" "Connect to install host" \
        "(e2e) make sync-config${p}" "Copy ${prefix:-<prefix>}-csk-prereqs.json into product_form"
      ;;
    show-bastion|ssh-bastion|ice-bastion|ssm-bastion)
      ui_next_cmds \
        "(e2e) make ready${p}" "Preflight awc.env + template + tfvars in e2e repo" \
        "(e2e) make install${p}" "Full stack when ready passes"
      ;;
    list-prefixes|workspace)
      ui_next_cmds \
        "make init-config${p}" "Create or pick PREFIX" \
        "make plan${p}" "After editing terraform.tfvars.<PREFIX>"
      ;;
    help|help-more)
      ui_next_cmds \
        "make init-config PREFIX=<name>" "Create terraform.tfvars.<name> + workspace" \
        "make show-config PREFIX=<name>" "Required field checklist" \
        "make plan PREFIX=<name> && make apply PREFIX=<name>" "Provision AWS prereqs"
      ;;
    *)
      return 0
      ;;
  esac
}
