mock_provider "aws" {}

mock_provider "aws" {
  alias = "parent"
}

mock_provider "tls" {}
mock_provider "local" {}
mock_provider "null" {}
mock_provider "external" {}

variables {
  bastion_ssh_allowed_cidrs  = ["203.0.113.10/32"]
  bastion_include_current_ip = false
}

run "root_rejects_unrestricted_ipv6" {
  command = plan
  variables {
    prefix                    = "test"
    aws_region                = "us-east-1"
    write_cost_report         = false
    write_csk_prereqs_json    = false
    bastion_ssh_allowed_cidrs = ["::/0"]
  }
  expect_failures = [var.bastion_ssh_allowed_cidrs]
  override_data {
    target = module.network.data.aws_availability_zones.csk
    values = { names = ["us-east-1a"] }
  }
}

run "root_defaults_and_optional_outputs" {
  command = plan

  variables {
    prefix                      = "test"
    aws_region                  = "us-east-1"
    create_public_hosted_zone   = false
    create_parent_ns_delegation = false
    create_private_hosted_zone  = false
    write_csk_prereqs_json      = false
    write_cost_report           = false
  }

  override_data {
    target = module.network.data.aws_availability_zones.csk
    values = {
      names = ["us-east-1a"]
    }
  }

  assert {
    condition     = length(output.private_subnets) == 1
    error_message = "The default root contract must retain one private subnet."
  }

  assert {
    condition     = output.s3_bucket_name == "" && output.efs_id == "" && output.iam_user_name == ""
    error_message = "Disabled optional resources must retain empty-string outputs."
  }

  assert {
    condition     = output.route53_public_zone == null && output.route53_private_zone == null
    error_message = "Disabled DNS zones must retain null outputs."
  }

  assert {
    condition = toset(local.bastion_route53_hosted_zone_arns) == toset([
      "arn:aws:route53:::hostedzone/ZREPLACEPUBLICHOSTEDZONEIDHERE",
      "arn:aws:route53:::hostedzone/ZREPLACEPRIVATEHOSTEDZONEIDHERE",
    ])
    error_message = "Reuse mode must retain the existing zone ID placeholders in bastion policy scope."
  }

  assert {
    condition     = output.csk_prereqs_json_file == "" && output.cost_report_file == ""
    error_message = "Disabled generated artifacts must retain empty-string path outputs."
  }

  assert {
    condition     = output.bastion_ccf_dns_install_path == ""
    error_message = "Toolkit installation must remain inert when no bastion is created."
  }

  assert {
    condition     = var.bastion_ssh_private_key_file == null
    error_message = "The default bastion SSH private key path must remain null-safe under Terraform 1.9."
  }
}

run "bastion_reuses_existing_route53_zone_ids" {
  command = plan

  variables {
    prefix                          = "test"
    aws_region                      = "us-east-1"
    create_public_subnet            = true
    create_bastion                  = true
    bastion_ssm_only                = true
    create_public_hosted_zone       = false
    create_private_hosted_zone      = false
    create_parent_ns_delegation     = false
    existing_public_hosted_zone_id  = "ZPUBLIC123"
    existing_private_hosted_zone_id = "ZPRIVATE456"
    write_csk_prereqs_json          = false
    write_cost_report               = false
  }

  override_data {
    target = module.network.data.aws_availability_zones.csk
    values = {
      names = ["us-east-1a"]
    }
  }

  assert {
    condition = toset(local.bastion_route53_hosted_zone_arns) == toset([
      "arn:aws:route53:::hostedzone/ZPUBLIC123",
      "arn:aws:route53:::hostedzone/ZPRIVATE456",
    ])
    error_message = "Bastion IAM permissions must use the explicitly supplied existing zone IDs."
  }

  assert {
    condition     = output.route53_public_zone == null && output.route53_private_zone == null
    error_message = "Reuse mode must not create Terraform-managed hosted zones."
  }
}

run "all_component_modules_plan_together" {
  command = plan

  variables {
    prefix                      = "test"
    aws_region                  = "us-east-1"
    create_public_subnet        = true
    create_bastion              = true
    create_efs                  = true
    create_s3_bucket            = true
    s3_bucket_name              = "artifacts"
    s3_bucket_advanced_features = true
    create_iam_user             = true
    create_iam_policies         = true
    write_csk_prereqs_json      = false
    write_cost_report           = false
  }

  override_data {
    target = module.network.data.aws_availability_zones.csk
    values = {
      names = ["us-east-1a"]
    }
  }

  assert {
    condition     = output.bastion_ccf_dns_install_path == "/home/ubuntu/ccf-dns"
    error_message = "The enabled bastion must install the CCF DNS toolkit under the default admin user's home."
  }

  assert {
    condition     = var.bastion_use_eip
    error_message = "Bastion Elastic IP association must be enabled by default."
  }

  assert {
    condition     = local.cost_public_ipv4_count == 2 && strcontains(one([for item in local.cost_line_items : item.detail if item.component == "Public IPv4 addresses"]), "1 bastion EIP")
    error_message = "The cost estimate must include the bastion EIP and NAT public IPv4."
  }

  override_data {
    target = module.identity.data.aws_iam_policy_document.ccf_restricted_ec2
    values = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }

  override_data {
    target = module.identity.data.aws_iam_policy_document.ccf_restricted_iam
    values = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }

  override_data {
    target = module.identity.data.aws_iam_policy_document.ccf_restricted_glue
    values = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }

  override_data {
    target = module.identity.data.aws_iam_policy_document.ccf_restricted_route53
    values = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }

  override_data {
    target = module.identity.data.aws_iam_policy_document.ccf_restricted_s3
    values = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }
}

run "bastion_eip_can_be_disabled" {
  command = plan

  variables {
    prefix                 = "test"
    aws_region             = "us-east-1"
    create_public_subnet   = true
    create_bastion         = true
    bastion_use_eip        = false
    write_csk_prereqs_json = false
    write_cost_report      = false
  }

  override_data {
    target = module.network.data.aws_availability_zones.csk
    values = {
      names = ["us-east-1a"]
    }
  }

  assert {
    condition     = output.bastion_eip_allocation_id == ""
    error_message = "Disabling bastion_use_eip must omit the Elastic IP and its association."
  }

  assert {
    condition     = local.cost_public_ipv4_count == 2 && strcontains(one([for item in local.cost_line_items : item.detail if item.component == "Public IPv4 addresses"]), "1 bastion auto-assigned IP")
    error_message = "The cost estimate must still include the bastion's auto-assigned public IPv4 when its EIP is disabled."
  }
}

run "bastion_toolkit_explicit_root_destination" {
  command = plan

  variables {
    prefix                       = "test"
    aws_region                   = "us-east-1"
    create_public_subnet         = true
    create_bastion               = true
    bastion_ccf_dns_install_user = "root"
    write_csk_prereqs_json       = false
    write_cost_report            = false
  }

  override_data {
    target = module.network.data.aws_availability_zones.csk
    values = {
      names = ["us-east-1a"]
    }
  }

  assert {
    condition     = output.bastion_ccf_dns_install_path == "/root/ccf-dns"
    error_message = "Explicit root installation must use /root/ccf-dns."
  }
}

run "ssm_only_bastion_toolkit_ec2_user_destination" {
  command = plan

  variables {
    prefix                       = "test"
    aws_region                   = "us-east-1"
    create_public_subnet         = true
    create_bastion               = true
    bastion_ssm_only             = true
    bastion_ccf_dns_install_user = "ec2-user"
    write_csk_prereqs_json       = false
    write_cost_report            = false
  }

  override_data {
    target = module.network.data.aws_availability_zones.csk
    values = {
      names = ["us-east-1a"]
    }
  }

  assert {
    condition     = output.bastion_ccf_dns_install_path == "/home/ec2-user/ccf-dns"
    error_message = "SSM-only bastions must support the explicit ec2-user toolkit destination without SSH."
  }
}

run "rejects_invalid_bastion_toolkit_user" {
  command = plan

  variables {
    prefix                       = "test"
    aws_region                   = "us-east-1"
    bastion_ccf_dns_install_user = "admin"
    write_csk_prereqs_json       = false
    write_cost_report            = false
  }

  override_data {
    target = module.network.data.aws_availability_zones.csk
    values = {
      names = ["us-east-1a"]
    }
  }

  expect_failures = [
    var.bastion_ccf_dns_install_user,
  ]
}

run "bastion_toolkit_can_be_disabled" {
  command = plan

  variables {
    prefix                          = "test"
    aws_region                      = "us-east-1"
    create_public_subnet            = true
    create_bastion                  = true
    bastion_install_ccf_dns_scripts = false
    write_csk_prereqs_json          = false
    write_cost_report               = false
  }

  override_data {
    target = module.network.data.aws_availability_zones.csk
    values = {
      names = ["us-east-1a"]
    }
  }

  assert {
    condition     = output.bastion_ccf_dns_install_path == ""
    error_message = "Disabling toolkit installation must preserve the bastion while returning an empty install path."
  }
}
