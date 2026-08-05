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

# AWS Price List API location labels (region -> location).
declare -A REGION_LOCATION=(
  ["us-east-1"]="US East (N. Virginia)"
  ["us-east-2"]="US East (Ohio)"
  ["us-west-1"]="US West (N. California)"
  ["us-west-2"]="US West (Oregon)"
  ["eu-west-1"]="EU (Ireland)"
  ["eu-west-2"]="EU (London)"
  ["eu-west-3"]="EU (Paris)"
  ["eu-central-1"]="EU (Frankfurt)"
  ["eu-north-1"]="EU (Stockholm)"
  ["ap-south-1"]="Asia Pacific (Mumbai)"
  ["ap-southeast-1"]="Asia Pacific (Singapore)"
  ["ap-southeast-2"]="Asia Pacific (Sydney)"
  ["ap-northeast-1"]="Asia Pacific (Tokyo)"
  ["ap-northeast-2"]="Asia Pacific (Seoul)"
  ["ap-northeast-3"]="Asia Pacific (Osaka)"
  ["ca-central-1"]="Canada (Central)"
  ["sa-east-1"]="South America (Sao Paulo)"
  ["me-south-1"]="Middle East (Bahrain)"
  ["af-south-1"]="Africa (Cape Town)"
)

# Static us-east-1 fallbacks when API lookup fails.
FALLBACK_EC2="0.0416"
FALLBACK_NAT_HOURLY="0.045"
FALLBACK_NAT_DATA="0.045"
FALLBACK_GP3="0.08"
FALLBACK_EFS="0.30"
FALLBACK_S3="0.023"
FALLBACK_R53="0.50"

LOCATION="${REGION_LOCATION[$REGION]:-}"
DYNAMIC="false"
SOURCE="static-fallback"

if [ -z "$REGION" ]; then
  jq -n \
    --arg ec2 "$FALLBACK_EC2" \
    --arg nat_h "$FALLBACK_NAT_HOURLY" \
    --arg nat_d "$FALLBACK_NAT_DATA" \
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

if [ -z "$LOCATION" ]; then
  LOCATION="US East (N. Virginia)"
  SOURCE="static-fallback-unmapped-region"
else
  SOURCE="aws-pricing-api"
  DYNAMIC="true"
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

first_on_demand_usd() {
  # Extract first OnDemand USD rate from a PriceList JSON blob.
  local json="$1"
  local unit="${2:-Hrs}"
  echo "$json" | jq -r --arg unit "$unit" '
    [.PriceList[] | fromjson |
      .terms.OnDemand | to_entries[] | .value.priceDimensions | to_entries[] | .value |
      select(.unit == $unit) | .pricePerUnit.USD] | first // empty
  '
}

first_on_demand_usd_by_description() {
  local json="$1"
  local pattern="$2"
  echo "$json" | jq -r --arg pat "$pattern" '
    [.PriceList[] | fromjson |
      .terms.OnDemand | to_entries[] | .value.priceDimensions | to_entries[] | .value |
      select(.description | test($pat; "i")) | .pricePerUnit.USD] | first // empty
  '
}

if command -v aws >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 && [ "$DYNAMIC" = "true" ]; then
  EC2_JSON=$(pricing_products AmazonEC2 \
    --filters \
      "Type=TERM_MATCH,Field=instanceType,Value=${INSTANCE_TYPE}" \
      "Type=TERM_MATCH,Field=location,Value=${LOCATION}" \
      "Type=TERM_MATCH,Field=operatingSystem,Value=Linux" \
      "Type=TERM_MATCH,Field=tenancy,Value=Shared" \
      "Type=TERM_MATCH,Field=capacitystatus,Value=Used" \
      "Type=TERM_MATCH,Field=preInstalledSw,Value=NA")

  NAT_JSON=$(pricing_products AmazonEC2 \
    --filters \
      "Type=TERM_MATCH,Field=productFamily,Value=NAT Gateway" \
      "Type=TERM_MATCH,Field=location,Value=${LOCATION}")

  EBS_JSON=$(pricing_products AmazonEC2 \
    --filters \
      "Type=TERM_MATCH,Field=productFamily,Value=Storage" \
      "Type=TERM_MATCH,Field=location,Value=${LOCATION}" \
      "Type=TERM_MATCH,Field=volumeApiName,Value=gp3")

  EFS_JSON=$(pricing_products AmazonEFS \
    --filters \
      "Type=TERM_MATCH,Field=productFamily,Value=Storage" \
      "Type=TERM_MATCH,Field=location,Value=${LOCATION}" \
      "Type=TERM_MATCH,Field=storageClass,Value=General Purpose")

  S3_JSON=$(pricing_products AmazonS3 \
    --filters \
      "Type=TERM_MATCH,Field=productFamily,Value=Storage" \
      "Type=TERM_MATCH,Field=location,Value=${LOCATION}" \
      "Type=TERM_MATCH,Field=storageClass,Value=Standard")

  R53_JSON=$(pricing_products AmazonRoute53 \
    --filters \
      "Type=TERM_MATCH,Field=productFamily,Value=DNS Zone")

  EC2_RATE=$(first_on_demand_usd "$EC2_JSON" "Hrs")
  NAT_HOURLY=$(first_on_demand_usd_by_description "$NAT_JSON" "hour")
  NAT_DATA=$(first_on_demand_usd_by_description "$NAT_JSON" "GB")
  GP3_RATE=$(first_on_demand_usd "$EBS_JSON" "GB-Mo")
  EFS_RATE=$(first_on_demand_usd "$EFS_JSON" "GB-Mo")
  S3_RATE=$(first_on_demand_usd "$S3_JSON" "GB-Mo")
  R53_RATE=$(first_on_demand_usd "$R53_JSON" "HostedZone")

  if [ -n "$EC2_RATE" ] && [ -n "$NAT_HOURLY" ]; then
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
GP3_RATE=${GP3_RATE:-$FALLBACK_GP3}
EFS_RATE=${EFS_RATE:-$FALLBACK_EFS}
S3_RATE=${S3_RATE:-$FALLBACK_S3}
R53_RATE=${R53_RATE:-$FALLBACK_R53}

jq -n \
  --arg ec2 "$EC2_RATE" \
  --arg nat_h "$NAT_HOURLY" \
  --arg nat_d "$NAT_DATA" \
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
    gp3_per_gb_month_usd: $gp3,
    efs_per_gb_month_usd: $efs,
    s3_per_gb_month_usd: $s3,
    route53_zone_month_usd: $r53,
    pricing_source: $src,
    dynamic: $dyn,
    pricing_location: $loc,
    region: $reg
  }'
