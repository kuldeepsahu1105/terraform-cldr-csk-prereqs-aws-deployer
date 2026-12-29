locals {
  csk_prereqs = {
    prefix     = var.prefix
    aws_region = var.aws_region
    vpc = {
      id   = module.network.vpc_id
      cidr = module.network.vpc_cidr
    }
    private_subnets = [
      for s in values(module.network.private_subnets) : {
        id   = s.id
        name = s.name
        az   = s.availability_zone
      }
    ]
    public_subnets = [
      for s in values(module.network.public_subnets) : {
        id   = s.id
        name = s.name
        az   = s.availability_zone
      }
    ]
    intra_cluster_security_group_id = module.network.intra_cluster_security_group_id
    efs_id                          = var.create_efs ? module.efs.id : null
    s3_bucket = var.create_s3_bucket && local.s3_bucket_full_name != "" ? {
      name = module.storage.name
      arn  = module.storage.arn
    } : null
    iam_user_name = var.create_iam_user ? module.identity.user_name : null
    # Installers using the restricted user must set this boundary on every role they create.
    iam_workload_boundary_arn = var.create_iam_user && var.create_iam_policies ? module.identity.workload_boundary_arn : null
    route53 = {
      public_zone  = module.dns.public_zone
      private_zone = module.dns.private_zone
    }
    acm_certificate_arn = var.create_acm_certificate && var.create_public_hosted_zone ? module.dns.acm_certificate_arn : null
    bastion = var.create_bastion ? {
      instance_id         = module.bastion.instance_id
      ip                  = module.bastion.ip
      ssm_enabled         = var.bastion_enable_ssm
      ssm_only            = var.bastion_ssm_only
      ssh_login_command   = !var.bastion_ssm_only ? module.bastion.ssh_login_command : null
      ice_connect_command = !var.bastion_ssm_only ? module.bastion.ice_connect_command : null
      ssm_connect_command = var.bastion_enable_ssm ? module.bastion.ssm_connect_command : null
    } : null
  }
}

resource "local_file" "csk_prereqs_json" {
  count = var.write_csk_prereqs_json ? 1 : 0

  filename        = "${path.module}/${var.prefix}-csk-prereqs.json"
  file_permission = "0600"
  content         = jsonencode(local.csk_prereqs)
}
