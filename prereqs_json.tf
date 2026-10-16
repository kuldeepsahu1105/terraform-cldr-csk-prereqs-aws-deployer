locals {
  csk_prereqs = {
    prefix     = var.prefix
    aws_region = var.aws_region
    vpc = {
      id   = local.vpc_id
      cidr = local.vpc_cidr
    }
    private_subnets = [
      for s in values(aws_subnet.csk_private) : {
        id   = s.id
        name = s.tags["Name"]
        az   = s.availability_zone
      }
    ]
    public_subnets = [
      for s in values(aws_subnet.csk_public) : {
        id   = s.id
        name = s.tags["Name"]
        az   = s.availability_zone
      }
    ]
    intra_cluster_security_group_id = aws_security_group.csk.id
    efs_id                          = var.create_efs ? aws_efs_file_system.ccf_awc[0].id : null
    s3_bucket = var.create_s3_bucket && local.s3_bucket_full_name != "" ? {
      name = aws_s3_bucket.csk[0].bucket
      arn  = aws_s3_bucket.csk[0].arn
    } : null
    iam_user_name = var.create_iam_user ? aws_iam_user.restricted[0].name : null
    route53 = {
      public_zone = var.create_public_hosted_zone ? {
        id   = aws_route53_zone.public[0].zone_id
        name = aws_route53_zone.public[0].name
      } : null
      private_zone = var.create_private_hosted_zone ? {
        id   = aws_route53_zone.private[0].zone_id
        name = aws_route53_zone.private[0].name
      } : null
    }
    acm_certificate_arn = var.create_acm_certificate && var.create_public_hosted_zone ? aws_acm_certificate.csk[0].arn : null
    bastion = var.create_bastion ? {
      instance_id         = aws_instance.bastion[0].id
      ip                  = aws_instance.bastion[0].public_ip != "" ? aws_instance.bastion[0].public_ip : aws_instance.bastion[0].private_ip
      ssm_enabled         = var.bastion_enable_ssm
      ssm_only            = var.bastion_ssm_only
      ssh_login_command   = local.bastion_use_ssh ? "ssh -i ${local.bastion_create_keypair ? local_sensitive_file.bastion_pem_file[0].filename : var.bastion_ssh_private_key_file} ubuntu@${aws_instance.bastion[0].public_ip}" : null
      ice_connect_command = local.bastion_use_ssh ? "aws ec2-instance-connect ssh --instance-id ${aws_instance.bastion[0].id} --region ${var.aws_region} --os-user ubuntu --connection-type standard" : null
      ssm_connect_command = var.bastion_enable_ssm ? "aws ssm start-session --target ${aws_instance.bastion[0].id} --region ${var.aws_region}" : null
    } : null
  }
}

resource "local_file" "csk_prereqs_json" {
  count = var.write_csk_prereqs_json ? 1 : 0

  filename        = "${path.module}/${var.prefix}-csk-prereqs.json"
  file_permission = "0600"
  content         = jsonencode(local.csk_prereqs)
}
