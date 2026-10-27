#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
script="${repo_root}/scripts/ccf-dns/sync-public-records.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

bin="${tmp}/bin"
live="${tmp}/live"
custom="${tmp}/custom"
calls="${tmp}/calls"
mkdir -p "$bin"
: > "$calls"

cat > "${bin}/caddy" <<'EOF'
#!/usr/bin/env bash
printf 'caddy %s\n' "$*" >> "$CALLS"
[[ "${FAILURE:-}" != "validation" ]]
EOF

cat > "${bin}/systemctl" <<'EOF'
#!/usr/bin/env bash
printf 'systemctl %s\n' "$*" >> "$CALLS"
[[ "${FAILURE:-}" != "reload" ]]
EOF
chmod +x "${bin}/caddy" "${bin}/systemctl"

run_caddy() {
  env \
    PATH="${bin}:${PATH}" \
    CALLS="$calls" \
    FAILURE="${1:-}" \
    CCF_CADDY_LIVE_DIR="$live" \
    CCF_CADDY_MAIN_CONFIG="${tmp}/Caddyfile" \
    CCF_CADDY_SERVICE="caddy-test" \
    bash "$script" caddy \
      --base-domain example.com \
      --prefix ccf \
      --nlb-dns internal.example.com \
      --out-dir "${2:-$live}"
}

run_caddy
grep -qx "caddy validate --config ${tmp}/Caddyfile --adapter caddyfile" "$calls"
grep -qx "systemctl reload caddy-test" "$calls"
test -f "${live}/ccf.caddyfile"
grep -q 'tls_server_name app.ccf.example.com' "${live}/ccf.caddyfile"
! grep -q 'tls_insecure_skip_verify' "${live}/ccf.caddyfile"

: > "$calls"
run_caddy "" "$custom"
test -f "${custom}/ccf.caddyfile"
test ! -s "$calls"

: > "$calls"
if run_caddy validation; then
  printf 'expected Caddy validation failure\n' >&2
  exit 1
fi
! grep -q '^systemctl ' "$calls"

: > "$calls"
if run_caddy reload; then
  printf 'expected Caddy reload failure\n' >&2
  exit 1
fi
grep -q '^systemctl reload caddy-test$' "$calls"

printf 'CCF Caddy reload contract passed\n'
