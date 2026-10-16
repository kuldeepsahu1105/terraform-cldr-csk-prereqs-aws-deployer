data "aws_route53_zone" "parent_same_account" {
  count = var.create_public_hosted_zone && var.create_parent_ns_delegation && var.parent_hosted_zone_role_arn == "" ? 1 : 0

  name         = var.parent_hosted_zone
  private_zone = false
}

data "aws_route53_zone" "parent_cross_account" {
  provider = aws.parent

  count = var.create_public_hosted_zone && var.create_parent_ns_delegation && var.parent_hosted_zone_role_arn != "" ? 1 : 0

  name         = var.parent_hosted_zone
  private_zone = false
}

locals {
  parent_hosted_zone_id = var.create_public_hosted_zone && var.create_parent_ns_delegation ? (
    var.parent_hosted_zone_role_arn != "" ? data.aws_route53_zone.parent_cross_account[0].zone_id : data.aws_route53_zone.parent_same_account[0].zone_id
  ) : null
}

resource "aws_route53_zone" "public" {
  count = var.create_public_hosted_zone ? 1 : 0

  name          = "${var.prefix}.${var.parent_hosted_zone}"
  force_destroy = var.prereqs_force_destroy

  tags = merge(local.common_tags, {
    Name = "${var.prefix}.${var.parent_hosted_zone}"
  })
}

resource "aws_route53_record" "public_ns_same_account" {
  count = var.create_public_hosted_zone && var.create_parent_ns_delegation && var.parent_hosted_zone_role_arn == "" ? 1 : 0

  zone_id = local.parent_hosted_zone_id
  name    = aws_route53_zone.public[0].name
  type    = "NS"
  ttl     = 300
  records = aws_route53_zone.public[0].name_servers
}

resource "aws_route53_record" "public_ns_cross_account" {
  provider = aws.parent

  count = var.create_public_hosted_zone && var.create_parent_ns_delegation && var.parent_hosted_zone_role_arn != "" ? 1 : 0

  zone_id = local.parent_hosted_zone_id
  name    = aws_route53_zone.public[0].name
  type    = "NS"
  ttl     = 300
  records = aws_route53_zone.public[0].name_servers
}

resource "aws_route53_zone" "private" {
  count = var.create_private_hosted_zone ? 1 : 0

  name          = "${var.prefix}.${var.parent_hosted_zone}"
  force_destroy = var.prereqs_force_destroy

  vpc {
    vpc_id = local.vpc_id
  }

  tags = merge(local.common_tags, {
    Name = "${var.prefix}.${var.parent_hosted_zone}"
  })
}
