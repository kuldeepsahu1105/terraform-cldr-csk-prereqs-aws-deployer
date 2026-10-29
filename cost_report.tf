# ------- Infrastructure cost estimate report (optional) -------
# On-demand list prices for var.aws_region via AWS Price List API when enabled.
# Not a substitute for AWS Cost Explorer or your actual invoice.

data "external" "cost_pricing" {
  count = var.write_cost_report && var.cost_use_dynamic_pricing ? 1 : 0

  program = ["bash", abspath("${path.module}/files/lookup-region-pricing.sh")]

  query = {
    region        = var.aws_region
    instance_type = var.bastion_instance_type
  }
}

locals {
  cost_hours_per_day   = 24
  cost_hours_per_week  = 24 * 7
  cost_hours_per_month = 730

  # Static us-east-1 fallbacks when dynamic pricing is disabled or API lookup fails.
  cost_ec2_hourly_usd_static = {
    "t3.micro"   = 0.0104
    "t3.small"   = 0.0208
    "t3.medium"  = 0.0416
    "t3.large"   = 0.0832
    "t3.xlarge"  = 0.1664
    "t3.2xlarge" = 0.3328
    "m5.large"   = 0.096
    "m5.xlarge"  = 0.192
    "m5.2xlarge" = 0.384
  }

  cost_pricing_static = {
    nat_gateway_hourly_usd     = 0.045
    nat_data_per_gb_usd        = 0.045
    public_ipv4_hourly_usd     = 0.005
    gp3_per_gb_month_usd       = 0.08
    efs_standard_per_gb_month  = 0.30
    s3_standard_per_gb_month   = 0.023
    route53_zone_per_month_usd = 0.50
    pricing_source             = "static-us-east-1-unverified"
    pricing_location           = "us-east-1"
    dynamic                    = false
  }

  cost_pricing_dynamic = var.write_cost_report && var.cost_use_dynamic_pricing ? {
    nat_gateway_hourly_usd     = tonumber(data.external.cost_pricing[0].result.nat_hourly_usd)
    nat_data_per_gb_usd        = tonumber(data.external.cost_pricing[0].result.nat_data_per_gb_usd)
    public_ipv4_hourly_usd     = tonumber(data.external.cost_pricing[0].result.public_ipv4_hourly_usd)
    gp3_per_gb_month_usd       = tonumber(data.external.cost_pricing[0].result.gp3_per_gb_month_usd)
    efs_standard_per_gb_month  = tonumber(data.external.cost_pricing[0].result.efs_per_gb_month_usd)
    s3_standard_per_gb_month   = tonumber(data.external.cost_pricing[0].result.s3_per_gb_month_usd)
    route53_zone_per_month_usd = tonumber(data.external.cost_pricing[0].result.route53_zone_month_usd)
    ec2_hourly_usd             = tonumber(data.external.cost_pricing[0].result.ec2_hourly_usd)
    pricing_source             = data.external.cost_pricing[0].result.pricing_source
    pricing_location           = data.external.cost_pricing[0].result.pricing_location
    dynamic                    = tobool(data.external.cost_pricing[0].result.dynamic)
  } : null

  cost_pricing = local.cost_pricing_dynamic != null ? {
    nat_gateway_hourly_usd     = local.cost_pricing_dynamic.nat_gateway_hourly_usd
    nat_data_per_gb_usd        = local.cost_pricing_dynamic.nat_data_per_gb_usd
    public_ipv4_hourly_usd     = local.cost_pricing_dynamic.public_ipv4_hourly_usd
    gp3_per_gb_month_usd       = local.cost_pricing_dynamic.gp3_per_gb_month_usd
    efs_standard_per_gb_month  = local.cost_pricing_dynamic.efs_standard_per_gb_month
    s3_standard_per_gb_month   = local.cost_pricing_dynamic.s3_standard_per_gb_month
    route53_zone_per_month_usd = local.cost_pricing_dynamic.route53_zone_per_month_usd
    pricing_source             = local.cost_pricing_dynamic.pricing_source
    pricing_location           = local.cost_pricing_dynamic.pricing_location
    dynamic                    = local.cost_pricing_dynamic.dynamic
  } : local.cost_pricing_static

  cost_nat_count = var.create_public_subnet ? length(local.public_subnets) : 0
  cost_public_ipv4_count = local.cost_nat_count + (
    var.create_bastion ? 1 : 0
  )

  cost_bastion_compute_hourly = var.create_bastion ? (
    local.cost_pricing_dynamic != null ? local.cost_pricing_dynamic.ec2_hourly_usd : lookup(
      local.cost_ec2_hourly_usd_static,
      var.bastion_instance_type,
      var.cost_bastion_hourly_usd,
    )
  ) : 0

  cost_bastion_root_gb = 20

  cost_line_items = concat(
    var.create_vpc ? [{
      component = "VPC"
      detail    = "VPC, subnets, route tables, security groups (no direct charge)"
      basis     = "fixed"
      hourly    = 0
      monthly   = 0
    }] : [],
    local.cost_nat_count > 0 ? [{
      component = "NAT Gateway"
      detail    = format("%d gateway(s) @ $%.4f/hr each (on-demand)", local.cost_nat_count, local.cost_pricing.nat_gateway_hourly_usd)
      basis     = "hourly"
      hourly    = local.cost_nat_count * local.cost_pricing.nat_gateway_hourly_usd
      monthly   = 0
    }] : [],
    local.cost_nat_count > 0 && var.cost_assumed_nat_data_gb_month > 0 ? [{
      component = "NAT data processing"
      detail    = format("%d GB/mo assumed @ $%.4f/GB per NAT", var.cost_assumed_nat_data_gb_month, local.cost_pricing.nat_data_per_gb_usd)
      basis     = "monthly"
      hourly    = 0
      monthly   = local.cost_nat_count * var.cost_assumed_nat_data_gb_month * local.cost_pricing.nat_data_per_gb_usd
    }] : [],
    local.cost_public_ipv4_count > 0 ? [{
      component = "Public IPv4 addresses"
      detail = format(
        "%d in-use address(es) @ $%.4f/hr each (%d NAT EIP(s), %s)",
        local.cost_public_ipv4_count,
        local.cost_pricing.public_ipv4_hourly_usd,
        local.cost_nat_count,
        var.create_bastion ? (var.bastion_use_eip ? "1 bastion EIP" : "1 bastion auto-assigned IP") : "0 bastion IPs",
      )
      basis   = "hourly"
      hourly  = local.cost_public_ipv4_count * local.cost_pricing.public_ipv4_hourly_usd
      monthly = 0
    }] : [],
    var.create_bastion ? [{
      component = "Bastion EC2"
      detail    = "1 x ${var.bastion_instance_type} on-demand Linux"
      basis     = "hourly"
      hourly    = local.cost_bastion_compute_hourly
      monthly   = 0
    }] : [],
    var.create_bastion ? [{
      component = "Bastion EBS root volume"
      detail    = "${local.cost_bastion_root_gb} GB gp3"
      basis     = "monthly"
      hourly    = 0
      monthly   = local.cost_bastion_root_gb * local.cost_pricing.gp3_per_gb_month_usd
    }] : [],
    var.create_efs ? [{
      component = "EFS storage"
      detail    = "${var.cost_assumed_efs_storage_gb} GB/mo assumed (Standard, ${length(local.private_subnets)} mount target(s))"
      basis     = "monthly"
      hourly    = 0
      monthly   = var.cost_assumed_efs_storage_gb * local.cost_pricing.efs_standard_per_gb_month
    }] : [],
    var.create_s3_bucket && local.s3_bucket_full_name != "" ? [{
      component = "S3 storage"
      detail    = "Bucket ${local.s3_bucket_full_name}; ${var.cost_assumed_s3_storage_gb} GB/mo assumed (Standard)"
      basis     = "monthly"
      hourly    = 0
      monthly   = var.cost_assumed_s3_storage_gb * local.cost_pricing.s3_standard_per_gb_month
    }] : [],
    var.create_public_hosted_zone ? [{
      component = "Route 53 public hosted zone"
      detail    = "${var.prefix}.${var.parent_hosted_zone} (first 25 hosted zones tier; DNS queries excluded)"
      basis     = "monthly"
      hourly    = 0
      monthly   = local.cost_pricing.route53_zone_per_month_usd
    }] : [],
    var.create_private_hosted_zone ? [{
      component = "Route 53 private hosted zone"
      detail    = "${var.prefix}.${var.parent_hosted_zone} (VPC-associated; private DNS queries included)"
      basis     = "monthly"
      hourly    = 0
      monthly   = local.cost_pricing.route53_zone_per_month_usd
    }] : [],
    var.create_acm_certificate && var.create_public_hosted_zone ? [{
      component = "ACM certificate"
      detail    = "*.${var.prefix}.${var.parent_hosted_zone} (public certs are free)"
      basis     = "fixed"
      hourly    = 0
      monthly   = 0
    }] : [],
    var.create_iam_user ? [{
      component = "IAM user and policies"
      detail    = "IAM resources (no direct charge)"
      basis     = "fixed"
      hourly    = 0
      monthly   = 0
    }] : [],
  )

  cost_normalized_items = [
    for item in local.cost_line_items : {
      component = item.component
      detail    = item.detail
      basis     = item.basis
      hourly = item.basis == "hourly" ? item.hourly : (
        item.basis == "monthly" ? item.monthly / local.cost_hours_per_month : item.hourly
      )
      daily = item.basis == "hourly" ? item.hourly * local.cost_hours_per_day : (
        item.basis == "monthly" ? item.monthly / local.cost_hours_per_month * local.cost_hours_per_day : 0
      )
      weekly = item.basis == "hourly" ? item.hourly * local.cost_hours_per_week : (
        item.basis == "monthly" ? item.monthly / local.cost_hours_per_month * local.cost_hours_per_week : 0
      )
      monthly = item.basis == "monthly" ? item.monthly : (
        item.basis == "hourly" ? item.hourly * local.cost_hours_per_month : item.monthly
      )
    }
  ]

  cost_total_hourly  = sum([for i in local.cost_normalized_items : i.hourly])
  cost_total_daily   = sum([for i in local.cost_normalized_items : i.daily])
  cost_total_weekly  = sum([for i in local.cost_normalized_items : i.weekly])
  cost_total_monthly = sum([for i in local.cost_normalized_items : i.monthly])

  cost_report_lines = concat(
    [
      "CSK/CCF Prerequisites Infrastructure — LEGACY INCOMPLETE Cost Estimate",
      "===================================================",
      "",
      "Generated by : terraform-cldr-csk-prereqs-deployer",
      "Prefix       : ${var.prefix}",
      "Region       : ${var.aws_region}",
      "Price source : ${local.cost_pricing.pricing_source}",
      "Price region : ${local.cost_pricing.pricing_location}",
      "Dynamic API  : ${local.cost_pricing.dynamic}",
      "",
      "DISCLAIMER",
      "----------",
      "DEPRECATED: incomplete assumed subtotal, NOT an accurate total or billed cost.",
      "Static constants have no verified SKU/as-of and may not match this region.",
      "Use make cost-report with saved inventory/pricing/billing exports for v1 TXT/JSON/CSV.",
      "This is an estimate only. Actual AWS charges depend on usage, data transfer,",
      "API calls, public Route 53 DNS queries, tax, and regional pricing.",
      "Use AWS Cost Explorer for billed amounts.",
      "",
      "Assumptions",
      "-----------",
      "NAT data processing : ${var.cost_assumed_nat_data_gb_month} GB/month per NAT gateway",
      "EFS storage         : ${var.cost_assumed_efs_storage_gb} GB/month (Standard)",
      "S3 storage          : ${var.cost_assumed_s3_storage_gb} GB/month (Standard)",
      "Month length        : ${local.cost_hours_per_month} hours (AWS cost convention)",
      "",
      "Detailed breakdown",
      "------------------",
      format("%-28s  %10s  %10s  %10s  %10s", "Component", "$/hour", "$/day", "$/week", "$/month"),
      format("%-28s  %10s  %10s  %10s  %10s", "---------", "------", "-----", "------", "-------"),
    ],
    [
      for i in local.cost_normalized_items :
      format(
        "%-28s  %10s  %10s  %10s  %10s",
        i.component,
        i.hourly > 0 || i.monthly > 0 ? format("$%.4f", i.hourly) : "$0.0000",
        i.hourly > 0 || i.monthly > 0 ? format("$%.2f", i.daily) : "$0.00",
        i.hourly > 0 || i.monthly > 0 ? format("$%.2f", i.weekly) : "$0.00",
        i.hourly > 0 || i.monthly > 0 ? format("$%.2f", i.monthly) : "$0.00",
      )
    ],
    [
      for i in local.cost_normalized_items : "  ${i.detail}"
    ],
    [
      "",
      "Incomplete assumed subtotal (excludes unmodeled usage and resources)",
      "---------------------------------------------",
      format("%-28s  %10s  %10s  %10s  %10s", "ASSUMED SUBTOTAL", format("$%.4f", local.cost_total_hourly), format("$%.2f", local.cost_total_daily), format("$%.2f", local.cost_total_weekly), format("$%.2f", local.cost_total_monthly)),
      "",
      "Not included: CSK/CCF worker nodes, ELBs, public Route 53 DNS queries,",
      "S3 requests, EFS optional throughput/data access, EC2 CPU credits, internet data transfer,",
      "CloudWatch, SSM sessions beyond free tier, or resources created by downstream installers.",
    ],
  )

  cost_report_text = join("\n", local.cost_report_lines)
}

resource "local_file" "cost_report" {
  count = var.write_cost_report ? 1 : 0

  filename        = "${path.module}/${var.prefix}-cost-report.txt"
  file_permission = "0600"
  content         = local.cost_report_text
}
