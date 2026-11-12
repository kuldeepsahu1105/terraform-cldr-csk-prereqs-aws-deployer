#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
core="${repo_root}/scripts/ccf-dns/sync-awc-core.sh"
ds="${repo_root}/scripts/ccf-dns/sync-awc-data-services.sh"
private="${repo_root}/scripts/ccf-dns/sync-private-records.sh"
public="${repo_root}/scripts/ccf-dns/sync-public-records.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

bin="${tmp}/bin"
calls="${tmp}/calls"
mkdir -p "$bin"
: > "$calls"

cat > "${bin}/aws" <<'EOF'
#!/usr/bin/env bash
printf 'aws %s\n' "$*" >> "$CALLS"
case "$*" in
  *"get-hosted-zone"*"HostedZone.Name"*) printf 'example.com.\n' ;;
  *"get-hosted-zone"*"PrivateZone"*)
    if [[ "$*" == *"--id ZPRIVATE"* ]]; then printf 'true\n'; else printf 'false\n'; fi
    ;;
  *"list-resource-record-sets"*)
    query=""
    while [[ $# -gt 0 ]]; do
      if [[ "$1" == "--query" ]]; then query="$2"; break; fi
      shift
    done
    fqdn="${query#*Name==\\'}"
    fqdn="${fqdn%%.\\'*}"
    case "${AWS_RECORD_STATE:-create}" in
      create) printf '[]\n' ;;
      upsert) printf '[{"Type":"A","TTL":60,"ResourceRecords":[{"Value":"192.0.2.99"}]}]\n' ;;
      skip-public) printf '[{"Type":"A","TTL":300,"ResourceRecords":[{"Value":"192.0.2.10"}]}]\n' ;;
      skip-private) printf '[{"Type":"A","AliasTarget":{"DNSName":"internal.example.com.","HostedZoneId":"ZNLB"}}]\n' ;;
    esac
    ;;
  *"change-resource-record-sets"*) : ;;
  *) printf 'unexpected aws call: %s\n' "$*" >&2; exit 1 ;;
esac
EOF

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
chmod +x "${bin}/aws" "${bin}/caddy" "${bin}/systemctl"

export PATH="${bin}:${PATH}"
export CALLS="$calls"

export AWS_RECORD_STATE=create
: > "$calls"
bash "$private" --base-domain example.com --prefix ccf --region us-east-1 \
  --nlb-dns internal.example.com --private-zone-id ZPRIVATE \
  --nlb-hosted-zone-id ZNLB --dry-run > "${tmp}/private-summary"
grep -q 'Planned provisioning summary' "${tmp}/private-summary"
test "$(grep -c '^  .*\.ccf\.example\.com  A ALIAS -> internal.example.com$' "${tmp}/private-summary")" -eq 9
test "$(grep -c '^aws route53 list-resource-record-sets ' "$calls")" -eq 9
test "$(grep -c '^aws route53 get-hosted-zone ' "$calls")" -eq 2
! grep -qE 'list-hosted-zones|describe-load-balancers|change-resource-record-sets' "$calls"

: > "$calls"
bash "$public" all --base-domain example.com --prefix ccf \
  --bastion-ip 192.0.2.10 --nlb-dns internal.example.com \
  --hosted-zone-id ZPUBLIC --out-dir "${tmp}/dry-run" --dry-run > "${tmp}/public-summary"
grep -q 'Planned Route53 summary' "${tmp}/public-summary"
grep -q 'Planned Caddy summary' "${tmp}/public-summary"
test "$(grep -c '^  .*\.ccf\.example\.com  A 192.0.2.10$' "${tmp}/public-summary")" -eq 9
test "$(grep -c '^  .*\.ccf\.example\.com  https://internal.example.com:443$' "${tmp}/public-summary")" -eq 9
test "$(grep -c '^aws route53 list-resource-record-sets ' "$calls")" -eq 9
test "$(grep -c '^aws route53 get-hosted-zone ' "$calls")" -eq 2
! grep -qE 'list-hosted-zones|change-resource-record-sets' "$calls"
test ! -e "${tmp}/dry-run"

targets=()
services=(cai cde cdf cdv cdx cle cos csa csm cwo)
for service in "${services[@]}"; do
  targets+=(--target "${service}=${service}.internal.example.com")
done

core_out="${tmp}/core"
bash "$core" caddy \
  --base-domain example.com \
  --prefix awc \
  --target core.internal.example.com \
  --out-dir "$core_out"
core_file="${core_out}/awc.caddyfile"
test "$(grep -Ec '^(console|knox|registry)\.awc\.example\.com \{' "$core_file")" -eq 3
grep -q 'reverse_proxy https://core.internal.example.com:443' "$core_file"
! grep -q 'tls_insecure_skip_verify' "$core_file"

ds_out="${tmp}/ds"
bash "$ds" caddy \
  --base-domain example.com \
  --prefix demo \
  "${targets[@]}" \
  --out-dir "$ds_out"
test "$(find "$ds_out" -name 'awc-ds-*.caddyfile' | wc -l | tr -d ' ')" -eq 10
test "$(grep -hEc '^[a-z0-9.-]+\.example\.com \{' "$ds_out"/awc-ds-*.caddyfile | awk '{sum += $1} END {print sum}')" -eq 29
cat > "${tmp}/expected-hosts" <<'EOF'
cdf.console-demo-cdf.apps.demo-cdf-cluster.example.com
console-demo-cai.apps.demo-cai-cluster.example.com
console-demo-cde.apps.demo-cde-cluster.example.com
console-demo-cdf.apps.demo-cdf-cluster.example.com
demo-cdv.demo-cdv-cluster.example.com
demo-cdx.demo-cdx-cluster.example.com
demo-cle-admin.demo-cle-cluster.example.com
demo-cle.demo-cle-cluster.example.com
demo-cos-s3.demo-cos.example.com
demo-csa-ssb-sse.demo-csa-cluster.example.com
demo-csm-kafka-0-broker.demo-csm-cluster.example.com
demo-csm-kafka-1-broker.demo-csm-cluster.example.com
demo-csm-kafka-2-broker.demo-csm-cluster.example.com
demo-csm-kafka.demo-csm-cluster.example.com
demo-csm-surveyor.demo-csm-cluster.example.com
demo-cwo-airflow-api-server.demo-cwo-cluster.example.com
knox.demo-cai-cluster.example.com
knox.demo-cde-cluster.example.com
knox.demo-cdf-cluster.example.com
knox.demo-cdv-cluster.example.com
knox.demo-cdx-cluster.example.com
knox.demo-cle-cluster.example.com
knox.demo-cos.example.com
knox.demo-csa-cluster.example.com
knox.demo-csm-cluster.example.com
knox.demo-cwo-cluster.example.com
vault-demo-cai.apps.demo-cai-cluster.example.com
vault-demo-cde.apps.demo-cde-cluster.example.com
vault-demo-cdf.apps.demo-cdf-cluster.example.com
EOF
grep -hE '^[a-z0-9.-]+\.example\.com \{' "$ds_out"/awc-ds-*.caddyfile \
  | awk '{print $1}' | sort > "${tmp}/actual-hosts"
diff -u "${tmp}/expected-hosts" "${tmp}/actual-hosts"
for service in "${services[@]}"; do
  grep -q "reverse_proxy https://${service}.internal.example.com:443" \
    "${ds_out}/awc-ds-${service}.caddyfile"
done
grep -q '^cdf\.console-demo-cdf\.apps\.demo-cdf-cluster\.example\.com {' \
  "${ds_out}/awc-ds-cdf.caddyfile"
grep -q '^demo-csm-kafka-2-broker\.demo-csm-cluster\.example\.com {' \
  "${ds_out}/awc-ds-csm.caddyfile"
! grep -R -q 'tls_insecure_skip_verify' "$ds_out"

insecure_out="${tmp}/insecure"
bash "$core" caddy \
  --base-domain example.com \
  --prefix awc \
  --target core.internal.example.com \
  --out-dir "$insecure_out" \
  --tls-insecure-skip-verify
grep -q 'tls_insecure_skip_verify' "${insecure_out}/awc.caddyfile"

: > "$calls"
export AWS_RECORD_STATE=create
bash "$ds" route53 \
  --base-domain example.com \
  --prefix demo \
  --bastion-ip 192.0.2.10 \
  --hosted-zone-id ZPUBLIC \
  --dry-run
test "$(grep -c '^aws route53 list-resource-record-sets ' "$calls")" -eq 29
! grep -q 'change-resource-record-sets' "$calls"

: > "$calls"
bash "$core" route53 \
  --base-domain example.com \
  --prefix awc \
  --bastion-ip 192.0.2.10 \
  --hosted-zone-id ZPUBLIC
test "$(grep -c 'change-resource-record-sets' "$calls")" -eq 3
grep -q 'CREATE' "$calls"

: > "$calls"
export AWS_RECORD_STATE=upsert
bash "$core" route53 \
  --base-domain example.com \
  --prefix awc \
  --bastion-ip 192.0.2.10 \
  --hosted-zone-id ZPUBLIC \
  --yes
test "$(grep -c 'change-resource-record-sets' "$calls")" -eq 3
grep -q 'UPSERT' "$calls"

: > "$calls"
export AWS_RECORD_STATE=skip-public
bash "$core" route53 \
  --base-domain example.com \
  --prefix awc \
  --bastion-ip 192.0.2.10 \
  --hosted-zone-id ZPUBLIC \
  --yes
! grep -q 'change-resource-record-sets' "$calls"

: > "$calls"
export AWS_RECORD_STATE=skip-private
bash "$private" \
  --base-domain example.com \
  --region us-east-1 \
  --nlb-dns internal.example.com \
  --private-zone-id ZPRIVATE \
  --nlb-hosted-zone-id ZNLB \
  --fqdn console.awc.example.com \
  --fqdn nested.service.awc.example.com \
  --yes
test "$(grep -c '^aws route53 list-resource-record-sets ' "$calls")" -eq 2
! grep -q 'change-resource-record-sets' "$calls"

live="${tmp}/live"
: > "$calls"
export CCF_CADDY_LIVE_DIR="$live"
export CCF_CADDY_MAIN_CONFIG="${tmp}/Caddyfile"
export CCF_CADDY_SERVICE="caddy-test"
unset AWS_RECORD_STATE
bash "$ds" caddy \
  --base-domain example.com \
  --prefix demo \
  "${targets[@]}"
test "$(grep -c '^caddy validate ' "$calls")" -eq 1
test "$(grep -c '^systemctl reload caddy-test$' "$calls")" -eq 1

: > "$calls"
if FAILURE=validation bash "$ds" caddy \
  --base-domain example.com \
  --prefix demo \
  "${targets[@]}"; then
  printf 'expected DS Caddy validation failure\n' >&2
  exit 1
fi
! grep -q '^systemctl ' "$calls"

: > "$calls"
if FAILURE=reload bash "$ds" caddy \
  --base-domain example.com \
  --prefix demo \
  "${targets[@]}"; then
  printf 'expected DS Caddy reload failure\n' >&2
  exit 1
fi
grep -q '^systemctl reload caddy-test$' "$calls"

bash "$core" --help >/dev/null
bash "$ds" --help >/dev/null
bash "$private" --help >/dev/null

printf 'AWC DNS and Caddy contract passed\n'
