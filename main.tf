locals {
  common_tags         = merge({ Owner = var.owner }, var.tags)
  public_subnets      = values(module.network.public_subnets)
  private_subnets     = values(module.network.private_subnets)
  s3_bucket_full_name = var.s3_bucket_name != "" ? lower("${var.prefix}-${var.s3_bucket_name}") : ""
  bastion_route53_hosted_zone_arns = compact([
    var.create_public_hosted_zone ? module.dns.public_zone_arn : var.existing_public_hosted_zone_id != "" ? "arn:aws:route53:::hostedzone/${var.existing_public_hosted_zone_id}" : "",
    var.create_private_hosted_zone ? module.dns.private_zone_arn : var.existing_private_hosted_zone_id != "" ? "arn:aws:route53:::hostedzone/${var.existing_private_hosted_zone_id}" : "",
  ])
}

module "network" {
  source = "./modules/network"

  prefix                                 = var.prefix
  owner                                  = var.owner
  tags                                   = var.tags
  vpc_name                               = var.vpc_name
  create_vpc                             = var.create_vpc
  existing_vpc_id                        = var.existing_vpc_id
  vpc_cidr                               = var.vpc_cidr
  private_subnet_name                    = var.private_subnet_name
  private_subnets                        = var.private_subnets
  enable_private_subnet_internal_elb_tag = var.enable_private_subnet_internal_elb_tag
  private_route_table_name               = var.private_route_table_name
  create_public_subnet                   = var.create_public_subnet
  enable_public_subnet_elb_tag           = var.enable_public_subnet_elb_tag
  public_subnet_name                     = var.public_subnet_name
  public_subnets                         = var.public_subnets
  public_route_table_name                = var.public_route_table_name
  nat_gateway_name                       = var.nat_gateway_name
  security_group_intra_name              = var.security_group_intra_name
}

module "storage" {
  source = "./modules/storage"

  prefix                      = var.prefix
  common_tags                 = local.common_tags
  create_s3_bucket            = var.create_s3_bucket
  s3_bucket_name              = var.s3_bucket_name
  s3_bucket_advanced_features = var.s3_bucket_advanced_features
  prereqs_force_destroy       = var.prereqs_force_destroy
}

module "dns" {
  source = "./modules/dns"

  providers = {
    aws        = aws
    aws.parent = aws.parent
  }

  prefix                      = var.prefix
  common_tags                 = local.common_tags
  vpc_id                      = module.network.vpc_id
  parent_hosted_zone          = var.parent_hosted_zone
  create_public_hosted_zone   = var.create_public_hosted_zone
  create_parent_ns_delegation = var.create_parent_ns_delegation
  parent_hosted_zone_role_arn = var.parent_hosted_zone_role_arn
  create_private_hosted_zone  = var.create_private_hosted_zone
  create_acm_certificate      = var.create_acm_certificate
  prereqs_force_destroy       = var.prereqs_force_destroy
}

module "efs" {
  source = "./modules/efs"

  prefix          = var.prefix
  common_tags     = local.common_tags
  create_efs      = var.create_efs
  vpc_id          = module.network.vpc_id
  vpc_cidr        = module.network.vpc_cidr
  private_subnets = module.network.private_subnets
}

module "bastion" {
  source = "./modules/bastion"

  prefix                          = var.prefix
  aws_region                      = var.aws_region
  common_tags                     = local.common_tags
  route53_hosted_zone_arns        = local.bastion_route53_hosted_zone_arns
  vpc_id                          = module.network.vpc_id
  public_subnet_id                = try(module.network.public_subnets["0"].id, "")
  intra_cluster_security_group_id = module.network.intra_cluster_security_group_id
  root_path                       = path.root
  create_bastion                  = var.create_bastion
  bastion_instance_type           = var.bastion_instance_type
  bastion_use_eip                 = var.bastion_use_eip
  bastion_image_name              = var.bastion_image_name
  bastion_image_owner             = var.bastion_image_owner
  bastion_apt_archive_mirrors     = var.bastion_apt_archive_mirrors
  bastion_apt_security_mirrors    = var.bastion_apt_security_mirrors
  bastion_ssh_private_key_file    = var.bastion_ssh_private_key_file
  bastion_ssh_allowed_cidrs       = var.bastion_ssh_allowed_cidrs
  bastion_enable_http             = var.bastion_enable_http
  bastion_http01_enabled          = var.bastion_http01_enabled
  bastion_include_current_ip      = var.bastion_include_current_ip
  bastion_operator_public_ip      = var.bastion_operator_public_ip
  bastion_enable_ssm              = var.bastion_enable_ssm
  bastion_ssm_only                = var.bastion_ssm_only
  bastion_require_imdsv2          = var.bastion_require_imdsv2
  bastion_imds_hop_limit          = var.bastion_imds_hop_limit
  install_ccf_dns_scripts         = var.bastion_install_ccf_dns_scripts
  ccf_dns_install_user            = var.bastion_ccf_dns_install_user
}

module "identity" {
  source = "./modules/identity"

  prefix                       = var.prefix
  aws_region                   = var.aws_region
  common_tags                  = local.common_tags
  root_path                    = path.root
  vpc_id                       = module.network.vpc_id
  s3_bucket_arn                = module.storage.arn
  efs_file_system_arn          = module.efs.arn
  route53_public_zone_arn      = var.create_public_hosted_zone ? module.dns.public_zone_arn : "arn:aws:route53:::hostedzone/${var.existing_public_hosted_zone_id}"
  route53_private_zone_arn     = var.create_private_hosted_zone ? module.dns.private_zone_arn : "arn:aws:route53:::hostedzone/${var.existing_private_hosted_zone_id}"
  create_iam_user              = var.create_iam_user
  create_iam_policies          = var.create_iam_policies
  iam_additional_name_patterns = var.iam_additional_name_patterns
  iam_approved_role_arns       = var.iam_approved_role_arns
}
