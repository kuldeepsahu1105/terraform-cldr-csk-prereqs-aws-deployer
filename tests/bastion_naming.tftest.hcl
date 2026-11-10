mock_provider "aws" {}
mock_provider "tls" {}
mock_provider "local" {}
mock_provider "null" {}
mock_provider "external" {}

run "prereqs_bastion_name_and_supporting_identities" {
  command = plan

  module {
    source = "./modules/bastion"
  }

  variables {
    prefix                          = "coepse"
    aws_region                      = "us-east-1"
    common_tags                     = { Owner = "test", Name = "common-name" }
    route53_hosted_zone_arns        = ["arn:aws:route53:::hostedzone/Z0123456789"]
    vpc_id                          = "vpc-00000000000000000"
    public_subnet_id                = "subnet-00000000000000000"
    intra_cluster_security_group_id = "sg-00000000000000000"
    root_path                       = "."
    create_bastion                  = true
    bastion_instance_type           = "t3.medium"
    bastion_image_name              = "ubuntu-*"
    bastion_image_owner             = "099720109477"
    bastion_ssh_allowed_cidrs       = []
    bastion_include_current_ip      = false
    bastion_operator_public_ip      = ""
    bastion_enable_ssm              = true
    bastion_ssm_only                = true
    bastion_require_imdsv2          = false
    bastion_imds_hop_limit          = 1
    install_ccf_dns_scripts         = false
    ccf_dns_install_user            = "auto"
  }

  assert {
    condition     = aws_instance.bastion[0].tags["Name"] == "coepse-bastion"
    error_message = "The prereqs EC2 Name must omit csk, retaining precedence over common_tags.Name."
  }

  assert {
    condition     = aws_instance.bastion[0].tags["Role"] == "bastion" && aws_instance.bastion[0].tags["Owner"] == "test"
    error_message = "Role and operator ownership tags must remain unchanged."
  }

  assert {
    condition     = aws_security_group.bastion[0].name == "coepse-csk-bastion-sg" && local.bastion_keypair_name == "coepse-csk-bastion-keypair"
    error_message = "Supporting security group and key pair names must retain their existing identities."
  }

  assert {
    condition     = aws_iam_role.bastion_ssm[0].name == "coepse-csk-bastion-ssm" && aws_iam_instance_profile.bastion_ssm[0].name == "coepse-csk-bastion-ssm"
    error_message = "The SSM role and instance profile names must remain unchanged."
  }

  assert {
    condition     = strcontains(aws_iam_role_policy.bastion_route53_read[0].policy, "route53:GetHostedZone") && strcontains(aws_iam_role_policy.bastion_route53_read[0].policy, "arn:aws:route53:::hostedzone/Z0123456789")
    error_message = "The bastion Route 53 read policy must grant GetHostedZone only for configured hosted zones."
  }
}
