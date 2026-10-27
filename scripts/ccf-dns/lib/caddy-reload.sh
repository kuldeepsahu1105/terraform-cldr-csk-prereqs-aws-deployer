#!/usr/bin/env bash

reload_caddy() {
  local main_config="${1:-/etc/caddy/Caddyfile}"
  local service="${2:-caddy}"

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
