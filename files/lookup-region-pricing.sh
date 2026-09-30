#!/usr/bin/env bash
# Query AWS Price List API for on-demand list prices in var.aws_region.
# Requires: aws CLI, jq. Pricing API endpoint is always us-east-1.
set -euo pipefail

read_input() {
  if [ -n "${1:-}" ] && [ -f "$1" ]; then
    cat "$1"
  else
    cat
  fi
}

INPUT=$(read_input "${1:-}")
REGION=$(echo "$INPUT" | jq -r '.region // empty')
INSTANCE_TYPE=$(echo "$INPUT" | jq -r '.instance_type // "t3.medium"')

# Static us-east-1 fallbacks when API lookup fails.
FALLBACK_EC2="0.0416"
FALLBACK_NAT_HOURLY="0.045"
FALLBACK_NAT_DATA="0.045"
FALLBACK_PUBLIC_IPV4="0.005"
FALLBACK_GP3="0.08"
FALLBACK_EFS="0.30"
FALLBACK_S3="0.023"
FALLBACK_R53="0.50"

LOCATION="$REGION"
DYNAMIC="false"
SOURCE="static-fallback"

if [ -z "$REGION" ]; then
  jq -n \
    --arg ec2 "$FALLBACK_EC2" \
    --arg nat_h "$FALLBACK_NAT_HOURLY" \
    --arg nat_d "$FALLBACK_NAT_DATA" \
    --arg ipv4 "$FALLBACK_PUBLIC_IPV4" \
    --arg gp3 "$FALLBACK_GP3" \
    --arg efs "$FALLBACK_EFS" \
    --arg s3 "$FALLBACK_S3" \
    --arg r53 "$FALLBACK_R53" \
    --arg src "$SOURCE" \
    --arg dyn "$DYNAMIC" \
    --arg loc "" \
    --arg reg "" \
    '{
      ec2_hourly_usd: $ec2,
      nat_hourly_usd: $nat_h,
      nat_data_per_gb_usd: $nat_d,
      public_ipv4_hourly_usd: $ipv4,
      gp3_per_gb_month_usd: $gp3,
      efs_per_gb_month_usd: $efs,
      s3_per_gb_month_usd: $s3,
      route53_zone_month_usd: $r53,
      pricing_source: $src,
      dynamic: $dyn,
      pricing_location: $loc,
      region: $reg
    }'
  exit 0
fi

pricing_products() {
  local service_code="$1"
  shift
  aws pricing get-products \
    --region us-east-1 \
    --service-code "$service_code" \
    "$@" \
    --output json 2>/dev/null || echo '{"PriceList":[]}'
}

on_demand_usd() {
  local json="$1"
  local usage_pattern="$2"
  local unit="$3"
  local begin_range="${4:-0}"
  echo "$json" | jq -r \
    --arg usage_pattern "$usage_pattern" \
    --arg unit "$unit" \
    --arg begin_range "$begin_range" '
    [.PriceList[] | fromjson |
      select((.product.attributes.usagetype // "") | test($usage_pattern)) |
      .terms.OnDemand | to_entries[] | .value.priceDimensions | to_entries[] | .value |
      select(.unit == $unit and (.beginRange // "0") == $begin_range) |
      .pricePerUnit.USD] | first // empty
  '
}

pricing_location() {
  local json="$1"
  echo "$json" | jq -r '[.PriceList[] | fromjson | .product.attributes.location] | first // empty'
}

if command -v aws >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
  EC2_JSON=$(pricing_products AmazonEC2 \
    --filters \
      "Type=TERM_MATCH,Field=instanceType,Value=${INSTANCE_TYPE}" \
      "Type=TERM_MATCH,Field=regionCode,Value=${REGION}" \
      "Type=TERM_MATCH,Field=operatingSystem,Value=Linux" \
      "Type=TERM_MATCH,Field=tenancy,Value=Shared" \
      "Type=TERM_MATCH,Field=capacitystatus,Value=Used" \
      "Type=TERM_MATCH,Field=preInstalledSw,Value=NA")

  NAT_JSON=$(pricing_products AmazonEC2 \
    --filters \
      "Type=TERM_MATCH,Field=productFamily,Value=NAT Gateway" \
      "Type=TERM_MATCH,Field=regionCode,Value=${REGION}")

  IPV4_JSON=$(pricing_products AmazonVPC \
    --filters \
      "Type=TERM_MATCH,Field=regionCode,Value=${REGION}")

  EBS_JSON=$(pricing_products AmazonEC2 \
    --filters \
      "Type=TERM_MATCH,Field=productFamily,Value=Storage" \
      "Type=TERM_MATCH,Field=regionCode,Value=${REGION}" \
      "Type=TERM_MATCH,Field=volumeApiName,Value=gp3")

  EFS_JSON=$(pricing_products AmazonEFS \
    --filters \
      "Type=TERM_MATCH,Field=productFamily,Value=Storage" \
      "Type=TERM_MATCH,Field=regionCode,Value=${REGION}" \
      "Type=TERM_MATCH,Field=storageClass,Value=General Purpose")

  S3_JSON=$(pricing_products AmazonS3 \
    --filters \
      "Type=TERM_MATCH,Field=productFamily,Value=Storage" \
      "Type=TERM_MATCH,Field=regionCode,Value=${REGION}" \
      "Type=TERM_MATCH,Field=volumeType,Value=Standard")

  R53_JSON=$(pricing_products AmazonRoute53 \
    --filters \
      "Type=TERM_MATCH,Field=productFamily,Value=DNS Zone")

  EC2_RATE=$(on_demand_usd "$EC2_JSON" "BoxUsage:${INSTANCE_TYPE}$" "Hrs")
  NAT_HOURLY=$(on_demand_usd "$NAT_JSON" "(^|-)NatGateway-Hours$" "Hrs")
  NAT_DATA=$(on_demand_usd "$NAT_JSON" "(^|-)NatGateway-Bytes$" "GB")
  PUBLIC_IPV4_RATE=$(on_demand_usd "$IPV4_JSON" "(^|-)PublicIPv4:InUseAddress$" "Hrs")
  GP3_RATE=$(on_demand_usd "$EBS_JSON" "(^|:)VolumeUsage\\.gp3$" "GB-Mo")
  EFS_RATE=$(on_demand_usd "$EFS_JSON" "(^|-)TimedStorage-ByteHrs$" "GB-Mo")
  S3_RATE=$(on_demand_usd "$S3_JSON" "(^|-)TimedStorage-ByteHrs$" "GB-Mo")
  R53_RATE=$(on_demand_usd "$R53_JSON" "^HostedZone$" "HostedZone")
  LOCATION=$(pricing_location "$EC2_JSON")
  LOCATION=${LOCATION:-$REGION}

  if [ -n "$EC2_RATE" ] &&
    [ -n "$NAT_HOURLY" ] &&
    [ -n "$NAT_DATA" ] &&
    [ -n "$PUBLIC_IPV4_RATE" ] &&
    [ -n "$GP3_RATE" ] &&
    [ -n "$EFS_RATE" ] &&
    [ -n "$S3_RATE" ] &&
    [ -n "$R53_RATE" ]; then
    SOURCE="aws-pricing-api"
    DYNAMIC="true"
  else
    SOURCE="static-fallback-partial-api"
    DYNAMIC="false"
  fi
else
  EC2_RATE=""
  NAT_HOURLY=""
  NAT_DATA=""
  PUBLIC_IPV4_RATE=""
  GP3_RATE=""
  EFS_RATE=""
  S3_RATE=""
  R53_RATE=""
  SOURCE="static-fallback-no-aws-cli"
  DYNAMIC="false"
fi

EC2_RATE=${EC2_RATE:-$FALLBACK_EC2}
NAT_HOURLY=${NAT_HOURLY:-$FALLBACK_NAT_HOURLY}
NAT_DATA=${NAT_DATA:-$FALLBACK_NAT_DATA}
PUBLIC_IPV4_RATE=${PUBLIC_IPV4_RATE:-$FALLBACK_PUBLIC_IPV4}
GP3_RATE=${GP3_RATE:-$FALLBACK_GP3}
EFS_RATE=${EFS_RATE:-$FALLBACK_EFS}
S3_RATE=${S3_RATE:-$FALLBACK_S3}
R53_RATE=${R53_RATE:-$FALLBACK_R53}

jq -n \
  --arg ec2 "$EC2_RATE" \
  --arg nat_h "$NAT_HOURLY" \
  --arg nat_d "$NAT_DATA" \
  --arg ipv4 "$PUBLIC_IPV4_RATE" \
  --arg gp3 "$GP3_RATE" \
  --arg efs "$EFS_RATE" \
  --arg s3 "$S3_RATE" \
  --arg r53 "$R53_RATE" \
  --arg src "$SOURCE" \
  --arg dyn "$DYNAMIC" \
  --arg loc "$LOCATION" \
  --arg reg "$REGION" \
  '{
    ec2_hourly_usd: $ec2,
    nat_hourly_usd: $nat_h,
    nat_data_per_gb_usd: $nat_d,
    public_ipv4_hourly_usd: $ipv4,
    gp3_per_gb_month_usd: $gp3,
    efs_per_gb_month_usd: $efs,
    s3_per_gb_month_usd: $s3,
    route53_zone_month_usd: $r53,
    pricing_source: $src,
    dynamic: $dyn,
    pricing_location: $loc,
    region: $reg
  }'
