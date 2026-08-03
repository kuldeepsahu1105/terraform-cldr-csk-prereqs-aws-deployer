#!/bin/bash
# Looks up the operator public IPv4 for bastion SSH/HTTPS allow-listing.
# Tries multiple endpoints; used by Terraform data.external.

set -euo pipefail

urls=(
  "https://checkip.amazonaws.com"
  "https://api.ipify.org"
  "https://ifconfig.me/ip"
)

for url in "${urls[@]}"; do
  if ip="$(curl -fsS --connect-timeout 5 --max-time 15 "$url" 2>/dev/null | tr -d '[:space:]')"; then
    if [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      printf '{"ip":"%s"}\n' "$ip"
      exit 0
    fi
  fi
done

echo "Failed to determine operator public IP from all lookup endpoints." >&2
echo "Set bastion_operator_public_ip in terraform.tfvars or bastion_include_current_ip = false." >&2
exit 1
