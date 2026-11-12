#!/usr/bin/env bash

reload_caddy() {
  log "Validating /etc/caddy/Caddyfile (including imported configuration)..."
  caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile \
    || die "Caddy configuration validation failed; Caddy was not reloaded."
  log "Reloading Caddy..."
  systemctl reload caddy \
    || die "Caddy reload failed; generated configuration remains on disk."
}
