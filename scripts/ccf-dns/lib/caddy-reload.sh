#!/usr/bin/env bash
# Shared helper sourced by CCF/AWC generators after live snippets are written.
# It validates the complete imported Caddyfile and reloads the selected systemd
# service only when validation succeeds. It is not intended to run directly.

caddy_reload_usage() {
  cat <<'EOF'
Validates the complete imported Caddy configuration and runs systemctl reload
exactly once so changes take effect without stopping the service. This
executable is normally sourced by the DNS synchronization tools.

Usage:
  caddy-reload.sh --help

Defaults used by callers:
  Main config: /etc/caddy/Caddyfile
  Service:     caddy

Examples:
  # Documentation-only dry run; no validation or reload occurs.
  caddy-reload.sh --help

  # Live use after reviewing the parent command's dry run.
  sudo -E sync-public-records.sh caddy --base-domain example.com \
    --prefix ccf --nlb-dns internal.example.com

Safety:
  Validation always precedes reload. On validation failure Caddy is not
  reloaded; on reload failure generated files remain on disk. This helper does
  not access AWS, write Caddy files, or alter TLS verification.

Where to run:
  Only on the bastion or other host that runs the target Caddy systemd service
  and has the complete main configuration plus imported snippets.
EOF
}

reload_caddy() {
  local main_config="${1:-/etc/caddy/Caddyfile}"
  local service="${2:-caddy}"

  # Validate the complete imported configuration before touching the running
  # service. Generated snippets intentionally remain on disk if reload fails.
  command -v caddy >/dev/null 2>&1 \
    || die "'caddy' is required to validate the generated configuration."
  command -v systemctl >/dev/null 2>&1 \
    || die "'systemctl' is required to reload Caddy."

  log "Validating ${main_config} (including imported configuration)..."
  caddy validate --config "$main_config" --adapter caddyfile \
    || die "Caddy configuration validation failed; Caddy was not reloaded."

  log "Reloading ${service}..."
  systemctl reload "$service" \
    || die "Caddy reload failed; generated configuration remains on disk."
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  case "${1:-}" in
    -h|--help) caddy_reload_usage ;;
    *)
      caddy_reload_usage >&2
      printf '\nERROR: invoke this helper through a DNS synchronization script.\n' >&2
      exit 2
      ;;
  esac
fi
