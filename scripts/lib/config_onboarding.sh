#!/usr/bin/env bash
# Interactive terraform.tfvars onboarding for prereqs deployer.
set -euo pipefail

PREREQS_CHOSEN_PREFIX=""

prereqs_list_saved_prefixes() {
  local f name legacy prefix_from_legacy seen=$'\n'
  shopt -s nullglob
  for f in "${TF_ROOT}"/terraform.tfvars.*; do
    [[ -f "${f}" ]] || continue
    name="${f##*/terraform.tfvars.}"
    [[ "${name}" == "example" || "${name}" == "sample" ]] && continue
    printf '%s\n' "${name}"
    seen+="${name}"$'\n'
  done
  legacy="${TF_ROOT}/terraform.tfvars"
  if [[ -f "${legacy}" ]]; then
    prefix_from_legacy="$(_tf_read_var "${legacy}" prefix || true)"
    if [[ -n "${prefix_from_legacy}" && "${seen}" != *$'\n'"${prefix_from_legacy}"$'\n'* ]]; then
      printf '%s\n' "${prefix_from_legacy}"
    fi
  fi
  shopt -u nullglob
}

prereqs_count_saved_prefixes() {
  prereqs_list_saved_prefixes | grep -c . || true
}

prereqs_tfvars_summary() {
  local tfvars="$1"
  [[ -f "${tfvars}" ]] || return 0
  ui_kv "prefix" "$(_tf_read_var "${tfvars}" prefix || echo ?)"
  ui_kv "aws_region" "$(_tf_read_var "${tfvars}" aws_region || echo ?)"
  ui_kv "parent_hosted_zone" "$(_tf_read_var "${tfvars}" parent_hosted_zone || echo ?)"
  local owner
  owner="$(grep -E '[[:space:]]Owner[[:space:]]*=' "${tfvars}" 2>/dev/null | head -1 \
    | sed -E 's/.*=[[:space:]]*"([^"]+)".*/\1/' || true)"
  ui_kv "tags.Owner" "${owner:-?}"
}

# Required tfvars fields — shown before plan/apply (manual init-config exit + show-config).
prereqs_print_required_tfvars_guide() {
  local prefix="${1:-<PREFIX>}"
  ui_section "Edit terraform.tfvars.${prefix} before make plan / apply"
  ui_note "[REQUIRED] prefix — must match workspace name (4–10 chars)"
  ui_note "[REQUIRED] aws_region"
  ui_note "[REQUIRED] bastion_ssh_allowed_cidrs — your public IP/32 (not 203.0.113.x template)"
  ui_note "[REQUIRED] parent_hosted_zone — Route53 zone you control"
  ui_note "[REQUIRED] tags.Owner — team or owner (not placeholder)"
  ui_note "[REVIEW] vpc_cidr · create_public_subnet"
  ui_note "[REVIEW] enable_private_subnet_internal_elb_tag=true (default) — private subnet kubernetes.io/role/internal-elb"
  ui_note "[REVIEW] enable_public_subnet_elb_tag — true for legacy/tp CSK (e2e auto-tfvars); false for cluster-manager"
  ui_note "Full AWC install also needs config/awc.env + product_form.template.yaml — see e2e docs/CONFIG-BEFORE-INSTALL.md"
}

# 0=continue · 2=manual exit
prereqs_prompt_configure_mode() {
  local choice=""
  if [[ ! -t 0 && ! -r /dev/tty ]]; then
    return 0
  fi
  ui_section "How do you want to configure?"
  ui_note "1) Continue — pick or create PREFIX and terraform.tfvars.<PREFIX>"
  ui_note "2) Manual — exit; edit terraform.tfvars.<PREFIX> yourself, then make plan"
  while true; do
    printf "Choice [1/2] (default 1): " >/dev/tty
    read -r choice </dev/tty || return 1
    choice="$(printf '%s' "${choice}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"
    [[ -z "${choice}" || "${choice}" == "1" || "${choice}" == "c" || "${choice}" == "continue" ]] && return 0
    case "${choice}" in
      2|m|manual|exit|q|quit) return 2 ;;
      *) echo "Enter 1 (continue) or 2 (manual edit)" >/dev/tty ;;
    esac
  done
}

prereqs_prompt_select_prefix() {
  local -a existing=() choice="" idx i=1 p tfvars
  mapfile -t existing < <(prereqs_list_saved_prefixes)
  if ((${#existing[@]} == 0)); then
    return 1
  fi

  if ((${#existing[@]} == 1)); then
    p="${existing[0]}"
    tfvars="$(managed_tfvars_path "${p}")"
    ui_section "Existing environment (1 saved)"
    prereqs_tfvars_summary "${tfvars}"
    printf "Use PREFIX=%s? [Y/n/new]: " "${p}" >/dev/tty
    read -r choice </dev/tty || return 1
    choice="$(printf '%s' "${choice}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"
    if [[ -z "${choice}" || "${choice}" == "y" || "${choice}" == "yes" ]]; then
      PREREQS_CHOSEN_PREFIX="${p}"
      return 0
    fi
    [[ "${choice}" == "n" || "${choice}" == "new" ]] && return 1
  fi

  ui_section "Saved environments"
  ui_note "Pick existing PREFIX or enter n for new"
  for p in "${existing[@]}"; do
    tfvars="$(managed_tfvars_path "${p}")"
    ui_kv "${i}) ${p}" "$(_tf_read_var "${tfvars}" aws_region || echo region=?)"
    i=$((i + 1))
  done
  ui_note "n) New PREFIX"

  while true; do
    printf "Choice [1-%s/n]: " "$((${#existing[@]}))" >/dev/tty
    read -r choice </dev/tty || return 1
    choice="$(printf '%s' "${choice}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"
    if [[ "${choice}" == "n" || "${choice}" == "new" ]]; then
      return 1
    fi
    if [[ "${choice}" =~ ^[0-9]+$ ]]; then
      idx=$((choice - 1))
      if (( idx >= 0 && idx < ${#existing[@]} )); then
        PREREQS_CHOSEN_PREFIX="${existing[$idx]}"
        return 0
      fi
      echo "Enter 1-${#existing[@]} or n" >/dev/tty
      continue
    fi
    for p in "${existing[@]}"; do
      if [[ "${p}" == "${choice}" ]]; then
        PREREQS_CHOSEN_PREFIX="${p}"
        return 0
      fi
    done
    echo "Not found — enter number, PREFIX name, or n" >/dev/tty
  done
}

prereqs_prompt_new_prefix() {
  local current="${1:-}" p=""
  while true; do
    if [[ -n "${current}" ]]; then
      printf "New PREFIX [%s]: " "${current}" >/dev/tty
    else
      printf "New PREFIX (4-10 chars, e.g. coetest): " >/dev/tty
    fi
    read -r p </dev/tty || return 1
    p="$(printf '%s' "${p}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"
    [[ -z "${p}" && -n "${current}" ]] && p="${current}"
    [[ -n "${p}" ]] || { echo "PREFIX required" >/dev/tty; continue; }
    if [[ "${p}" =~ ^[a-z0-9][a-z0-9-]{2,8}[a-z0-9]$|^[a-z0-9]{4,10}$ ]]; then
      PREREQS_CHOSEN_PREFIX="${p}"
      return 0
    fi
    echo "Invalid PREFIX — 4–10 chars, lowercase a-z, 0-9, hyphen" >/dev/tty
  done
}

prereqs_interactive_init_config() {
  local prefix="${PREFIX:-}"
  prereqs_prompt_configure_mode
  local mode_rc=$?
  if [[ "${mode_rc}" -eq 2 ]]; then
    ui_section "Manual edit — update tfvars, then come back"
    prereqs_print_required_tfvars_guide "${prefix:-<PREFIX>}"
    ui_next_cmds \
      "make show-config PREFIX=<name>" "Checklist — exits if placeholders remain" \
      "make plan PREFIX=<name>" "Review terraform changes" \
      "make apply PREFIX=<name>" "Create VPC, bastion, IAM, DNS"
    return 2
  fi
  [[ "${mode_rc}" -eq 0 ]] || return 1

  if [[ -z "${prefix}" ]]; then
    if prereqs_prompt_select_prefix; then
      prefix="${PREREQS_CHOSEN_PREFIX}"
    else
      ui_section "New environment"
      prereqs_prompt_new_prefix "" || return 1
      prefix="${PREREQS_CHOSEN_PREFIX}"
    fi
  fi
  [[ -n "${prefix}" ]] || return 1
  PREFIX="${prefix}"
  return 0
}
