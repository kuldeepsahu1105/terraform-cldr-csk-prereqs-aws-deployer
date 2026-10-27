# Preserve existing root-module state addresses while resources move into
# focused child modules. These blocks are intentionally retained for upgrades.

moved {
  from = aws_vpc.csk
  to   = module.network.aws_vpc.csk
}
moved {
  from = aws_internet_gateway.csk
  to   = module.network.aws_internet_gateway.csk
}
moved {
  from = aws_subnet.csk_public
  to   = module.network.aws_subnet.csk_public
}
moved {
  from = aws_route_table.csk_public
  to   = module.network.aws_route_table.csk_public
}
moved {
  from = aws_route_table_association.csk_public
  to   = module.network.aws_route_table_association.csk_public
}
moved {
  from = aws_eip.csk
  to   = module.network.aws_eip.csk
}
moved {
  from = aws_nat_gateway.csk
  to   = module.network.aws_nat_gateway.csk
}
moved {
  from = aws_subnet.csk_private
  to   = module.network.aws_subnet.csk_private
}
moved {
  from = aws_route_table.csk_private
  to   = module.network.aws_route_table.csk_private
}
moved {
  from = aws_route_table_association.csk_private
  to   = module.network.aws_route_table_association.csk_private
}
moved {
  from = aws_security_group.csk
  to   = module.network.aws_security_group.csk
}
moved {
  from = aws_vpc_security_group_ingress_rule.csk
  to   = module.network.aws_vpc_security_group_ingress_rule.csk
}
moved {
  from = aws_vpc_security_group_egress_rule.csk
  to   = module.network.aws_vpc_security_group_egress_rule.csk
}

moved {
  from = aws_s3_bucket.csk
  to   = module.storage.aws_s3_bucket.csk
}
moved {
  from = aws_s3_bucket_versioning.csk
  to   = module.storage.aws_s3_bucket_versioning.csk
}
moved {
  from = aws_s3_bucket_server_side_encryption_configuration.csk
  to   = module.storage.aws_s3_bucket_server_side_encryption_configuration.csk
}
moved {
  from = aws_s3_bucket_public_access_block.csk
  to   = module.storage.aws_s3_bucket_public_access_block.csk
}
moved {
  from = aws_s3_bucket_lifecycle_configuration.csk
  to   = module.storage.aws_s3_bucket_lifecycle_configuration.csk
}

moved {
  from = aws_route53_zone.public
  to   = module.dns.aws_route53_zone.public
}
moved {
  from = aws_route53_record.public_ns_same_account
  to   = module.dns.aws_route53_record.public_ns_same_account
}
moved {
  from = aws_route53_record.public_ns_cross_account
  to   = module.dns.aws_route53_record.public_ns_cross_account
}
moved {
  from = aws_route53_zone.private
  to   = module.dns.aws_route53_zone.private
}
moved {
  from = aws_acm_certificate.csk
  to   = module.dns.aws_acm_certificate.csk
}
moved {
  from = aws_route53_record.acm_validation
  to   = module.dns.aws_route53_record.acm_validation
}
moved {
  from = aws_acm_certificate_validation.csk
  to   = module.dns.aws_acm_certificate_validation.csk
}

moved {
  from = aws_security_group.efs
  to   = module.efs.aws_security_group.efs
}
moved {
  from = aws_vpc_security_group_ingress_rule.efs_vpc
  to   = module.efs.aws_vpc_security_group_ingress_rule.efs_vpc
}
moved {
  from = aws_vpc_security_group_ingress_rule.efs_10
  to   = module.efs.aws_vpc_security_group_ingress_rule.efs_10
}
moved {
  from = aws_vpc_security_group_egress_rule.efs
  to   = module.efs.aws_vpc_security_group_egress_rule.efs
}
moved {
  from = aws_efs_file_system.ccf_awc
  to   = module.efs.aws_efs_file_system.ccf_awc
}
moved {
  from = aws_efs_mount_target.ccf_awc
  to   = module.efs.aws_efs_mount_target.ccf_awc
}

moved {
  from = tls_private_key.bastion
  to   = module.bastion.tls_private_key.bastion
}
moved {
  from = local_sensitive_file.bastion_pem_file
  to   = module.bastion.local_sensitive_file.bastion_pem_file
}
moved {
  from = aws_key_pair.bastion
  to   = module.bastion.aws_key_pair.bastion
}
moved {
  from = aws_iam_role.bastion_ssm
  to   = module.bastion.aws_iam_role.bastion_ssm
}
moved {
  from = aws_iam_role_policy_attachment.bastion_ssm
  to   = module.bastion.aws_iam_role_policy_attachment.bastion_ssm
}
moved {
  from = aws_iam_instance_profile.bastion_ssm
  to   = module.bastion.aws_iam_instance_profile.bastion_ssm
}
moved {
  from = aws_security_group.bastion
  to   = module.bastion.aws_security_group.bastion
}
moved {
  from = aws_vpc_security_group_ingress_rule.bastion_ssh
  to   = module.bastion.aws_vpc_security_group_ingress_rule.bastion_ssh
}
moved {
  from = aws_vpc_security_group_ingress_rule.bastion_https
  to   = module.bastion.aws_vpc_security_group_ingress_rule.bastion_https
}
moved {
  from = aws_vpc_security_group_ingress_rule.bastion_http_acme
  to   = module.bastion.aws_vpc_security_group_ingress_rule.bastion_http_acme
}
moved {
  from = aws_vpc_security_group_egress_rule.bastion
  to   = module.bastion.aws_vpc_security_group_egress_rule.bastion
}
moved {
  from = aws_instance.bastion
  to   = module.bastion.aws_instance.bastion
}
moved {
  from = null_resource.bastion_ready
  to   = module.bastion.null_resource.bastion_ready
}

moved {
  from = aws_iam_user.restricted
  to   = module.identity.aws_iam_user.restricted
}
moved {
  from = aws_iam_access_key.aws_keys
  to   = module.identity.aws_iam_access_key.aws_keys
}
moved {
  from = local_file.credentials_csv
  to   = module.identity.local_file.credentials_csv
}
moved {
  from = aws_iam_policy.ccf_restricted_ec2
  to   = module.identity.aws_iam_policy.ccf_restricted_ec2
}
moved {
  from = aws_iam_policy.ccf_restricted_iam
  to   = module.identity.aws_iam_policy.ccf_restricted_iam
}
moved {
  from = aws_iam_policy.ccf_restricted_glue
  to   = module.identity.aws_iam_policy.ccf_restricted_glue
}
moved {
  from = aws_iam_policy.ccf_restricted_route53
  to   = module.identity.aws_iam_policy.ccf_restricted_route53
}
moved {
  from = aws_iam_policy.ccf_restricted_s3
  to   = module.identity.aws_iam_policy.ccf_restricted_s3
}
moved {
  from = aws_iam_user_policy_attachment.ccf_restricted_s3
  to   = module.identity.aws_iam_user_policy_attachment.ccf_restricted_s3
}
moved {
  from = aws_iam_user_policy_attachment.ccf_restricted_route53
  to   = module.identity.aws_iam_user_policy_attachment.ccf_restricted_route53
}
moved {
  from = aws_iam_user_policy_attachment.ccf_restricted_ec2
  to   = module.identity.aws_iam_user_policy_attachment.ccf_restricted_ec2
}
moved {
  from = aws_iam_user_policy_attachment.ccf_restricted_iam
  to   = module.identity.aws_iam_user_policy_attachment.ccf_restricted_iam
}
moved {
  from = aws_iam_user_policy_attachment.ccf_restricted_glue
  to   = module.identity.aws_iam_user_policy_attachment.ccf_restricted_glue
}
