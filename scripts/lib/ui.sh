#!/usr/bin/env bash
# Structured terminal output for terraform prereqs operator messages.
set -euo pipefail

_PREREQS_TAGLINE='VPC · Bastion · IAM · S3 · EFS · DNS'
_PREREQS_DESC='AWS prereqs for Cloudera CSK / CCF / AWC installers'
_PREREQS_UI_WIDTH=72

ui_use_color() {
  [[ -z "${NO_COLOR:-}" && -z "${PREREQS_PLAIN:-}" ]] || return 1
  if [[ -n "${PREREQS_FORCE_COLOR:-}" ]]; then
    return 0
  fi
  [[ -t 2 ]]
}

if ui_use_color; then
  UI_RESET=$'\033[0m'
  UI_BOLD=$'\033[1m'
  UI_DIM=$'\033[2m'
  UI_CYAN=$'\033[36m'
  UI_GREEN=$'\033[32m'
  UI_YELLOW=$'\033[33m'
  UI_RED=$'\033[31m'
  UI_BLUE=$'\033[34m'
  UI_MAGENTA=$'\033[35m'
  UI_WHITE=$'\033[97m'
else
  UI_RESET= UI_BOLD= UI_DIM= UI_CYAN= UI_GREEN= UI_YELLOW= UI_RED= UI_BLUE= UI_MAGENTA= UI_WHITE=
fi

ui_stream() {
  printf '%b\n' "$*"
}

ui_blank() { ui_stream ""; }

ui_rule() {
  local char="${1:-─}" w="${_PREREQS_UI_WIDTH}" line
  line="$(printf '%*s' "${w}" '' | tr ' ' "${char}")"
  ui_stream "${UI_DIM}${line}${UI_RESET}"
}

ui_brand() {
  ui_blank
  ui_rule '═'
  ui_stream "${UI_BOLD}${UI_CYAN}  ✦  CSK PREREQS TERRAFORM${UI_RESET}"
  ui_stream "${UI_DIM}     ${_PREREQS_TAGLINE}${UI_RESET}"
  ui_rule '═'
}

ui_page_header() {
  local title="$1" subtitle="${2:-}" badge="${3:-}"
  local w="${_PREREQS_UI_WIDTH}"
  local inner=$((w - 4))
  local line badge_part=""
  ui_blank
  line="$(printf '%*s' "${inner}" '' | tr ' ' '─')"
  if [[ -n "${badge}" ]]; then
    badge_part=" ${UI_DIM}│${UI_RESET} ${UI_MAGENTA}${badge}${UI_RESET}"
  fi
  ui_stream "${UI_DIM}╭─ ${UI_BOLD}${UI_WHITE}${title}${UI_RESET}${badge_part}"
  ui_stream "${UI_DIM}│${UI_RESET}  ${line}"
  [[ -n "${subtitle}" ]] && ui_stream "${UI_DIM}│${UI_RESET}  ${UI_DIM}${subtitle}${UI_RESET}"
  ui_stream "${UI_DIM}╰${line}╯${UI_RESET}"
}

ui_section() {
  ui_blank
  ui_stream "${UI_BOLD}${UI_BLUE}▸ ${1}${UI_RESET}"
  ui_stream "${UI_DIM}  $(printf '%.0s─' {1..32})${UI_RESET}"
}

ui_step() {
  ui_stream "  ${UI_BOLD}${UI_CYAN}${1}.${UI_RESET} ${UI_BOLD}${UI_GREEN}${2}${UI_RESET}"
  ui_stream "     ${UI_DIM}${3}${UI_RESET}"
}

ui_cmd() {
  ui_stream "  ${UI_BOLD}${UI_GREEN}❯ ${1}${UI_RESET}"
}

ui_target() {
  local cmd="$1" desc="$2" pad=28
  if ((${#cmd} >= pad)); then
    ui_stream "  ${UI_GREEN}${cmd}${UI_RESET}  ${UI_DIM}${desc}${UI_RESET}"
  else
    printf -v _tpad '%*s' $((pad - ${#cmd})) ''
    ui_stream "  ${UI_GREEN}${cmd}${UI_RESET}${_tpad}${UI_DIM}${desc}${UI_RESET}"
  fi
}

ui_note() {
  ui_stream "  ${UI_DIM}· $*${UI_RESET}"
}

ui_kv() {
  local key="$1" val="$2"
  local width=$((18 - ${#key}))
  ((width > 0)) || width=1
  printf -v _pad '%*s' "${width}" ''
  ui_stream "  ${UI_DIM}${key}:${UI_RESET}${_pad}${val}"
}

ui_ok() { ui_stream "  ${UI_GREEN}✓${UI_RESET}  $*"; }
ui_warn() { ui_stream "  ${UI_YELLOW}⚠${UI_RESET}  $*"; }
ui_fail() { ui_stream "  ${UI_RED}✗${UI_RESET}  $*"; }

ui_flow() {
  local items=("$@") line="" i item
  for i in "${!items[@]}"; do
    item="${items[$i]}"
    if [[ "${i}" -eq 0 ]]; then
      line="${UI_BOLD}${item}${UI_RESET}"
    else
      line="${line} ${UI_DIM}→${UI_RESET} ${UI_BOLD}${item}${UI_RESET}"
    fi
  done
  ui_stream "  ${line}"
}

ui_footer() {
  ui_blank
  ui_rule '·'
  ui_stream "${UI_DIM}  Tips${UI_RESET}"
  while (($# > 0)); do
    ui_note "$1"
    shift
  done
  ui_rule '·'
}

ui_result() {
  local status="$1" msg="$2"
  ui_blank
  case "${status}" in
    ok) ui_stream "${UI_BOLD}${UI_GREEN}  ✔ SUCCESS${UI_RESET}  ${msg}" ;;
    warn) ui_stream "${UI_BOLD}${UI_YELLOW}  ⚠ WARNING${UI_RESET}  ${msg}" ;;
    fail) ui_stream "${UI_BOLD}${UI_RED}  ✗ BLOCKED${UI_RESET}  ${msg}" ;;
  esac
}

ui_next() {
  ui_blank
  ui_stream "${UI_DIM}Next step:${UI_RESET} ${UI_BOLD}${UI_GREEN}$*${UI_RESET}"
}

ui_next_cmds() {
  local cmd desc
  ui_blank
  ui_rule '─'
  ui_stream "${UI_BOLD}${UI_CYAN}What to run next${UI_RESET}"
  ui_stream "${UI_DIM}  From this repo root.${UI_RESET}"
  ui_blank
  while (($# >= 2)); do
    cmd="$1"
    desc="$2"
    shift 2
    ui_stream "  ${UI_BOLD}${UI_GREEN}❯ ${cmd}${UI_RESET}"
    ui_stream "    ${UI_DIM}· ${desc}${UI_RESET}"
    ui_blank
  done
  ui_rule '─'
}
