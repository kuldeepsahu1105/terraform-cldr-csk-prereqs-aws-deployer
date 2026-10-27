mock_provider "aws" {}

mock_provider "aws" {
  alias = "parent"
}

mock_provider "tls" {}
mock_provider "local" {}
mock_provider "null" {}
mock_provider "external" {}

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
    condition     = output.csk_prereqs_json_file == "" && output.cost_report_file == ""
    error_message = "Disabled generated artifacts must retain empty-string path outputs."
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
