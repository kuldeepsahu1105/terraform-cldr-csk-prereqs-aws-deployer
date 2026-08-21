#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-}"
TF_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/common.sh
source "${TF_ROOT}/scripts/lib/common.sh"

prepare_terraform

out_raw() {
  "${TF}" -chdir="${TF_ROOT}" output -raw "$1" 2>/dev/null || true
}

case "${MODE}" in
  ssh)
    cmd="$(out_raw bastion_ssh_login_command)"
    [[ -n "${cmd}" ]] || die "SSH not enabled (bastion_ssm_only may be true)"
    ;;
  ice)
    cmd="$(out_raw bastion_ice_connect_command)"
    [[ -n "${cmd}" ]] || die "EC2 Instance Connect requires SSH on bastion (bastion_ssm_only=false)"
    ;;
  ssm)
    cmd="$(out_raw bastion_ssm_connect_command)"
    [[ -n "${cmd}" ]] || die "SSM not enabled (bastion_enable_ssm=false)"
    ;;
  *)
    die "Usage: bastion-connect.sh {ssh|ice|ssm}"
    ;;
esac

eval "${cmd}"
