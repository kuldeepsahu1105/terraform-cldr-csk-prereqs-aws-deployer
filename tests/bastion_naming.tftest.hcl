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
    bastion_use_eip                 = true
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
    condition     = aws_instance.bastion[0].disable_api_termination && !aws_instance.bastion[0].root_block_device[0].delete_on_termination
    error_message = "The persistent bastion must reject API termination and retain its root volume."
  }

  assert {
    condition     = length(aws_eip.bastion) == 1 && length(aws_eip_association.bastion) == 1
    error_message = "Enabled bastions must allocate and associate an Elastic IP."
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
    condition = (
      length(jsondecode(aws_iam_role_policy.bastion_elb_discovery[0].policy).Statement) == 1 &&
      jsondecode(aws_iam_role_policy.bastion_elb_discovery[0].policy).Statement[0].Effect == "Allow" &&
      toset(jsondecode(aws_iam_role_policy.bastion_elb_discovery[0].policy).Statement[0].Action) == toset(["elasticloadbalancing:DescribeLoadBalancers"]) &&
      jsondecode(aws_iam_role_policy.bastion_elb_discovery[0].policy).Statement[0].Resource == "*"
    )
    error_message = "The bastion role must allow only load balancer discovery for AWC DNS."
  }

  assert {
    condition = (
      length(jsondecode(aws_iam_role_policy.bastion_ec2_discovery[0].policy).Statement) == 1 &&
      jsondecode(aws_iam_role_policy.bastion_ec2_discovery[0].policy).Statement[0].Effect == "Allow" &&
      toset(jsondecode(aws_iam_role_policy.bastion_ec2_discovery[0].policy).Statement[0].Action) == toset(["ec2:DescribeInstances"]) &&
      jsondecode(aws_iam_role_policy.bastion_ec2_discovery[0].policy).Statement[0].Resource == "*"
    )
    error_message = "The bastion role must allow read-only EC2 instance discovery."
  }

  assert {
    condition = (
      length(jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement) == 5 &&
      jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement[0].Effect == "Allow" &&
      toset(jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement[0].Action) == toset(["route53:ListHostedZones", "route53:ListHostedZonesByName", "route53:ListHostedZonesByVPC"]) &&
      jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement[0].Resource == "*" &&
      jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement[1].Effect == "Allow" &&
      toset(jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement[1].Action) == toset(["route53:GetHostedZone", "route53:ListResourceRecordSets", "route53:ListTagsForResource"]) &&
      toset(jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement[1].Resource) == toset(["arn:aws:route53:::hostedzone/Z0123456789"]) &&
      jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement[2].Effect == "Allow" &&
      length(jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement[2].Action) == 1 &&
      jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement[2].Action[0] == "route53:ChangeResourceRecordSets" &&
      length(jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement[2].Resource) == 1 &&
      jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement[2].Resource[0] == "arn:aws:route53:::hostedzone/Z0123456789" &&
      length(jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement[2].Condition["ForAllValues:StringEquals"]["route53:ChangeResourceRecordSetsActions"]) == 2 &&
      contains(jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement[2].Condition["ForAllValues:StringEquals"]["route53:ChangeResourceRecordSetsActions"], "CREATE") &&
      contains(jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement[2].Condition["ForAllValues:StringEquals"]["route53:ChangeResourceRecordSetsActions"], "UPSERT") &&
      jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement[2].Condition.Null["route53:ChangeResourceRecordSetsActions"] == "false"
    )
    error_message = "The bastion Route 53 policy must scope reads and CREATE/UPSERT changes to configured zones and grant all supported zone-discovery APIs."
  }
  assert {
    condition = (
      jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement[3].Effect == "Allow" &&
      toset(jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement[3].Action) == toset(["route53:ChangeResourceRecordSets"]) &&
      toset(jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement[3].Resource) == toset(["arn:aws:route53:::hostedzone/Z0123456789"]) &&
      toset(jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement[3].Condition["ForAllValues:StringEquals"]["route53:ChangeResourceRecordSetsActions"]) == toset(["DELETE"]) &&
      toset(jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement[3].Condition["ForAllValues:StringEquals"]["route53:ChangeResourceRecordSetsRecordTypes"]) == toset(["AAAA"]) &&
      jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement[3].Condition.Null["route53:ChangeResourceRecordSetsActions"] == "false" &&
      jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement[3].Condition.Null["route53:ChangeResourceRecordSetsRecordTypes"] == "false" &&
      jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement[4].Effect == "Allow" &&
      toset(jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement[4].Action) == toset(["route53:GetChange"]) &&
      jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement[4].Resource == "arn:aws:route53:::change/*"
    )
    error_message = "Stale IPv6 cleanup must allow only AAAA DELETE in configured zones; propagation checks must remain read-only."
  }
}

run "route53_discovery_without_configured_zones" {
  command = plan

  module {
    source = "./modules/bastion"
  }

  variables {
    prefix                          = "test"
    aws_region                      = "us-east-1"
    common_tags                     = {}
    route53_hosted_zone_arns        = []
    vpc_id                          = "vpc-00000000000000000"
    public_subnet_id                = "subnet-00000000000000000"
    intra_cluster_security_group_id = "sg-00000000000000000"
    root_path                       = "."
    create_bastion                  = true
    bastion_instance_type           = "t3.medium"
    bastion_use_eip                 = false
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
    condition     = length(jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement) == 1 && toset(jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement[0].Action) == toset(["route53:ListHostedZones", "route53:ListHostedZonesByName", "route53:ListHostedZonesByVPC"]) && jsondecode(aws_iam_role_policy.bastion_route53_read[0].policy).Statement[0].Resource == "*"
    error_message = "Without configured zone IDs, grant discovery only, not record access."
  }

  assert {
    condition     = length(aws_iam_role_policy.bastion_elb_discovery) == 1 && jsondecode(aws_iam_role_policy.bastion_elb_discovery[0].policy).Statement[0].Resource == "*"
    error_message = "Load balancer discovery must remain available without configured Route 53 zones."
  }

  assert {
    condition     = length(aws_eip.bastion) == 0 && length(aws_eip_association.bastion) == 0
    error_message = "Disabling bastion EIP must omit the allocation and association."
  }
}
