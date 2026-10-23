# Copyright 2025 Cloudera, Inc.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

data "aws_availability_zones" "csk" {
  state = "available"
}

data "aws_partition" "current" {}

data "aws_vpc" "existing" {
  count = var.create_vpc ? 0 : 1

  id = var.existing_vpc_id
}

locals {
  vpc_id   = var.create_vpc ? aws_vpc.csk[0].id : data.aws_vpc.existing[0].id
  vpc_cidr = var.create_vpc ? aws_vpc.csk[0].cidr_block : data.aws_vpc.existing[0].cidr_block

  vpc_name        = var.vpc_name != "" ? var.vpc_name : "${var.prefix}-csk-vpc"
  nat_name        = var.nat_gateway_name != "" ? var.nat_gateway_name : "${var.prefix}-csk-nat"
  rt_public_name  = var.public_route_table_name != "" ? var.public_route_table_name : "${var.prefix}-csk-public"
  rt_private_name = var.private_route_table_name != "" ? var.private_route_table_name : "${var.prefix}-csk-private"
  sg_intra_name   = var.security_group_intra_name != "" ? var.security_group_intra_name : "${var.prefix}-csk-intra"

  public_subnet_name = var.public_subnet_name != "" ? var.public_subnet_name : "${var.prefix}-csk-public"
  public_subnets = length(var.public_subnets) > 0 ? var.public_subnets : tolist([{
    name = "${local.public_subnet_name}-01"
    cidr = cidrsubnet(local.vpc_cidr, 8, 0)
    az   = data.aws_availability_zones.csk.names[0]
    tags = {}
  }])

  private_subnet_name = var.private_subnet_name != "" ? var.private_subnet_name : "${var.prefix}-csk-private"
  private_subnets = length(var.private_subnets) > 0 ? var.private_subnets : tolist([{
    name = "${local.private_subnet_name}-01"
    cidr = cidrsubnet(local.vpc_cidr, 8, 1)
    az   = data.aws_availability_zones.csk.names[0]
    tags = {}
  }])

  s3_bucket_full_name = var.s3_bucket_name != "" ? lower("${var.prefix}-${var.s3_bucket_name}") : ""
  iam_user_name       = "${var.prefix}-csk-ccf-awc-restricted"
  efs_name            = "${var.prefix}-ccf-awc-efs"
  common_tags         = merge({ Owner = var.owner }, var.tags)
}

# ------- VPC -------

resource "aws_vpc" "csk" {
  count = var.create_vpc ? 1 : 0

  cidr_block           = var.vpc_cidr
  enable_dns_hostnames = true
  enable_dns_support   = true

  tags = merge(local.common_tags, { Name = local.vpc_name })
}

# ------- AWS Public Network infrastructure -------
# Only created when create_public_subnet = true (i.e. no VPN/DirectConnect).
# Provides: Internet Gateway, public subnets, and NAT Gateways for private
# subnet outbound internet access. Bastion nodes can also be placed here.

resource "aws_internet_gateway" "csk" {
  count = var.create_public_subnet ? 1 : 0

  vpc_id = local.vpc_id

  tags = merge(local.common_tags, { Name = "${var.prefix}-csk-igw" })
}

# Public Subnets
resource "aws_subnet" "csk_public" {
  for_each = var.create_public_subnet ? { for idx, subnet in local.public_subnets : idx => subnet } : {}

  vpc_id                  = local.vpc_id
  cidr_block              = each.value.cidr
  map_public_ip_on_launch = true
  availability_zone       = each.value.az

  tags = merge(
    local.common_tags,
    each.value.tags,
    {
      Name = each.value.name
    },
    var.enable_public_subnet_elb_tag ? {
      "kubernetes.io/role/elb" = "1"
    } : {}
  )

  # Cluster-manager / post-install may add role/elb when enable_public_subnet_elb_tag=false.
  lifecycle {
    ignore_changes = [tags["kubernetes.io/role/elb"]]
  }
}

resource "aws_route_table" "csk_public" {
  for_each = var.create_public_subnet ? { for idx, subnet in local.public_subnets : idx => subnet } : {}

  vpc_id = local.vpc_id

  tags = merge(local.common_tags, { Name = format("%s-%02d", local.rt_public_name, index(local.public_subnets, each.value) + 1) })

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.csk[0].id
  }
}

# Public Route Table Associations
resource "aws_route_table_association" "csk_public" {
  for_each = { for idx, subnet in aws_subnet.csk_public : idx => subnet }

  subnet_id      = each.value.id
  route_table_id = aws_route_table.csk_public[each.key].id
}

# ------- AWS Private Networking infrastructure -------

# Network Gateways (NAT)
# One NAT Gateway per public subnet, used by private subnets for outbound
# internet access (e.g. pulling container images from public registries).
resource "aws_eip" "csk" {
  for_each = var.create_public_subnet ? { for idx, subnet in local.public_subnets : idx => subnet } : {}

  domain = "vpc"

  tags = merge(local.common_tags, { Name = format("%s-%02d", local.nat_name, index(local.public_subnets, each.value) + 1) })
}

resource "aws_nat_gateway" "csk" {
  for_each = var.create_public_subnet ? { for idx, subnet in aws_subnet.csk_public : idx => subnet } : {}

  subnet_id         = each.value.id
  allocation_id     = aws_eip.csk[each.key].id
  connectivity_type = "public"

  tags = merge(local.common_tags, { Name = format("%s-%02d", local.nat_name, tonumber(each.key) + 1) })

  depends_on = [aws_internet_gateway.csk]
}

# Private Subnets
# Tagged by default for AWS Load Balancer Controller internal load balancer placement.
resource "aws_subnet" "csk_private" {
  for_each = { for idx, subnet in local.private_subnets : idx => subnet }

  vpc_id                  = local.vpc_id
  cidr_block              = each.value.cidr
  map_public_ip_on_launch = false
  availability_zone       = each.value.az

  tags = merge(
    local.common_tags,
    each.value.tags,
    {
      Name = each.value.name
    },
    var.enable_private_subnet_internal_elb_tag ? {
      "kubernetes.io/role/internal-elb" = "1"
    } : {}
  )

  # CSK setup adds kubernetes.io/cluster/<prefix>; provider ignore_tags + no TF merge avoids drift.
  # CSK install may briefly set role/elb on the private subnet; legacy post-install removes it outside TF.
  lifecycle {
    ignore_changes = [tags["kubernetes.io/role/elb"]]
  }
}

# Private Route Tables
# When NAT Gateways exist (create_public_subnet = true), a default route
# via NAT is added. When private-only (VPN/DirectConnect), no default
# route is added; routing is handled externally via the VPN/DC gateway.
resource "aws_route_table" "csk_private" {
  for_each = { for idx, subnet in local.private_subnets : idx => subnet }

  vpc_id = local.vpc_id

  tags = merge(local.common_tags, { Name = format("%s-%02d", local.rt_private_name, index(local.private_subnets, each.value) + 1) })

  dynamic "route" {
    for_each = length(aws_nat_gateway.csk) > 0 ? [1] : []
    content {
      cidr_block     = "0.0.0.0/0"
      nat_gateway_id = aws_nat_gateway.csk[tostring(index(local.private_subnets, each.value) % length(aws_nat_gateway.csk))].id
    }
  }
}

# Private Route Table Associations
resource "aws_route_table_association" "csk_private" {
  for_each = { for idx, subnet in aws_subnet.csk_private : idx => subnet }

  subnet_id      = each.value.id
  route_table_id = aws_route_table.csk_private[each.key].id
}

# ------- Security Groups -------

# Intra-cluster traffic
resource "aws_security_group" "csk" {
  vpc_id      = local.vpc_id
  name        = local.sg_intra_name
  description = "Intra-cluster traffic [${var.prefix}]"

  tags = merge(local.common_tags, { Name = local.sg_intra_name })
}

resource "aws_vpc_security_group_ingress_rule" "csk" {
  security_group_id            = aws_security_group.csk.id
  description                  = "Self-reference ingress rule"
  ip_protocol                  = "-1"
  referenced_security_group_id = aws_security_group.csk.id

  tags = merge(local.common_tags, { Name = "${var.prefix}-csk-intra" })
}

resource "aws_vpc_security_group_egress_rule" "csk" {
  security_group_id = aws_security_group.csk.id
  description       = "Allow all outbound traffic"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"

  tags = merge(local.common_tags, { Name = "${var.prefix}-csk-egress" })
}

# ------- S3 Bucket (optional) -------

resource "aws_s3_bucket" "csk" {
  count = var.create_s3_bucket && local.s3_bucket_full_name != "" ? 1 : 0

  bucket        = local.s3_bucket_full_name
  force_destroy = var.prereqs_force_destroy

  tags = merge(local.common_tags, {
    Name = local.s3_bucket_full_name
  })
}
