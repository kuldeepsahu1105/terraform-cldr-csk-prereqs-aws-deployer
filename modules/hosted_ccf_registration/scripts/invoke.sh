#!/usr/bin/env bash
set -euo pipefail

if [[ -z "${CCF_TRANSPORT_COMMAND:-}" || "${CCF_TRANSPORT_COMMAND}" != /* ]]; then
  printf 'CCF_TRANSPORT_COMMAND must be an absolute executable path.\n' >&2
  exit 2
fi

if [[ ! -x "${CCF_TRANSPORT_COMMAND}" ]]; then
  printf 'CCF transport is not executable: %s\n' "${CCF_TRANSPORT_COMMAND}" >&2
  exit 2
fi

exec "${CCF_TRANSPORT_COMMAND}"
