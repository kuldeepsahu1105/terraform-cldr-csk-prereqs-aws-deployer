mock_provider "aws" {}
mock_provider "tls" {}
mock_provider "local" {}
mock_provider "null" {}
mock_provider "external" {}
variables {
  prefix                          = "test"
  aws_region                      = "us-east-1"
  common_tags                     = {}
  route53_hosted_zone_arns        = []
  vpc_id                          = "vpc-test"
  public_subnet_id                = "subnet-test"
  intra_cluster_security_group_id = "sg-test"
  root_path                       = "."
  create_bastion                  = true
  bastion_instance_type           = "t3.medium"
  bastion_use_eip                 = true
  bastion_image_name              = "ubuntu-*"
  bastion_image_owner             = "099720109477"
  bastion_ssh_allowed_cidrs       = ["203.0.113.10/32"]
  bastion_include_current_ip      = false
  bastion_operator_public_ip      = ""
  bastion_enable_ssm              = true
  bastion_ssm_only                = false
  bastion_require_imdsv2          = true
  bastion_imds_hop_limit          = 1
  install_ccf_dns_scripts         = false
  ccf_dns_install_user            = "ubuntu"
}
run "http_disabled_by_default" {
  command = plan
  module { source = "./modules/bastion" }
  assert {
    condition = (
      length(aws_vpc_security_group_ingress_rule.bastion_http_acme) == 0 &&
      length(aws_vpc_security_group_ingress_rule.bastion_http01) == 0 &&
      length(aws_vpc_security_group_ingress_rule.bastion_ssh) == 1 &&
      length(aws_vpc_security_group_ingress_rule.bastion_https) == 1 &&
      aws_vpc_security_group_egress_rule.bastion[0].cidr_ipv4 == "0.0.0.0/0"
    )
    error_message = "Default configuration must omit HTTP without changing SSH, HTTPS or outbound access."
  }
}
run "trusted_ingress_preserves_outbound" {
  command = plan
  module { source = "./modules/bastion" }
  variables { bastion_enable_http = true }
  assert {
    condition = alltrue([
      for r in concat(
        values(aws_vpc_security_group_ingress_rule.bastion_ssh),
        values(aws_vpc_security_group_ingress_rule.bastion_https),
        values(aws_vpc_security_group_ingress_rule.bastion_http_acme)
      ) : r.cidr_ipv4 == "203.0.113.10/32"
    ]) && length(aws_vpc_security_group_ingress_rule.bastion_http_acme) == 1
    error_message = "All bastion ingress ports must use the trusted allowlist."
  }
  assert {
    condition     = aws_vpc_security_group_egress_rule.bastion[0].cidr_ipv4 == "0.0.0.0/0"
    error_message = "Outbound access must remain unchanged."
  }
}
run "public_http01_is_ipv4_tcp80_only" {
  command = plan
  module { source = "./modules/bastion" }
  variables { bastion_http01_enabled = true }
  assert {
    condition = (
      length(aws_vpc_security_group_ingress_rule.bastion_http_acme) == 0 &&
      length(aws_vpc_security_group_ingress_rule.bastion_http01) == 1 &&
      aws_vpc_security_group_ingress_rule.bastion_http01[0].cidr_ipv4 == "0.0.0.0/0" &&
      aws_vpc_security_group_ingress_rule.bastion_http01[0].cidr_ipv6 == null &&
      aws_vpc_security_group_ingress_rule.bastion_http01[0].ip_protocol == "tcp" &&
      aws_vpc_security_group_ingress_rule.bastion_http01[0].from_port == 80 &&
      aws_vpc_security_group_ingress_rule.bastion_http01[0].to_port == 80 &&
      length(aws_vpc_security_group_ingress_rule.bastion_ssh) == 1 &&
      length(aws_vpc_security_group_ingress_rule.bastion_https) == 1
    )
    error_message = "Public opt-in must create exactly one IPv4 TCP 80 rule and leave SSH/HTTPS restricted."
  }
}
run "public_and_trusted_http_are_distinct" {
  command = plan
  module { source = "./modules/bastion" }
  variables {
    bastion_http01_enabled    = true
    bastion_enable_http       = true
    bastion_ssh_allowed_cidrs = ["203.0.113.10/32", "203.0.113.10/32", "2001:db8::1/128"]
  }
  assert {
    condition = (
      length(aws_vpc_security_group_ingress_rule.bastion_http_acme) == 2 &&
      length(aws_vpc_security_group_ingress_rule.bastion_http01) == 1 &&
      aws_vpc_security_group_ingress_rule.bastion_http01[0].cidr_ipv6 == null &&
      aws_vpc_security_group_ingress_rule.bastion_http_acme["2001:db8::1/128"].cidr_ipv6 == "2001:db8::1/128"
    )
    error_message = "Combined opt-ins must avoid duplicate CIDRs and preserve explicitly trusted IPv6."
  }
}
run "reject_public_http01_in_ssm_only" {
  command = plan
  module { source = "./modules/bastion" }
  variables {
    bastion_ssm_only          = true
    bastion_ssh_allowed_cidrs = []
    bastion_http01_enabled    = true
  }
  expect_failures = [null_resource.bastion_http01_validation]
}
run "reject_public_http01_without_bastion" {
  command = plan
  module { source = "./modules/bastion" }
  variables {
    create_bastion         = false
    bastion_http01_enabled = true
  }
  expect_failures = [null_resource.bastion_http01_validation]
}
run "ssm_only_has_no_ingress" {
  command = plan
  module { source = "./modules/bastion" }
  variables {
    bastion_enable_http       = true
    bastion_ssm_only          = true
    bastion_ssh_allowed_cidrs = []
  }
  assert {
    condition = (length(aws_vpc_security_group_ingress_rule.bastion_ssh) == 0 &&
      length(aws_vpc_security_group_ingress_rule.bastion_https) == 0 &&
      length(aws_vpc_security_group_ingress_rule.bastion_http_acme) == 0 &&
    length(aws_vpc_security_group_ingress_rule.bastion_http01) == 0)
    error_message = "SSM-only must not create ingress, including TCP 80."
  }
}
run "reject_internet_ingress" {
  command = plan
  module { source = "./modules/bastion" }
  variables { bastion_ssh_allowed_cidrs = ["0.0.0.0/0"] }
  expect_failures = [var.bastion_ssh_allowed_cidrs]
}
run "reject_noncanonical_zero_prefix" {
  command = plan
  module { source = "./modules/bastion" }
  variables { bastion_ssh_allowed_cidrs = ["203.0.113.10/0"] }
  expect_failures = [var.bastion_ssh_allowed_cidrs]
}
run "reject_ipv6_ingress" {
  command = plan
  module { source = "./modules/bastion" }
  variables { bastion_ssh_allowed_cidrs = ["::/0"] }
  expect_failures = [var.bastion_ssh_allowed_cidrs]
}
run "trusted_ipv6_is_family_correct" {
  command = plan
  module { source = "./modules/bastion" }
  variables {
    bastion_ssh_allowed_cidrs = ["2001:db8::1/128"]
    bastion_enable_http       = true
  }
  assert {
    condition = alltrue([
      for r in concat(
        values(aws_vpc_security_group_ingress_rule.bastion_ssh),
        values(aws_vpc_security_group_ingress_rule.bastion_https),
        values(aws_vpc_security_group_ingress_rule.bastion_http_acme)
      ) : r.cidr_ipv6 == "2001:db8::1/128" && r.cidr_ipv4 == null
    ]) && length(aws_vpc_security_group_ingress_rule.bastion_http_acme) == 1
    error_message = "Trusted IPv6 must use cidr_ipv6 only for all bastion ports."
  }
}
run "reject_noncanonical_ipv6_zero_prefix" {
  command = plan
  module { source = "./modules/bastion" }
  variables { bastion_ssh_allowed_cidrs = ["2001:db8::1/0"] }
  expect_failures = [var.bastion_ssh_allowed_cidrs]
}
run "reject_invalid_cidr" {
  command = plan
  module { source = "./modules/bastion" }
  variables { bastion_ssh_allowed_cidrs = ["not-a-cidr"] }
  expect_failures = [var.bastion_ssh_allowed_cidrs]
}
run "reject_empty_ssh_allowlist" {
  command = plan
  module { source = "./modules/bastion" }
  variables { bastion_ssh_allowed_cidrs = [] }
  expect_failures = [var.bastion_ssh_allowed_cidrs]
}
run "reject_operator_bypass" {
  command = plan
  module { source = "./modules/bastion" }
  variables { bastion_operator_public_ip = "0.0.0.0/0" }
  expect_failures = [var.bastion_operator_public_ip]
}
