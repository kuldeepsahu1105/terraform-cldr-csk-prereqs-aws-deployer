#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"
sed "s|/etc/caddy/Caddyfile.d|$tmp/live|g" \
  "$root/scripts/ccf-dns/ccf_dns_pub.sh" > "$tmp/ccf_dns_pub.sh"

cat > "$tmp/bin/caddy" <<'EOF'
#!/usr/bin/env bash
echo "caddy $*" >> "$CALLS"
[[ "${FAIL_VALIDATION:-false}" != true ]]
EOF
cat > "$tmp/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "systemctl $*" >> "$CALLS"
EOF
chmod +x "$tmp/bin/caddy" "$tmp/bin/systemctl"
export PATH="$tmp/bin:$PATH" CALLS="$tmp/calls"
: > "$CALLS"

bash "$tmp/ccf_dns_pub.sh" caddy
test "$(grep -c '^caddy validate ' "$CALLS")" -eq 1
test "$(grep -c '^systemctl reload caddy$' "$CALLS")" -eq 1
test -s "$tmp/live/ccf.caddyfile"

: > "$CALLS"
if FAIL_VALIDATION=true bash "$tmp/ccf_dns_pub.sh" caddy; then
  echo "Expected Caddy validation failure" >&2
  exit 1
fi
! grep -q '^systemctl ' "$CALLS"

: > "$CALLS"
bash "$tmp/ccf_dns_pub.sh" caddy --dry-run
bash "$tmp/ccf_dns_pub.sh" caddy --out-dir "$tmp/custom"
test ! -s "$CALLS"
